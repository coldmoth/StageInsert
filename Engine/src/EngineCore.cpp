#include "EngineCore.h"
#include <algorithm>
#include <chrono>
#include <cmath>
#include <limits>
#if defined(__APPLE__)
#include <CoreAudio/CoreAudio.h>
#include <dispatch/dispatch.h>
#endif
#include <cstdlib>
#include <vector>

namespace si
{
namespace
{
std::unique_ptr<juce::AudioIODeviceType> createDeviceType()
{
#if defined(__APPLE__)
    return std::unique_ptr<juce::AudioIODeviceType>(juce::AudioIODeviceType::createAudioIODeviceType_CoreAudio());
#elif defined(_WIN32)
#if JUCE_ASIO
    std::unique_ptr<juce::AudioIODeviceType> asio(juce::AudioIODeviceType::createAudioIODeviceType_ASIO());
    if (asio)
    {
        asio->scanForDevices();
        if (!asio->getDeviceNames(false).isEmpty())
            return asio;
    }
#endif
    return std::unique_ptr<juce::AudioIODeviceType>(
        juce::AudioIODeviceType::createAudioIODeviceType_WASAPI(juce::WASAPIDeviceMode::shared));
#endif
}

auto findChainById(auto& chains, int32_t id)
{
    return std::find_if(chains.begin(), chains.end(), [id](const Chain& chain) { return chain.id == id; });
}

bool validRouting(bool stereo, int input, int output)
{
    const int limit = std::numeric_limits<int>::max() - static_cast<int>(stereo);
    return input >= SI_CHANNEL_UNASSIGNED && input <= limit
        && output >= SI_CHANNEL_UNASSIGNED && output <= limit;
}

bool validSlot(int index)
{
    return index >= 0 && index < SI_MAX_SLOTS_PER_CHAIN;
}

bool setLayout(juce::AudioProcessor& plugin, int width)
{
    if (plugin.getBusCount(true) == 0 || plugin.getBusCount(false) == 0)
        return false;
    auto layout = plugin.getBusesLayout();
    for (auto* buses : {&layout.inputBuses, &layout.outputBuses})
        buses->set(0, width == 1 ? juce::AudioChannelSet::mono() : juce::AudioChannelSet::stereo());
    if (plugin.setBusesLayout(layout))
        return true;
    layout = plugin.getBusesLayout();
    for (auto* buses : {&layout.inputBuses, &layout.outputBuses})
    {
        for (int bus = 1; bus < buses->size(); ++bus)
            buses->set(bus, juce::AudioChannelSet::disabled());
        buses->set(0, width == 1 ? juce::AudioChannelSet::mono() : juce::AudioChannelSet::stereo());
    }
    return plugin.setBusesLayout(layout);
}

std::shared_ptr<Slot> prepareSlot(std::unique_ptr<juce::AudioProcessor> plugin, juce::String format,
                                  juce::String identifier, int width, double rate, int blockSize,
                                  juce::String& error, const std::shared_ptr<ParamChangeQueue>& queue)
{
    if (!setLayout(*plugin, width))
    {
        width = 3 - width;
        if (!setLayout(*plugin, width))
        {
            error = "The plugin has no supported mono or stereo insert layout.";
            return {};
        }
    }
    auto slot = std::make_shared<Slot>(std::move(plugin), std::move(format), width, rate, blockSize, queue);
    slot->pluginIdentifier = std::move(identifier);
    return slot;
}

struct ScopedParamSyncSuppression
{
    ScopedParamSyncSuppression(Slot& slot, int32_t paramIndex) : suppressed(slot.suppressedParamIndex)
    {
        suppressed.store(paramIndex, std::memory_order_release);
    }

    ~ScopedParamSyncSuppression() { suppressed.store(-1, std::memory_order_release); }

    std::atomic<int32_t>& suppressed;
};
}

EngineCore::EngineCore()
    : deviceType(createDeviceType())
{
    graph.workgroupPool = &workgroupPool;
    graph.multicoreEnabled = &multicoreEnabled;
    graph.prepare(sampleRate, maxBlockSize);
    if (deviceType)
        deviceMonitor = std::make_unique<CoreAudioMonitor>(*deviceType,
            [this](bool reconnect) { return handleDeviceChange(reconnect); },
            [this] { return device && device->isPlaying() && playing.load(std::memory_order_relaxed); });
}

EngineCore::~EngineCore()
{
    alive->store(false);
    paramQueue->active.store(false, std::memory_order_relaxed);
    loadDiagnostics.cancelAll();
    {
        std::lock_guard lock(controlMutex);
        pendingLoads.clear();
    }
    if (deviceMonitor) deviceMonitor->stopMonitoring();
    closeDevice();
    deviceMonitor.reset();
}

juce::StringArray EngineCore::deviceNames()
{
    if (!deviceType) return {};
    deviceType->scanForDevices();
    auto names = deviceType->getDeviceNames(true);
    for (const auto& name : deviceType->getDeviceNames(false))
        names.addIfNotAlreadyThere(name);
    return names;
}

bool EngineCore::deviceInfo(int index, SIAudioDeviceInfo& info)
{
    const auto names = deviceNames();
    if (index < 0 || index >= names.size())
        return false;
    const auto name = names[index];
    info = {};
    copyString(info.name, name);
#if defined(__APPLE__)
    AudioObjectPropertyAddress devicesAddress{kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &devicesAddress, 0, nullptr, &size) != noErr)
        return true;
    std::vector<AudioDeviceID> devices(size / sizeof(AudioDeviceID));
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &devicesAddress, 0, nullptr, &size, devices.data()) != noErr)
        return true;
    devices.resize(size / sizeof(AudioDeviceID));
    for (auto id : devices)
    {
        AudioObjectPropertyAddress nameAddress{kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        CFStringRef cfName = nullptr;
        UInt32 nameSize = sizeof(cfName);
        if (AudioObjectGetPropertyData(id, &nameAddress, 0, nullptr, &nameSize, &cfName) != noErr || !cfName)
            continue;
        const auto deviceName = juce::String::fromCFString(cfName);
        CFRelease(cfName);
        if (deviceName != name)
            continue;
        for (auto scope : {kAudioDevicePropertyScopeInput, kAudioDevicePropertyScopeOutput})
        {
            AudioObjectPropertyAddress address{kAudioDevicePropertyStreamConfiguration, scope, kAudioObjectPropertyElementMain};
            UInt32 bytes = 0;
            if (AudioObjectGetPropertyDataSize(id, &address, 0, nullptr, &bytes) != noErr || bytes < sizeof(AudioBufferList))
                continue;
            std::vector<std::max_align_t> storage((bytes + sizeof(std::max_align_t) - 1) / sizeof(std::max_align_t));
            auto* list = reinterpret_cast<AudioBufferList*>(storage.data());
            if (AudioObjectGetPropertyData(id, &address, 0, nullptr, &bytes, list) != noErr)
                continue;
            int channels = 0;
            for (UInt32 i = 0; i < list->mNumberBuffers && offsetof(AudioBufferList, mBuffers) + (i + 1) * sizeof(AudioBuffer) <= bytes; ++i)
                channels += static_cast<int>(list->mBuffers[i].mNumberChannels);
            auto& target = scope == kAudioDevicePropertyScopeInput ? info.input_channels : info.output_channels;
            target = std::max(target, channels);
        }
    }
#elif defined(_WIN32)
    const auto input = deviceType->getDeviceNames(true).contains(name) ? name : juce::String{};
    const auto output = deviceType->getDeviceNames(false).contains(name) ? name : juce::String{};
    const auto isCurrent = device && input == inputName && output == outputName;
    auto* queried = isCurrent ? device.get() : nullptr;
    std::unique_ptr<juce::AudioIODevice> temporary;
    if (!queried)
    {
        temporary.reset(deviceType->createDevice(output, input));
        queried = temporary.get();
    }
    if (queried)
    {
        if (input.isNotEmpty()) info.input_channels = queried->getInputChannelNames().size();
        if (output.isNotEmpty()) info.output_channels = queried->getOutputChannelNames().size();
    }
#endif
    return true;
}

bool EngineCore::resolveDeviceNames(const char* input, const char* output, juce::String& in, juce::String& out)
{
    if (!deviceType) return false;
    deviceType->scanForDevices();
    const auto inputs = deviceType->getDeviceNames(true);
    const auto outputs = deviceType->getDeviceNames(false);
    in = input ? juce::String::fromUTF8(input) : inputs[deviceType->getDefaultDeviceIndex(true)];
    out = output ? juce::String::fromUTF8(output) : outputs[deviceType->getDefaultDeviceIndex(false)];
#if defined(_WIN32) && JUCE_ASIO
    if (!deviceType->hasSeparateInputsAndOutputs())
    {
        if (!input && out.isNotEmpty()) in = out;
        if (!output && in.isNotEmpty()) out = in;
        if (in.isNotEmpty() && out.isNotEmpty() && in != out) return false;
    }
#endif
    return (in.isNotEmpty() || out.isNotEmpty()) && (in.isEmpty() || inputs.contains(in))
        && (out.isEmpty() || outputs.contains(out));
}

bool EngineCore::deviceCapabilities(const char* input, const char* output, SIAudioDeviceCapabilities& caps)
{
    caps = {};
    if (input && input[0] == '\0' && output && output[0] == '\0')
    {
        for (const auto rate : {44100.0, 48000.0, 88200.0, 96000.0, 176400.0, 192000.0})
            caps.sample_rates[caps.sample_rate_count++] = rate;
        for (const auto size : {32, 64, 128, 256, 512, 1024})
            caps.buffer_sizes[caps.buffer_size_count++] = size;
        return true;
    }

    juce::String in, out;
    if (!resolveDeviceNames(input, output, in, out))
        return false;

    std::unique_ptr<juce::AudioIODevice> temporary;
    auto* queried = device.get();
    if (!queried || !queried->isOpen() || in != inputName || out != outputName)
    {
        temporary.reset(deviceType->createDevice(out, in));
        queried = temporary.get();
    }
    if (!queried)
        return false;

    auto rates = queried->getAvailableSampleRates();
    rates.removeIf([](double rate) { return !std::isfinite(rate) || rate <= 0.0; });
    rates.sort();
    for (const auto rate : rates)
    {
        const auto count = caps.sample_rate_count;
        if (count == std::size(caps.sample_rates))
            break;
        if (count == 0 || caps.sample_rates[count - 1] != rate)
            caps.sample_rates[caps.sample_rate_count++] = rate;
    }

    auto sizes = queried->getAvailableBufferSizes();
    sizes.sort();
    for (const auto size : sizes)
    {
        const auto count = caps.buffer_size_count;
        if (count == std::size(caps.buffer_sizes))
            break;
        if (size > 0 && size <= maxBlockSize && (count == 0 || caps.buffer_sizes[count - 1] != size))
            caps.buffer_sizes[caps.buffer_size_count++] = size;
    }
    return true;
}

bool EngineCore::selectDevice(const char* input, const char* output, double rate, int size)
{
    std::lock_guard lock(controlMutex);
    if (!std::isfinite(rate) || rate < 0.0 || size < 0 || size > maxBlockSize)
        return false;

    if (input && input[0] == '\0' && output && output[0] == '\0')
    {
        closeDevice();
        playing.store(false, std::memory_order_relaxed);
        sampleRate = rate > 0.0 ? rate : (sampleRate > 0.0 ? sampleRate : 48000.0);
        blockSize = size > 0 ? size : (blockSize > 0 ? blockSize : 128);
        if (deviceMonitor) deviceMonitor->clearDesired();
        return true;
    }

    juce::String in, out;
    if (!resolveDeviceNames(input, output, in, out))
        return false;

    const bool restore = device && playing.load(std::memory_order_relaxed);
    const auto previousIn = inputName;
    const auto previousOut = outputName;
    const auto previousRate = sampleRate;
    const auto previousSize = blockSize;
    closeDevice();
    if (openDevice(in, out, rate, size))
    {
        if (deviceMonitor) deviceMonitor->setDesired(in, out, rate, size);
        return true;
    }
    if (restore && openDevice(previousIn, previousOut, previousRate, previousSize))
        if (deviceMonitor) deviceMonitor->clearError();
    return false;
}

bool EngineCore::openDevice(const juce::String& input, const juce::String& output, double rate, int size)
{
    auto candidate = std::unique_ptr<juce::AudioIODevice>(deviceType->createDevice(output, input));
    if (!candidate)
        return false;

    juce::BigInteger inputMask, outputMask;
#if defined(_WIN32) && JUCE_ASIO
    if (input.isNotEmpty())
#endif
        inputMask.setRange(0, candidate->getInputChannelNames().size(), true);
#if defined(_WIN32) && JUCE_ASIO
    if (output.isNotEmpty())
#endif
        outputMask.setRange(0, candidate->getOutputChannelNames().size(), true);
    if (size == 0)
        size = candidate->getDefaultBufferSize();
    if (rate == 0.0)
    {
        const auto rates = candidate->getAvailableSampleRates();
        rate = candidate->getCurrentSampleRate();
        if (!rates.contains(rate))
            rate = rates.contains(48000.0) ? 48000.0 : rates.getFirst();
    }
    if (size <= 0 || size > maxBlockSize || rate <= 0.0
        || candidate->open(inputMask, outputMask, rate, size).isNotEmpty())
        return false;

    prepareFailed.store(false, std::memory_order_relaxed);
    playing.store(false, std::memory_order_relaxed);
    candidate->start(this);
    if (!candidate->isPlaying() || !playing.load(std::memory_order_relaxed) || prepareFailed.load(std::memory_order_relaxed))
    {
        candidate->stop();
        candidate->close();
        return false;
    }
    inputName = input;
    outputName = output;
    device = std::move(candidate);
    return true;
}

void EngineCore::closeDevice()
{
    if (device)
    {
        device->stop();
        device->close();
        device.reset();
    }
    workgroupPool.configureWorkgroup({});
    inputName.clear();
    outputName.clear();
    cpuLoad.store(0.0f, std::memory_order_relaxed);
    peakCpuLoad.store(0.0f, std::memory_order_relaxed);
    peakCpuResetRequested.store(true, std::memory_order_relaxed);
    inputLatencySamples.store(0, std::memory_order_relaxed);
    outputLatencySamples.store(0, std::memory_order_relaxed);
}

void EngineCore::audioStatus(SIAudioStatus& status) const
{
    std::lock_guard lock(controlMutex);
    status = {};
    status.workgroup_stall_count = workgroupPool.stallCount();
    status.is_running = playing.load(std::memory_order_relaxed);
    status.sample_rate = sampleRate;
    status.buffer_size = blockSize;
    status.dropout_count = dropouts.load(std::memory_order_relaxed);
    status.cpu_load = cpuLoad.load(std::memory_order_relaxed);
    status.peak_cpu_load = peakCpuLoad.load(std::memory_order_relaxed);
    status.safety_clamp_count = graph.safetyClampCount.load(std::memory_order_relaxed);
    status.input_latency_samples = inputLatencySamples.load(std::memory_order_relaxed);
    status.output_latency_samples = outputLatencySamples.load(std::memory_order_relaxed);
    status.multicore_enabled = getMulticoreEnabled();
    status.multicore_worker_count = getMulticoreEnabled() ? workgroupPool.activeWorkerCount() : 0;
    for (const auto& chain : graph.current().chains)
    {
        int64_t latency = chain.latency();
        if (!chain.isBus && chain.outputBusId != 0)
        {
            const auto& chains = graph.current().chains;
            const auto bus = findChainById(chains, chain.outputBusId);
            if (bus != chains.end() && bus->isBus) latency += bus->latency();
        }
        status.max_plugin_latency_samples = std::max(status.max_plugin_latency_samples,
            static_cast<int32_t>(std::min<int64_t>(latency, std::numeric_limits<int32_t>::max())));
    }
    if (deviceMonitor)
    {
        const auto desired = deviceMonitor->desiredSnapshot();
        if (desired.disconnected)
        {
            status.device_disconnected = true;
            copyString(status.input_device, desired.inputName);
            copyString(status.output_device, desired.outputName);
        }
    }
    if (device)
    {
        copyString(status.input_device, inputName);
        copyString(status.output_device, outputName);
        status.input_channels = device->getActiveInputChannels().countNumberOfSetBits();
        status.output_channels = device->getActiveOutputChannels().countNumberOfSetBits();
    }
}

void EngineCore::pollMasterMeters(SIMasterMeters& out)
{
    graph.pollMasterMeters(out);
    if (device && (!playing.load(std::memory_order_relaxed) || out.output_count == 0))
    {
        const auto activeOutputs = device->getActiveOutputChannels().countNumberOfSetBits();
        if (activeOutputs > 0)
            out.output_count = std::min<int32_t>(activeOutputs, SI_MAX_OUTPUT_METERS);
    }
    if (out.output_count == 0)
        out.output_count = graph.lastNonzeroOutputCount();
}

void EngineCore::resetSafetyClamps() noexcept
{
    graph.safetyClampCount.store(0, std::memory_order_relaxed);
    graph.resetMasterSafetyClamps();
}

bool EngineCore::handleDeviceChange(bool reconnect)
{
    std::lock_guard lock(controlMutex);
    if (!deviceMonitor) return false;
    const auto desired = deviceMonitor->desiredSnapshot();
    if (!desired.hasDesired) return false;
    if (!reconnect)
    {
        closeDevice();
        playing.store(false, std::memory_order_relaxed);
        return false;
    }
    return openDevice(desired.inputName, desired.outputName, desired.sampleRate, desired.blockSize)
        || openDevice(desired.inputName, desired.outputName, 0.0, 0);
}

void EngineCore::audioDeviceError(const juce::String&)
{
    if (deviceMonitor) deviceMonitor->notifyError();
}

void EngineCore::audioDeviceAboutToStart(juce::AudioIODevice* startingDevice)
{
    // CoreAudio calls this on start and on message-thread reconfiguration,
    // with its I/O callback stopped in both cases.
    const auto failPrepare = [&] {
        playing.store(false, std::memory_order_relaxed);
        prepareFailed.store(true, std::memory_order_relaxed);
        if (startingDevice && startingDevice == device.get() && deviceMonitor) deviceMonitor->notifyError();
    };
    if (!startingDevice) { failPrepare(); return; }
    workgroupPool.configureWorkgroup(startingDevice->getWorkgroup());
    // A previous callback may have left a plugin executing on a worker.
    // Its chain and plugin state cannot be prepared again until it exits.
    if (workgroupPool.inFlightWorkerCount() != 0) { failPrepare(); return; }
    const auto actualRate = startingDevice->getCurrentSampleRate();
    const auto actualSize = startingDevice->getCurrentBufferSizeSamples();
    if (!std::isfinite(actualRate) || actualRate <= 0 || actualSize <= 0 || actualSize > maxBlockSize)
    { failPrepare(); return; }

    try
    {
        for (const auto& chain : graph.current().chains)
        {
            chain.state->prepare(actualRate, maxBlockSize);
            for (const auto& slot : chain.slots)
                if (slot)
                    slot->prepare(actualRate, actualSize);
        }
        graph.prepare(actualRate, maxBlockSize);
        inputLatencySamples.store(std::max(0, startingDevice->getInputLatencyInSamples()), std::memory_order_relaxed);
        outputLatencySamples.store(std::max(0, startingDevice->getOutputLatencyInSamples()), std::memory_order_relaxed);
        sampleRate = actualRate;
        blockSize = actualSize;
        prepareFailed.store(false, std::memory_order_relaxed);
        playing.store(true, std::memory_order_relaxed);
    }
    catch (...)
    {
        failPrepare();
    }
}

void EngineCore::audioDeviceStopped()
{
    workgroupPool.configureWorkgroup({});
    playing.store(false, std::memory_order_relaxed);
    cpuLoad.store(0.0f, std::memory_order_relaxed);
    peakCpuLoad.store(0.0f, std::memory_order_relaxed);
    peakCpuResetRequested.store(true, std::memory_order_relaxed);
    inputLatencySamples.store(0, std::memory_order_relaxed);
    outputLatencySamples.store(0, std::memory_order_relaxed);
}

void EngineCore::audioDeviceIOCallbackWithContext(const float* const* inputs, int inputCount,
                                                 float* const* outputs, int outputCount, int samples,
                                                 const juce::AudioIODeviceCallbackContext&)
{
    if (!playing.load(std::memory_order_relaxed))
    {
        for (int c = 0; c < outputCount; ++c)
            if (outputs[c])
                std::fill_n(outputs[c], samples, 0.0f);
        return;
    }
    const auto start = std::chrono::steady_clock::now();
    graph.process(inputs, inputCount, outputs, outputCount, samples, blockSize);
    if (samples > 0)
    {
        const auto elapsed = std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count();
        const auto load = elapsed * sampleRate / samples;
        const auto currentLoad = static_cast<float>(load);
        cpuLoad.store(currentLoad, std::memory_order_relaxed);
        if (peakCpuResetRequested.exchange(false, std::memory_order_relaxed))
        {
            heldPeak = 0.0f;
            peakHoldSamples = 0;
        }
        if (currentLoad >= heldPeak)
        {
            heldPeak = currentLoad;
            peakHoldSamples = static_cast<int64_t>(2.0 * sampleRate);
        }
        else if (peakHoldSamples > 0)
            peakHoldSamples = std::max<int64_t>(0, peakHoldSamples - samples);
        else
            heldPeak = std::max(currentLoad, heldPeak * 0.94f);
        peakCpuLoad.store(heldPeak, std::memory_order_relaxed);
        if (load > 1.0)
            dropouts.fetch_add(1, std::memory_order_relaxed);
    }
}

void EngineCore::processOfflineBlock(const float* const* inputs, int inputCount, float* const* outputs,
                                    int outputCount, int samples)
{
    if (!device && samples > 0)
        graph.process(inputs, inputCount, outputs, outputCount, samples, blockSize);
}

float EngineCore::toMilliseconds(int samples) const
{
    return static_cast<float>(1000.0 * samples / sampleRate);
}

const Chain* EngineCore::findChain(int32_t id) const
{
    const auto& chains = graph.current().chains;
    const auto it = findChainById(chains, id);
    return it != chains.end() ? &*it : nullptr;
}

bool EngineCore::setPflBus(int32_t outputChannel, float trimDb)
{
    if (outputChannel < -1 || !std::isfinite(trimDb))
        return false;
    std::lock_guard lock(controlMutex);
    graph.setPflBus(outputChannel, std::clamp(trimDb, -48.0f, 12.0f));
    return true;
}

bool EngineCore::setChainPfl(int32_t chainId, bool enabled)
{
    std::lock_guard lock(controlMutex);
    if (const auto* chain = findChain(chainId))
    {
        chain->state->pfl.store(enabled, std::memory_order_relaxed);
        return true;
    }
    return false;
}

void EngineCore::clearAllPfl()
{
    std::lock_guard lock(controlMutex);
    for (const auto& chain : graph.current().chains)
        chain.state->pfl.store(false, std::memory_order_relaxed);
}

int32_t EngineCore::addChain(const char* name, bool stereo, int input, int output)
{
    return std::max<int32_t>(0, addChainImpl(name, stereo, input, output, false));
}

int32_t EngineCore::addBus(const char* name, bool stereo, int output)
{
    return addChainImpl(name, stereo, SI_CHANNEL_UNASSIGNED, output, true);
}

int32_t EngineCore::addChainImpl(const char* name, bool stereo, int input, int output, bool isBus)
{
    std::lock_guard lock(controlMutex);
    if (!name || !validRouting(stereo, input, output) || nextId > std::numeric_limits<int32_t>::max())
        return -1;
    auto next = std::make_unique<AudioSnapshot>(graph.current());
    const auto id = static_cast<int32_t>(nextId);
    next->chains.push_back({id, input, output, stereo ? 2 : 1, juce::String::fromUTF8(name),
                            std::make_shared<ChainState>(sampleRate)});
    next->chains.back().isBus = isBus;
    publishGraph(std::move(next));
    ++nextId;
    return id;
}

bool EngineCore::setChainOutputBus(int32_t chainId, int32_t busId)
{
    std::lock_guard lock(controlMutex);
    const auto* chain = findChain(chainId);
    if (!chain || chain->isBus || busId < 0)
        return false;
    if (busId > 0)
    {
        const auto* bus = findChain(busId);
        if (!bus || !bus->isBus)
            return false;
    }
    if (chain->outputBusId == busId)
        return true;
    auto next = std::make_unique<AudioSnapshot>(graph.current());
    findChainById(next->chains, chainId)->outputBusId = busId;
    publishGraph(std::move(next));
    return true;
}

void EngineCore::publishGraph(std::unique_ptr<AudioSnapshot> next)
{
    for (auto& chain : next->chains)
    {
        chain.targetBusState = nullptr;
        chain.targetBusChannels = 0;
        if (chain.isBus || chain.outputBusId == 0)
            continue;
        const auto bus = findChainById(next->chains, chain.outputBusId);
        if (bus != next->chains.end() && bus->isBus)
        {
            // The same snapshot owns the bus state for the lifetime of this pointer.
            chain.targetBusState = bus->state.get();
            chain.targetBusChannels = bus->width;
        }
    }
    graph.publish(std::move(next));
}

bool EngineCore::removeChain(int32_t id)
{
    std::lock_guard lock(controlMutex);
    const auto* removed = findChain(id);
    if (!removed)
        return false;
    for (const auto& slot : removed->slots)
        if (slot)
            slot->closeEditor();
    auto next = std::make_unique<AudioSnapshot>(graph.current());
    next->chains.erase(findChainById(next->chains, id));
    if (removed->isBus)
        for (auto& chain : next->chains)
            if (chain.outputBusId == id)
            {
                chain.outputBusId = 0;
                chain.state->muted.store(true, std::memory_order_relaxed);
                chain.state->snapMuteZero.store(true, std::memory_order_release);
            }
    publishGraph(std::move(next));
    for (auto& group : linkGroups)
    {
        if (std::erase(group.chains, id) == 0)
            continue;
        if (group.chains.size() < 2)
            group.chains.clear();
        resetParamLinks();
        break;
    }
    return true;
}

bool EngineCore::setLinkedChains(const int32_t* chainIds, int32_t count)
{
    return setLinkGroup(0, chainIds, count, true);
}

bool EngineCore::setLinkGroup(int32_t groupIndex, const int32_t* chainIds, int32_t count, bool syncPluginParams)
{
    std::lock_guard lock(controlMutex);
    if (groupIndex < 0 || groupIndex >= SI_MAX_LINK_GROUPS || count < 0)
        return false;

    std::vector<int32_t> validIds;
    if (chainIds && count >= 2)
    {
        for (int32_t i = 0; i < count; ++i)
        {
            const auto id = chainIds[i];
            if (findChain(id) && std::find(validIds.begin(), validIds.end(), id) == validIds.end())
                validIds.push_back(id);
        }
    }
    if (validIds.size() < 2)
        validIds.clear();

    auto& target = linkGroups[static_cast<size_t>(groupIndex)];
    if (validIds == target.chains && syncPluginParams == target.syncPluginParams)
        return true;

    for (auto& group : linkGroups)
    {
        if (&group == &target)
            continue;
        std::erase_if(group.chains, [&](int32_t id)
        {
            return std::find(validIds.begin(), validIds.end(), id) != validIds.end();
        });
        if (group.chains.size() < 2)
            group.chains.clear();
    }
    target.chains = std::move(validIds);
    target.syncPluginParams = syncPluginParams;
    resetParamLinks();
    return true;
}

bool EngineCore::anyParamLinkActive() const
{
    return std::any_of(linkGroups.begin(), linkGroups.end(), [](const auto& group)
    {
        return group.chains.size() >= 2 && group.syncPluginParams;
    });
}

void EngineCore::resetParamLinks()
{
    paramQueue->active.store(false, std::memory_order_relaxed);
    paramQueue->resetForNewGeneration();
    recentMirrors.clear();
    paramQueue->active.store(anyParamLinkActive(), std::memory_order_relaxed);
}

void EngineCore::pumpLinkEvents()
{
    const auto now = std::chrono::steady_clock::now();
    std::lock_guard lock(controlMutex);
    for (auto it = recentMirrors.begin(); it != recentMirrors.end();)
        it = (now > it->second.expires) ? recentMirrors.erase(it) : std::next(it);

    const auto expectedGen = paramQueue->generation.load(std::memory_order_acquire);

    auto findLinkedSource = [&](uint64_t instanceId, const Chain*& outChain, const Slot*& outSlot,
                                int& outSlotIndex, size_t& outGroupIndex) -> bool
    {
        for (size_t groupIndex = 0; groupIndex < linkGroups.size(); ++groupIndex)
        {
            const auto& group = linkGroups[groupIndex];
            if (group.chains.size() < 2 || !group.syncPluginParams)
                continue;
            for (const auto id : group.chains)
            {
                const auto* chain = findChain(id);
                if (!chain)
                    continue;
                const auto& slots = chain->slots;
                const auto found = std::find_if(slots.begin(), slots.end(), [&](const auto& slot)
                {
                    return slot && slot->instanceID == instanceId;
                });
                if (found != slots.end())
                {
                    outChain = chain;
                    outSlot = found->get();
                    outSlotIndex = static_cast<int>(found - slots.begin());
                    outGroupIndex = groupIndex;
                    return true;
                }
            }
        }
        return false;
    };

    auto mirrorParam = [&](size_t groupIndex, const Chain& sourceChain, const Slot& sourceSlot,
                           int slotIndex, int32_t paramIndex, float value)
    {
        for (const auto id : linkGroups[groupIndex].chains)
        {
            if (id == sourceChain.id)
                continue;
            auto* peerSlot = findSlot(id, slotIndex);
            if (!peerSlot)
                continue;
            const bool matches = sourceSlot.pluginIdentifier.isNotEmpty()
                ? sourceSlot.pluginIdentifier == peerSlot->pluginIdentifier
                : sourceSlot.name == peerSlot->name;
            if (!matches)
                continue;

            const auto& params = peerSlot->processor->getParameters();
            if (paramIndex < 0 || paramIndex >= params.size())
                continue;
            if (std::abs(params[paramIndex]->getValue() - value) <= 1e-5f)
                continue;
            recentMirrors[{peerSlot->instanceID, paramIndex}] = {value, now + std::chrono::milliseconds(300)};
            const ScopedParamSyncSuppression suppress(*peerSlot, paramIndex);
            try
            {
                params[paramIndex]->setValueNotifyingHost(value);
            }
            catch (...)
            {
                // A failed plugin write must not interrupt delivery to other peers.
            }
        }
    };

    ParamEvent event;
    for (uint32_t i = 0; i < ParamChangeQueue::capacity && paramQueue->tryPop(event); ++i)
    {
        if (event.generation != expectedGen
            || event.paramIndex < 0 || !std::isfinite(event.value))
            continue;

        const auto value = std::clamp(event.value, 0.0f, 1.0f);
        if (const auto echo = recentMirrors.find({event.instanceId, event.paramIndex}); echo != recentMirrors.end())
        {
            const bool isEcho = now <= echo->second.expires && std::abs(echo->second.value - value) <= 1e-3f;
            recentMirrors.erase(echo);
            if (isEcho)
                continue;
        }

        const Chain* sourceChain = nullptr;
        const Slot* sourceSlot = nullptr;
        int slotIndex = 0;
        size_t groupIndex = 0;
        if (!findLinkedSource(event.instanceId, sourceChain, sourceSlot, slotIndex, groupIndex))
            continue;
        mirrorParam(groupIndex, *sourceChain, *sourceSlot, slotIndex, event.paramIndex, value);
    }

    if (paramQueue->overflowed.exchange(false, std::memory_order_acq_rel) && anyParamLinkActive())
    {
        for (auto& overflowSlot : paramQueue->overflowInstances)
        {
            const auto overflowId = overflowSlot.exchange(0, std::memory_order_acq_rel);
            const Chain* sourceChain = nullptr;
            const Slot* sourceSlot = nullptr;
            int slotIndex = 0;
            size_t groupIndex = 0;
            if (overflowId != 0 && findLinkedSource(overflowId, sourceChain, sourceSlot, slotIndex, groupIndex))
            {
                const auto& params = sourceSlot->processor->getParameters();
                for (int p = 0; p < params.size(); ++p)
                {
                    const float value = std::clamp(params[p]->getValue(), 0.0f, 1.0f);
                    if (std::isfinite(value))
                        mirrorParam(groupIndex, *sourceChain, *sourceSlot, slotIndex, p, value);
                }
            }
        }
    }
}

bool EngineCore::routeChain(int32_t id, bool stereo, int input, int output)
{
    std::lock_guard lock(controlMutex);
    const auto* current = findChain(id);
    if (!current)
        return false;
    if (current->isBus)
        input = SI_CHANNEL_UNASSIGNED;
    if (!validRouting(stereo, input, output))
        return false;
    auto next = std::make_unique<AudioSnapshot>(graph.current());
    auto& chain = *findChainById(next->chains, id);
    chain.input = input;
    chain.output = output;
    chain.width = stereo ? 2 : 1;
    publishGraph(std::move(next));
    return true;
}

bool EngineCore::nameChain(int32_t id, const char* name)
{
    std::lock_guard lock(controlMutex);
    if (!name || !findChain(id))
        return false;
    auto next = std::make_unique<AudioSnapshot>(graph.current());
    findChainById(next->chains, id)->name = juce::String::fromUTF8(name);
    publishGraph(std::move(next));
    return true;
}

bool EngineCore::setSlotDeactivated(int32_t id, int32_t index, bool value)
{
    std::lock_guard lock(controlMutex);
    auto* slot = findSlot(id, index);
    if (!slot) return false;
    slot->deactivated.store(value, std::memory_order_relaxed);
    return true;
}

Slot* EngineCore::findSlot(int32_t id, int index) const
{
    if (const auto* chain = findChain(id); chain && validSlot(index))
        return chain->slots[index].get();
    return nullptr;
}

bool EngineCore::moveSlot(int32_t fromId, int fromIndex, int32_t toId, int toIndex)
{
    std::lock_guard lock(controlMutex);
    if (!validSlot(fromIndex) || !validSlot(toIndex) || !findSlot(fromId, fromIndex) || !findChain(toId))
        return false;
    if (fromId == toId && fromIndex == toIndex)
        return true;
    auto next = std::make_unique<AudioSnapshot>(graph.current());
    auto& from = *findChainById(next->chains, fromId);
    auto& to = *findChainById(next->chains, toId);
    std::swap(from.slots[fromIndex], to.slots[toIndex]);
    publishGraph(std::move(next));
    return true;
}

bool EngineCore::unloadPlugin(int32_t id, int index)
{
    std::lock_guard lock(controlMutex);
    auto* slot = findSlot(id, index);
    if (!slot)
        return false;
    slot->closeEditor();
    auto next = std::make_unique<AudioSnapshot>(graph.current());
    findChainById(next->chains, id)->slots[index].reset();
    publishGraph(std::move(next));
    return true;
}

EngineCore::LoadOutcome EngineCore::createLoadSlot(const PluginLoadDiagnostics::Handle& request,
                                                   const std::optional<juce::PluginDescription>& description,
                                                   const juce::String& identifier, int width, double rate, int size)
{
    LoadOutcome outcome;
    try
    {
        if (!loadDiagnostics.enter(request, SI_LOAD_PHASE_CREATING))
            return outcome;
        if (!description)
        {
            outcome.error = "Unknown plugin identifier.";
            loadDiagnostics.pause(request);
            return outcome;
        }

        auto plugin = plugins.create(*description, rate, size, outcome.error);
        if (plugin && loadDiagnostics.enter(request, SI_LOAD_PHASE_PREPARING))
            outcome.slot = prepareSlot(std::move(plugin), description->pluginFormatName, identifier,
                                       width, rate, size, outcome.error, paramQueue);
        else if (plugin)
            disposeOnMessageThread([late = std::shared_ptr(std::move(plugin))]() mutable { late.reset(); });
    }
    catch (...)
    {
        outcome.error = "Plugin loading failed.";
    }
    loadDiagnostics.pause(request);
    return outcome;
}

bool EngineCore::loadPlugin(int32_t id, int index, const char* identifier, juce::String& error)
{
    const auto name = identifier ? juce::String::fromUTF8(identifier) : juce::String{};
    const auto request = loadDiagnostics.begin(id, index, name);
    LoadOutcome outcome;
    uint64_t instance = 0;
    try
    {
        AsyncLoad load{};
        load.chain = id;
        load.index = index;
        {
            std::lock_guard lock(controlMutex);
            const auto* chain = findChain(id);
            if (!chain || !validSlot(index) || !identifier)
                outcome.error = "Invalid chain, slot, or plugin identifier.";
            else
            {
                load.expectedInstanceId = chain->slots[index] ? chain->slots[index]->instanceID : 0;
                load.width = chain->width;
                load.rate = sampleRate;
                load.size = blockSize;
                load.description = plugins.findDescription(name);
            }
        }
        if (outcome.error.isEmpty())
        {
            if (load.description) loadDiagnostics.describe(request, *load.description);
            outcome = createLoadSlot(request, load.description, name, load.width, load.rate, load.size);
            std::lock_guard lock(controlMutex);
            if (outcome.slot && validateAsyncSlot(load, outcome.error))
            {
                if (findChain(load.chain)->width != load.width)
                {
                    auto format = outcome.slot->format;
                    auto identifierCopy = outcome.slot->pluginIdentifier;
                    auto processor = outcome.slot->releaseProcessor();
                    outcome.slot = prepareSlot(std::move(processor), format, identifierCopy, findChain(load.chain)->width, sampleRate, blockSize, outcome.error, paramQueue);
                }
                else if (load.rate != sampleRate || load.size != blockSize)
                    outcome.slot->prepare(sampleRate, blockSize);
                if (outcome.slot && loadDiagnostics.enter(request, SI_LOAD_PHASE_PUBLISHING))
                {
                    instance = outcome.slot->instanceID;
                    publishSlot(id, index, std::move(outcome.slot));
                    outcome.error.clear();
                    outcome.phase = SI_LOAD_PHASE_COMPLETED;
                }
            }
        }
    }
    catch (...) { outcome.error = "Plugin loading failed."; }
    error = outcome.error;
    return loadDiagnostics.finish(request, outcome.phase, error, instance) == 0;
}

bool EngineCore::loadPluginAsync(int32_t id, int index, const char* identifier, LoadPluginCallback callback)
{
    std::lock_guard lock(controlMutex);
    const auto* chain = findChain(id);
    if (!alive->load() || !chain || !validSlot(index) || !identifier || !*identifier || !callback)
        return false;
    const auto name = juce::String::fromUTF8(identifier);
    auto load = std::make_shared<AsyncLoad>(AsyncLoad{ {}, plugins.findDescription(name), name,
        std::move(callback), id, index, chain->slots[index] ? chain->slots[index]->instanceID : 0,
        sampleRate, blockSize, chain->width });
    load->request = loadDiagnostics.begin(id, index, name);
    if (load->description) loadDiagnostics.describe(load->request, *load->description);
    pendingLoads.push_back(load);
    if (juce::MessageManager::callAsync([this, lifetime = alive, load]
        { if (lifetime->load()) startAsyncLoad(load); }))
        return true;
    std::erase(pendingLoads, load);
    juce::String error = "Could not schedule plugin load.";
    loadDiagnostics.finish(load->request, SI_LOAD_PHASE_FAILED, error);
    return false;
}

bool EngineCore::validateAsyncSlot(const AsyncLoad& load, juce::String& error) const
{
    const auto* chain = findChain(load.chain);
    if (!chain) { error = "Channel was removed while loading plugin."; return false; }
    const auto& slot = chain->slots[load.index];
    if ((slot ? slot->instanceID : 0) != load.expectedInstanceId)
    { error = "Slot changed while loading plugin."; return false; }
    return true;
}

void EngineCore::startAsyncLoad(std::shared_ptr<AsyncLoad> load)
{
    if (load->completed) return;
    LoadOutcome outcome;
    if (load->request->cancelRequested.load()) { completeAsyncLoad(load, std::move(outcome)); return; }
    {
        std::lock_guard lock(controlMutex);
        if (!validateAsyncSlot(*load, outcome.error)) { /* finish after unlocking */ }
        else
        {
            load->width = findChain(load->chain)->width;
            load->rate = sampleRate;
            load->size = blockSize;
        }
    }
    if (outcome.error.isNotEmpty()) { completeAsyncLoad(load, std::move(outcome)); return; }
    if (!load->description || !plugins.requiresAsyncInstantiation(*load->description))
    {
        outcome = createLoadSlot(load->request, load->description, load->identifier, load->width, load->rate, load->size);
        completeAsyncLoad(load, std::move(outcome));
        return;
    }
    if (!loadDiagnostics.enter(load->request, SI_LOAD_PHASE_CREATING, false))
    { completeAsyncLoad(load, std::move(outcome)); return; }
    auto timeout = 30000L;
    const auto setting = juce::SystemStats::getEnvironmentVariable("STAGEINSERT_PLUGIN_LOAD_TIMEOUT_MS", {});
    const auto* value = setting.toRawUTF8();
    char* end = nullptr;
    const auto parsed = std::strtol(value, &end, 10);
    if (end != value && *end == '\0') timeout = std::clamp(parsed, 100L, 120000L);
    auto onTimeout = [this, lifetime = alive, load]
    {
        if (!lifetime->load() || load->completed) return;
        LoadOutcome expired;
        expired.phase = SI_LOAD_PHASE_TIMED_OUT;
        expired.error = "Plugin load timed out.";
        completeAsyncLoad(load, std::move(expired));
    };
#if defined(__APPLE__)
    auto* timer = new std::function<void()>(std::move(onTimeout));
    dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, timeout * NSEC_PER_MSEC), dispatch_get_main_queue(), timer,
        [](void* p) { std::unique_ptr<std::function<void()>> task(static_cast<std::function<void()>*>(p)); (*task)(); });
#elif defined(_WIN32)
    juce::Timer::callAfterDelay(static_cast<int>(timeout), std::move(onTimeout));
#endif
    try
    {
        plugins.createAsync(*load->description, load->rate, load->size,
            [this, lifetime = alive, load](std::unique_ptr<juce::AudioPluginInstance> plugin, const juce::String& error)
            {
                auto holder = std::make_shared<std::unique_ptr<juce::AudioPluginInstance>>(std::move(plugin));
                disposeOnMessageThread([this, lifetime, load, holder, error]() mutable
                {
                    if (!lifetime->load() || load->completed) { holder->reset(); return; }
                    LoadOutcome result;
                    result.error = error;
                    try
                    {
                        if (*holder && loadDiagnostics.enter(load->request, SI_LOAD_PHASE_PREPARING))
                            result.slot = prepareSlot(std::move(*holder), load->description->pluginFormatName,
                                                      load->identifier, load->width, load->rate, load->size,
                                                      result.error, paramQueue);
                    }
                    catch (...) { result.error = "Plugin loading failed."; }
                    holder->reset();
                    completeAsyncLoad(load, std::move(result));
                });
            });
    }
    catch (...) { outcome.error = "Plugin loading failed."; completeAsyncLoad(load, std::move(outcome)); }
}

void EngineCore::completeAsyncLoad(std::shared_ptr<AsyncLoad> load, LoadOutcome outcome)
{
    if (load->completed) return;
    load->completed = true;
    uint64_t instance = 0;
    try
    {
        std::lock_guard lock(controlMutex);
        std::erase(pendingLoads, load);
        if (!load->request->cancelRequested.load() && outcome.slot && validateAsyncSlot(*load, outcome.error))
        {
            if (findChain(load->chain)->width != load->width)
            {
                auto format = outcome.slot->format;
                auto identifierCopy = outcome.slot->pluginIdentifier;
                auto processor = outcome.slot->releaseProcessor();
                outcome.slot = prepareSlot(std::move(processor), format, identifierCopy, findChain(load->chain)->width, sampleRate, blockSize, outcome.error, paramQueue);
            }
            else if (sampleRate != load->rate || blockSize != load->size)
                outcome.slot->prepare(sampleRate, blockSize);
            if (outcome.slot && loadDiagnostics.enter(load->request, SI_LOAD_PHASE_PUBLISHING))
            {
                instance = outcome.slot->instanceID;
                publishSlot(load->chain, load->index, std::move(outcome.slot));
                outcome.error.clear();
                outcome.phase = SI_LOAD_PHASE_COMPLETED;
            }
        }
    }
    catch (...) { outcome.error = "Plugin loading failed."; }
    const auto result = loadDiagnostics.finish(load->request, outcome.phase, outcome.error, instance);
    auto callback = std::move(load->callback);
    if (callback) callback(load->chain, load->index, result, outcome.error);
}

bool EngineCore::cancelPluginLoad(int32_t id, int index)
{
    if (!loadDiagnostics.cancel(id, index)) return false;
    std::lock_guard lock(controlMutex);
    for (const auto& load : pendingLoads)
        if (load->chain == id && load->index == index)
            juce::MessageManager::callAsync([this, lifetime = alive, load]
            { if (lifetime->load() && !load->completed && load->request->cancelRequested.load())
                  completeAsyncLoad(load, {}); });
    return true;
}

bool EngineCore::openSlotEditor(int32_t id, int index, void* parent, int32_t& width, int32_t& height)
{
    std::lock_guard lock(controlMutex);
    auto* slot = findSlot(id, index);
    if (!slot || !slot->hasEditor)
        return false;

    const auto instance = slot->instanceID;
    const auto started = PluginLoadDiagnostics::Clock::now();
    const juce::ScopeGuard recordTime{[this, instance, started]
    {
        loadDiagnostics.recordEditor(instance, PluginLoadDiagnostics::Clock::now() - started);
    }};

    if (!slot->editor)
        slot->editor.reset(slot->processor->createEditorAndMakeActive());
    if (!slot->editor)
        return false;
    slot->session.reset();
    slot->editor->removeFromDesktop();
    slot->session = std::make_unique<EditorSession>(*slot->editor, instance, editorCallback);
    slot->editor->addToDesktop(0, parent);
    slot->editor->setVisible(true);
    width = slot->editor->getWidth();
    height = slot->editor->getHeight();
    return true;
}

bool EngineCore::injectPlugin(int32_t id, int index, std::unique_ptr<juce::AudioProcessor> plugin,
                              juce::String& error, juce::String format, juce::String identifier)
{
    std::lock_guard lock(controlMutex);
    const auto* chain = findChain(id);
    if (!chain || !validSlot(index) || !plugin)
    {
        error = "Invalid chain, slot, or processor.";
        return false;
    }
    auto slot = prepareSlot(std::move(plugin), std::move(format), std::move(identifier),
                            chain->width, sampleRate, blockSize, error, paramQueue);
    if (!slot)
        return false;
    publishSlot(id, index, std::move(slot));
    return true;
}

void EngineCore::publishSlot(int32_t id, int index, std::shared_ptr<Slot> slot)
{
    auto next = std::make_unique<AudioSnapshot>(graph.current());
    if (auto* replaced = findSlot(id, index))
        replaced->closeEditor();
    findChainById(next->chains, id)->slots[index] = std::move(slot);
    publishGraph(std::move(next));
}

Slot* EngineCore::findInstance(uint64_t id) const
{
    for (const auto& chain : graph.current().chains)
        for (const auto& slot : chain.slots)
            if (slot && slot->instanceID == id)
                return slot.get();
    return nullptr;
}

bool EngineCore::reorderSlot(int id, int from, int to)
{
    std::lock_guard lock(controlMutex);
    if (!findSlot(id, from) || !validSlot(to))
        return false;
    if (from == to)
        return true;
    auto next = std::make_unique<AudioSnapshot>(graph.current());
    auto first = findChainById(next->chains, id)->slots.begin();
    if (from < to)
        std::rotate(first + from, first + from + 1, first + to + 1);
    else
        std::rotate(first + to, first + from, first + from + 1);
    publishGraph(std::move(next));
    return true;
}

bool EngineCore::getSlotState(int32_t id, int32_t index, juce::MemoryBlock& out, juce::String& error)
{
    std::lock_guard lock(controlMutex);
    auto* slot = findSlot(id, index);
    if (!slot) { error = "Invalid slot"; return false; }
    try { slot->processor->getStateInformation(out); }
    catch (...) { error = "Plugin state read failed"; return false; }
    if (out.getSize() > 64u * 1024 * 1024) { error = "Plugin state too large"; return false; }
    return true;
}

bool EngineCore::setSlotState(int32_t id, int32_t index, const void* data, size_t size, juce::String& error)
{
    std::lock_guard lock(controlMutex);
    auto* slot = findSlot(id, index);
    if (!slot || size > 64u * 1024 * 1024 || (!data && size)) { error = "Invalid slot or state"; return false; }
    return slot->setStateSafe(data, size, error);
}

int EngineCore::cloneSlot(const Slot& source, std::shared_ptr<Slot>& target)
{
    juce::MemoryBlock state;
    try { source.processor->getStateInformation(state); }
    catch (...) { return SI_COPY_ERR_INTERNAL; }
    if (state.getSize() > 64u * 1024 * 1024)
        return SI_COPY_ERR_STATE_TOO_LARGE;

    std::unique_ptr<juce::AudioProcessor> processor;
    if (cloneFactory)
        processor = cloneFactory(source);
    else
    {
        if (!plugins.contains(source.pluginIdentifier))
            return SI_COPY_ERR_MISSING_PLUGIN;
        juce::String error;
        processor = plugins.create(source.pluginIdentifier, sampleRate, blockSize, error);
    }
    if (!processor)
        return SI_COPY_ERR_CREATE_FAILED;
    // Keep the source layout. Slot::process adapts mono/stereo across chains.
    const auto layout = source.processor->getBusesLayout();
    if (!processor->setBusesLayout(layout))
        return SI_COPY_ERR_INCOMPATIBLE_LAYOUT;
    auto clone = std::make_shared<Slot>(std::move(processor), source.format, source.width, sampleRate, blockSize, paramQueue);
    if (state.getSize())
    {
        juce::String error;
        if (!clone->setStateSafe(state.getData(), state.getSize(), error)) return SI_COPY_ERR_INTERNAL;
    }
    if (clone->processor->getBusesLayout() != layout)
        return SI_COPY_ERR_INCOMPATIBLE_LAYOUT;
    clone->pluginIdentifier = source.pluginIdentifier;
    clone->initialiseBypass(source.bypassed.load());
    clone->initialiseDeactivated(source.deactivated.load(std::memory_order_relaxed));
    target = std::move(clone);
    return 0;
}

int EngineCore::cloneSlots(const Chain& source, Chain& target)
{
    target.slots = {};
    for (size_t i = 0; i < source.slots.size(); ++i)
        if (source.slots[i])
            if (auto result = cloneSlot(*source.slots[i], target.slots[i]))
                return result;
    return 0;
}

int EngineCore::copySlot(int src, int from, int dst, int to, bool overwrite)
{
    std::lock_guard lock(controlMutex);
    auto* slot = findSlot(src, from);
    if (!slot)
        return SI_COPY_ERR_INVALID_SOURCE;
    if (!validSlot(to) || !findChain(dst) || (src == dst && from == to))
        return SI_COPY_ERR_INVALID_DESTINATION;
    if (!overwrite && findSlot(dst, to))
        return SI_COPY_ERR_OCCUPIED;
    auto next = std::make_unique<AudioSnapshot>(graph.current());
    if (auto result = cloneSlot(*slot, findChainById(next->chains, dst)->slots[to]))
        return result;
    if (auto* replaced = findSlot(dst, to))
        replaced->closeEditor();
    publishGraph(std::move(next));
    return 0;
}

int EngineCore::copyChainSlots(int src, int dst, bool replace)
{
    std::lock_guard lock(controlMutex);
    const auto* source = findChain(src);
    const auto* target = findChain(dst);
    if (!source)
        return SI_COPY_ERR_INVALID_SOURCE;
    if (!target || src == dst)
        return SI_COPY_ERR_INVALID_DESTINATION;
    if (!replace && std::any_of(target->slots.begin(), target->slots.end(), [](auto& slot) { return !!slot; }))
        return SI_COPY_ERR_OCCUPIED;
    auto next = std::make_unique<AudioSnapshot>(graph.current());
    if (auto result = cloneSlots(*source, *findChainById(next->chains, dst)))
        return result;
    for (const auto& replaced : target->slots)
        if (replaced)
            replaced->closeEditor();
    publishGraph(std::move(next));
    return 0;
}

int EngineCore::duplicateChain(int src, const char* name, int input, int output)
{
    std::lock_guard lock(controlMutex);
    const auto* source = findChain(src);
    if (!source)
        return SI_COPY_ERR_INVALID_SOURCE;
    if (source->isBus)
        input = SI_CHANNEL_UNASSIGNED;
    if (!name || !validRouting(source->width == 2, input, output)
        || nextId > std::numeric_limits<int32_t>::max())
        return SI_COPY_ERR_INVALID_DESTINATION;
    auto state = std::make_shared<ChainState>(sampleRate);
    state->muted = true;
    state->muteRamp.setCurrentAndTargetValue(0);
    state->trim = source->state->trim.load();
    state->polarity = source->state->polarity.load();
    state->wetDry = source->state->wetDry.load();
    state->bypassed = source->state->bypassed.load();
    state->trimRamp.setCurrentAndTargetValue(state->trim.load());
    state->polarityRamp.setCurrentAndTargetValue(state->polarity.load());
    state->wetDryRamp.setCurrentAndTargetValue(state->wetDry.load());
    state->bypassRamp.setCurrentAndTargetValue(state->bypassed ? 0 : 1);
    const auto id = static_cast<int32_t>(nextId);
    Chain duplicate{id, input, output, source->width, juce::String::fromUTF8(name), state};
    duplicate.isBus = source->isBus;
    duplicate.outputBusId = source->outputBusId;
    if (auto result = cloneSlots(*source, duplicate))
        return result;
    auto next = std::make_unique<AudioSnapshot>(graph.current());
    next->chains.push_back(std::move(duplicate));
    publishGraph(std::move(next));
    ++nextId;
    return id;
}
}
