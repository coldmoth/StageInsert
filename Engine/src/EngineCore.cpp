#include "EngineCore.h"
#include <algorithm>
#include <chrono>
#include <cmath>
#include <limits>

namespace si
{
namespace
{
auto findChainById(auto& chains, int32_t id)
{
    return std::find_if(chains.begin(), chains.end(), [id](const Chain& chain) { return chain.id == id; });
}

bool validRouting(bool stereo, int input, int output)
{
    const int limit = std::numeric_limits<int>::max() - static_cast<int>(stereo);
    return input >= 0 && output >= 0 && input <= limit && output <= limit;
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
    {
        for (int bus = 1; bus < buses->size(); ++bus)
            buses->set(bus, juce::AudioChannelSet::disabled());
        buses->set(0, width == 1 ? juce::AudioChannelSet::mono() : juce::AudioChannelSet::stereo());
    }
    return plugin.setBusesLayout(layout);
}
}

EngineCore::EngineCore()
    : deviceType(juce::AudioIODeviceType::createAudioIODeviceType_CoreAudio())
{
}

EngineCore::~EngineCore()
{
    closeDevice();
}

juce::StringArray EngineCore::deviceNames()
{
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
    if (deviceType->getDeviceNames(true).contains(name))
        if (auto input = std::unique_ptr<juce::AudioIODevice>(deviceType->createDevice({}, name)))
            info.input_channels = input->getInputChannelNames().size();
    if (deviceType->getDeviceNames(false).contains(name))
        if (auto output = std::unique_ptr<juce::AudioIODevice>(deviceType->createDevice(name, {})))
            info.output_channels = output->getOutputChannelNames().size();
    return true;
}

bool EngineCore::resolveDeviceNames(const char* input, const char* output, juce::String& in, juce::String& out)
{
    deviceType->scanForDevices();
    const auto inputs = deviceType->getDeviceNames(true);
    const auto outputs = deviceType->getDeviceNames(false);
    in = input ? juce::String::fromUTF8(input) : inputs[deviceType->getDefaultDeviceIndex(true)];
    out = output ? juce::String::fromUTF8(output) : outputs[deviceType->getDefaultDeviceIndex(false)];
    return (in.isNotEmpty() || out.isNotEmpty()) && (in.isEmpty() || inputs.contains(in))
        && (out.isEmpty() || outputs.contains(out));
}

bool EngineCore::deviceCapabilities(const char* input, const char* output, SIAudioDeviceCapabilities& caps)
{
    caps = {};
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
    if (!std::isfinite(rate) || rate < 0.0 || size < 0 || size > maxBlockSize)
        return false;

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
        return true;
    if (restore)
        openDevice(previousIn, previousOut, previousRate, previousSize);
    return false;
}

bool EngineCore::openDevice(const juce::String& input, const juce::String& output, double rate, int size)
{
    auto candidate = std::unique_ptr<juce::AudioIODevice>(deviceType->createDevice(output, input));
    if (!candidate)
        return false;

    juce::BigInteger inputMask, outputMask;
    inputMask.setRange(0, candidate->getInputChannelNames().size(), true);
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

    candidate->start(this);
    if (!candidate->isPlaying() || !playing.load(std::memory_order_relaxed))
        return false;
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
    inputName.clear();
    outputName.clear();
    cpuLoad.store(0.0f, std::memory_order_relaxed);
}

void EngineCore::audioStatus(SIAudioStatus& status) const
{
    status = {};
    status.is_running = playing.load(std::memory_order_relaxed);
    status.dropout_count = dropouts.load(std::memory_order_relaxed);
    status.cpu_load = cpuLoad.load(std::memory_order_relaxed);
    if (device)
    {
        copyString(status.input_device, inputName);
        copyString(status.output_device, outputName);
        status.sample_rate = sampleRate;
        status.buffer_size = blockSize;
        status.input_channels = device->getActiveInputChannels().countNumberOfSetBits();
        status.output_channels = device->getActiveOutputChannels().countNumberOfSetBits();
    }
}

void EngineCore::audioDeviceAboutToStart(juce::AudioIODevice* startingDevice)
{
    // CoreAudio calls this on start and on message-thread reconfiguration,
    // with its I/O callback stopped in both cases.
    const auto actualRate = startingDevice->getCurrentSampleRate();
    const auto actualSize = startingDevice->getCurrentBufferSizeSamples();
    if (!std::isfinite(actualRate) || actualRate <= 0 || actualSize <= 0 || actualSize > maxBlockSize)
        return;

    try
    {
        for (const auto& chain : graph.current().chains)
        {
            chain.state->prepare(actualRate);
            for (const auto& slot : chain.slots)
                if (slot)
                    slot->prepare(actualRate, actualSize);
        }
        sampleRate = actualRate;
        blockSize = actualSize;
        playing.store(true, std::memory_order_relaxed);
    }
    catch (...)
    {
        // Leave the callback silent if a plugin cannot be prepared.
    }
}

void EngineCore::audioDeviceStopped()
{
    playing.store(false, std::memory_order_relaxed);
    cpuLoad.store(0.0f, std::memory_order_relaxed);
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
        cpuLoad.store(static_cast<float>(load), std::memory_order_relaxed);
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

int32_t EngineCore::addChain(const char* name, bool stereo, int input, int output)
{
    if (!name || !validRouting(stereo, input, output) || nextId > std::numeric_limits<int32_t>::max())
        return 0;
    auto next = std::make_unique<AudioSnapshot>(graph.current());
    const auto id = static_cast<int32_t>(nextId);
    next->chains.push_back({id, input, output, stereo ? 2 : 1, juce::String::fromUTF8(name),
                            std::make_shared<ChainState>(sampleRate)});
    graph.publish(std::move(next));
    ++nextId;
    return id;
}

bool EngineCore::removeChain(int32_t id)
{
    if (!findChain(id))
        return false;
    auto next = std::make_unique<AudioSnapshot>(graph.current());
    next->chains.erase(findChainById(next->chains, id));
    graph.publish(std::move(next));
    return true;
}

bool EngineCore::routeChain(int32_t id, bool stereo, int input, int output)
{
    if (!findChain(id) || !validRouting(stereo, input, output))
        return false;
    auto next = std::make_unique<AudioSnapshot>(graph.current());
    auto& chain = *findChainById(next->chains, id);
    chain.input = input;
    chain.output = output;
    chain.width = stereo ? 2 : 1;
    graph.publish(std::move(next));
    return true;
}

bool EngineCore::nameChain(int32_t id, const char* name)
{
    if (!name || !findChain(id))
        return false;
    auto next = std::make_unique<AudioSnapshot>(graph.current());
    findChainById(next->chains, id)->name = juce::String::fromUTF8(name);
    graph.publish(std::move(next));
    return true;
}

Slot* EngineCore::findSlot(int32_t id, int index) const
{
    if (const auto* chain = findChain(id); chain && validSlot(index))
        return chain->slots[index].get();
    return nullptr;
}

bool EngineCore::unloadPlugin(int32_t id, int index)
{
    if (!findSlot(id, index))
        return false;
    auto next = std::make_unique<AudioSnapshot>(graph.current());
    findChainById(next->chains, id)->slots[index].reset();
    graph.publish(std::move(next));
    return true;
}

bool EngineCore::loadPlugin(int32_t id, int index, const char* identifier, juce::String& error)
{
    if (!findChain(id) || !validSlot(index) || !identifier)
    {
        error = "Invalid chain, slot, or plugin identifier.";
        return false;
    }
    auto plugin = plugins.create(juce::String::fromUTF8(identifier), sampleRate, blockSize, error);
    if (!plugin)
        return false;
    juce::PluginDescription description;
    plugin->fillInPluginDescription(description);
    return injectPlugin(id, index, std::move(plugin), error, description.pluginFormatName);
}

bool EngineCore::injectPlugin(int32_t id, int index, std::unique_ptr<juce::AudioProcessor> plugin,
                              juce::String& error, juce::String format)
{
    const auto* chain = findChain(id);
    if (!chain || !validSlot(index) || !plugin)
    {
        error = "Invalid chain, slot, or processor.";
        return false;
    }
    auto width = chain->width;
    if (!setLayout(*plugin, width))
    {
        width = 3 - width;
        if (!setLayout(*plugin, width))
        {
            error = "The plugin has no supported mono or stereo insert layout.";
            return false;
        }
    }
    auto slot = std::make_shared<Slot>(std::move(plugin), std::move(format), width, sampleRate, blockSize);
    auto next = std::make_unique<AudioSnapshot>(graph.current());
    findChainById(next->chains, id)->slots[index] = std::move(slot);
    graph.publish(std::move(next));
    return true;
}
}
