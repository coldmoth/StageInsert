#include "EngineCore.h"
#include "AudioWorkgroupPool.h"
#include "CoreAudioMonitor.h"
#include "StageInsertEngine.h"

#include <algorithm>
#include <array>
#include <atomic>
#include <barrier>
#include <bit>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <memory>
#include <new>
#include <stdexcept>
#include <string>
#include <thread>
#if defined(_WIN32)
#include <malloc.h>
#include <windows.h>
#else
#include <pthread.h>
#include <malloc/malloc.h>
#endif
#include <chrono>

namespace
{
static_assert(std::atomic<uint64_t>::is_always_lock_free);
std::array<std::atomic<uint64_t>, 16> g_dspThreads{};
std::atomic<bool> g_trackDsp{false}, g_rtAllocCheckActive{false};
std::atomic<int> g_rtAllocCount{0};

uint64_t currentThreadId() noexcept
{
#if defined(_WIN32)
    return GetCurrentThreadId();
#else
    return reinterpret_cast<uint64_t>(pthread_self());
#endif
}

void trackDspThread() noexcept
{
    const auto self = currentThreadId();
    for (auto& slot : g_dspThreads) {
        auto value = slot.load(std::memory_order_relaxed);
        if (value == self) return;
        if (value == 0 && slot.compare_exchange_strong(value, self, std::memory_order_relaxed)) return;
    }
}
bool isTrackedDspThread(uint64_t self) noexcept
{
    for (const auto& slot : g_dspThreads)
        if (slot.load(std::memory_order_relaxed) == self) return true;
    return false;
}
void recordAllocation() noexcept
{
    if (g_rtAllocCheckActive.load(std::memory_order_relaxed) && isTrackedDspThread(currentThreadId()))
        g_rtAllocCount.fetch_add(1, std::memory_order_relaxed);
}

void* allocate(std::size_t size, std::size_t alignment = 0)
{
    recordAllocation();
    size = std::max(size, std::size_t{1});
    if (alignment == 0)
    {
        if (auto* ptr = std::malloc(size))
            return ptr;
    }
    else
    {
#if defined(_WIN32)
        if (auto* ptr = _aligned_malloc(size, alignment))
            return ptr;
#else
        void* ptr = nullptr;
        if (posix_memalign(&ptr, alignment, size) == 0)
            return ptr;
#endif
    }
    throw std::bad_alloc();
}

void freeAligned(void* ptr) noexcept
{
#if defined(_WIN32)
    _aligned_free(ptr);
#else
    std::free(ptr);
#endif
}
}

void* operator new(std::size_t size) { return allocate(size); }
void* operator new[](std::size_t size) { return allocate(size); }
void* operator new(std::size_t size, std::align_val_t align) { return allocate(size, static_cast<std::size_t>(align)); }
void* operator new[](std::size_t size, std::align_val_t align) { return allocate(size, static_cast<std::size_t>(align)); }
void operator delete(void* ptr) noexcept { std::free(ptr); }
void operator delete[](void* ptr) noexcept { std::free(ptr); }
void operator delete(void* ptr, std::size_t) noexcept { std::free(ptr); }
void operator delete[](void* ptr, std::size_t) noexcept { std::free(ptr); }
void operator delete(void* ptr, std::align_val_t) noexcept { freeAligned(ptr); }
void operator delete[](void* ptr, std::align_val_t) noexcept { freeAligned(ptr); }
void operator delete(void* ptr, std::size_t, std::align_val_t) noexcept { freeAligned(ptr); }
void operator delete[](void* ptr, std::size_t, std::align_val_t) noexcept { freeAligned(ptr); }

namespace
{
constexpr std::array blockSizes{16, 32, 64, 128, 256, 512};
constexpr int channels = 6;
constexpr int maxSamples = blockSizes.back();
constexpr float nan = std::numeric_limits<float>::quiet_NaN();

void require(bool condition, const char* message)
{
    if (!condition)
        throw std::runtime_error(message);
}

struct Signal
{
    using Buffers = std::array<std::array<float, maxSamples>, channels>;
    Buffers input{}, output{};
    std::array<const float*, channels> inputs{};
    std::array<float*, channels> outputs{};
    uint32_t seed = 0x1234abcd;

    Signal()
    {
        for (int c = 0; c < channels; ++c)
        {
            inputs[c] = input[c].data();
            outputs[c] = output[c].data();
        }
    }

    void fill(int samples)
    {
        for (int c = 0; c < channels; ++c)
            for (int i = 0; i < samples; ++i)
            {
                seed = 1664525u * seed + 1013904223u;
                input[c][i] = static_cast<float>(static_cast<int>(seed >> 24) - 128) / 1024.0f;
            }
        for (auto& channel : output)
            std::fill_n(channel.begin(), samples, nan);
    }

    void process(SIEngine& engine, int samples)
    {
        engine.core.processOfflineBlock(inputs.data(), channels, outputs.data(), channels, samples);
    }

    bool safe(int samples) const
    {
        for (const auto& channel : output)
            for (int i = 0; i < samples; ++i)
                if (!std::isfinite(channel[i]) || std::abs(channel[i]) > 1.0f)
                    return false;
        return true;
    }
};

class MockProcessor : public juce::AudioProcessor
{
public:
    MockProcessor(bool stereo, float gain, int delay, std::atomic<int>* workerCalls = nullptr)
        : AudioProcessor(layout(stereo)), gain(gain), delay(delay), workerCalls(workerCalls)
    {
        setLatencySamples(delay);
    }

    void prepareToPlay(double, int) override
    {
        history = {};
        cursor = 0;
    }
    void releaseResources() override {}
    void processBlock(juce::AudioBuffer<float>& audio, juce::MidiBuffer&) override
    {
        if (g_trackDsp.load(std::memory_order_relaxed)) trackDspThread();
        if (workerCalls && currentThreadId() != g_dspThreads[0].load(std::memory_order_relaxed) && g_rtAllocCheckActive.load(std::memory_order_relaxed))
            workerCalls->fetch_add(1, std::memory_order_relaxed);

        if (delay == 0)
        {
            audio.applyGain(gain);
            return;
        }

        for (int i = 0; i < audio.getNumSamples(); ++i)
        {
            for (int c = 0; c < audio.getNumChannels(); ++c)
            {
                auto* samples = audio.getWritePointer(c);
                const auto delayed = history[c][cursor];
                history[c][cursor] = samples[i] * gain;
                samples[i] = delayed;
            }
            if (++cursor == delay)
                cursor = 0;
        }
    }

    const juce::String getName() const override { return "Stress test processor"; }
    double getTailLengthSeconds() const override { return 0.0; }
    bool acceptsMidi() const override { return false; }
    bool producesMidi() const override { return false; }
    bool hasEditor() const override { return false; }
    juce::AudioProcessorEditor* createEditor() override { return nullptr; }
    int getNumPrograms() override { return 1; }
    int getCurrentProgram() override { return 0; }
    void setCurrentProgram(int) override {}
    const juce::String getProgramName(int) override { return {}; }
    void changeProgramName(int, const juce::String&) override {}
    void getStateInformation(juce::MemoryBlock&) override {}
    void setStateInformation(const void*, int) override {}

private:
    static BusesProperties layout(bool stereo)
    {
        const auto channelSet = stereo ? juce::AudioChannelSet::stereo() : juce::AudioChannelSet::mono();
        return BusesProperties().withInput("Input", channelSet, true).withOutput("Output", channelSet, true);
    }

    float gain;
    int delay;
    std::atomic<int>* workerCalls;
    std::array<std::array<float, 128>, 2> history{};
    int cursor = 0;
};

void inject(SIEngine& engine, int id, int slot, std::unique_ptr<juce::AudioProcessor> plugin)
{
    juce::String error;
    if (!engine.core.injectPlugin(id, slot, std::move(plugin), error))
        throw std::runtime_error("Inject mock processor: " + error.toStdString());
}

template <std::size_t count>
struct GraphIds
{
    std::array<int, count> chains{};
    std::array<int, 2> buses{};
};

template <std::size_t count>
GraphIds<count> buildGraph(SIEngine& engine, bool mixedLayouts = false, std::atomic<int>* workerCalls = nullptr)
{
    GraphIds<count> ids;
    for (int b = 0; b < 2; ++b)
    {
        ids.buses[b] = si_engine_add_bus(&engine, "Stress bus", true, 2 * b);
        require(ids.buses[b] > 0, "Add stress bus");
        inject(engine, ids.buses[b], 0, std::make_unique<MockProcessor>(true, 0.75f, 19 + 6 * b, workerCalls));
    }

    for (std::size_t i = 0; i < count; ++i)
    {
        const bool stereo = !mixedLayouts || i % 3 != 1;
        const int id = si_engine_add_chain(&engine, "Stress insert", stereo, static_cast<int>(i % 3) * 2, 0);
        require(id > 0, "Add stress insert");
        ids.chains[i] = id;
        require(si_engine_set_chain_output_bus(&engine, id, ids.buses[i % 2]), "Route stress insert to bus");
        inject(engine, id, 0, std::make_unique<MockProcessor>(stereo, 0.3f + 0.07f * i, 0, workerCalls));
        inject(engine, id, 1, std::make_unique<MockProcessor>(stereo, 1.0f, 7 + 4 * static_cast<int>(i), workerCalls));
        if (mixedLayouts)
        {
            require(si_engine_set_chain_params(&engine, id, static_cast<float>(i) - 6.0f,
                                               i % 2 == 0, false, false, 0.25f + 0.1f * i),
                    "Set varied insert trim, polarity and wet/dry");
            require(si_engine_set_chain_pfl(&engine, id, i % 3 == 0), "Set insert PFL");
        }
    }
    if (mixedLayouts)
    {
        require(si_engine_set_pfl_bus(&engine, 4, -4.0f), "Route PFL to the dedicated hardware pair");
        require(si_engine_set_chain_pfl(&engine, ids.buses[1], true), "Set bus PFL");
    }
    return ids;
}

SIAudioStatus readStatus(SIEngine& engine)
{
    SIAudioStatus status{};
    require(si_engine_get_audio_status(&engine, &status), "Read audio status");
    return status;
}

struct AllocationGuard
{
    AllocationGuard()
    {
        g_rtAllocCheckActive.store(true, std::memory_order_release);
    }

    ~AllocationGuard()
    {
        g_rtAllocCheckActive.store(false, std::memory_order_release);
    }
};

class ActiveProcessorCall
{
public:
    ActiveProcessorCall(std::atomic<int>& count, std::atomic<bool>& overlap) : activeCount(count)
    {
        if (activeCount.fetch_add(1) != 0)
            overlap.store(true);
    }

    ~ActiveProcessorCall() { activeCount.fetch_sub(1); }

private:
    std::atomic<int>& activeCount;
};

class StatefulOverlapProcessor final : public MockProcessor
{
public:
    StatefulOverlapProcessor() : MockProcessor(true, 0.5f, 0) {}

    void processBlock(juce::AudioBuffer<float>& audio, juce::MidiBuffer& midi) override
    {
        const ActiveProcessorCall call(activeCount, overlapDetected);
        ++audioCalls;
        std::this_thread::yield();
        MockProcessor::processBlock(audio, midi);
    }

    void setStateInformation(const void* data, int size) override
    {
        using namespace std::chrono_literals;
        const ActiveProcessorCall call(activeCount, overlapDetected);
        require(size == sizeof(int), "Unexpected stress state size");
        int latency = 0;
        std::memcpy(&latency, data, sizeof(latency));
        // A block already past this slot at entry may finish first. Wait for
        // two completions so the audio thread must also traverse this slot
        // while setStateInformation is active.
        const int before = finishedBlocks.load();
        const auto deadline = std::chrono::steady_clock::now() + 50ms;
        while (finishedBlocks.load() - before < 2 && std::chrono::steady_clock::now() < deadline)
            std::this_thread::yield();
        require(finishedBlocks.load() - before >= 2, "Audio did not progress inside state restore");
        setLatencySamples(latency);
        ++stateCalls;
    }

    std::atomic<int> activeCount{0}, audioCalls{0}, stateCalls{0}, finishedBlocks{0};
    std::atomic<bool> overlapDetected{false};
};

void concurrentStateRestoreAndDsp()
{
    using namespace std::chrono_literals;
    SIEngine engine;
    si_engine_set_multicore_enabled(&engine, false);
    const int id = si_engine_add_chain(&engine, "State restore stress", true, 0, 0);
    require(id > 0, "Create state restore stress chain");
    auto plugin = std::make_unique<StatefulOverlapProcessor>();
    auto* processor = plugin.get();
    inject(engine, id, 0, std::move(plugin));

    for (auto& thread : g_dspThreads)
        thread.store(0, std::memory_order_relaxed);
    g_rtAllocCount.store(0, std::memory_order_relaxed);
    std::atomic<bool> unsafeOutput{false};
    std::atomic<bool> stopAudio{false};
    std::thread audio([&] {
        Signal signal;
        trackDspThread();
        while (!stopAudio.load(std::memory_order_acquire))
        {
            signal.fill(maxSamples);
            {
                const AllocationGuard guard;
                signal.process(engine, maxSamples);
            }
            ++processor->finishedBlocks;
            if (!signal.safe(maxSamples))
                unsafeOutput.store(true);
        }
    });
    struct AudioGuard { std::atomic<bool>& stop; std::thread& t; ~AudioGuard() { stop.store(true, std::memory_order_release); if (t.joinable()) t.join(); } } audioGuard{stopAudio, audio};

    constexpr int writes = 180;
    juce::String error;
    for (int i = 0; i < writes; ++i)
    {
        // Require a fresh DSP entry between writes so neither side can run its
        // entire workload before the other starts.
        const int before = processor->audioCalls.load();
        const auto deadline = std::chrono::steady_clock::now() + 100ms;
        while (processor->audioCalls.load() == before && std::chrono::steady_clock::now() < deadline)
            std::this_thread::yield();
        require(processor->audioCalls.load() > before, "DSP did not make progress during state restore stress");
        const int latency = (i % 31) + 1;
        if (!engine.core.setSlotState(id, 0, &latency, sizeof(latency), error))
            throw std::runtime_error("Concurrent state restore failed: " + error.toStdString());
        require(engine.core.findSlot(id, 0)->pluginLatency() == latency, "Concurrent restore left stale latency");
    }
    stopAudio.store(true, std::memory_order_release);
    audio.join();
    require(processor->stateCalls.load() == writes && processor->activeCount.load() == 0,
            "All state calls and DSP calls must complete");
    require(!processor->overlapDetected.load(), "Processing overlapped state restore");
    require(!unsafeOutput.load(), "State restore stress produced unsafe output");
    require(g_rtAllocCount.load(std::memory_order_relaxed) == 0, "DSP allocated during concurrent state restore");
}

void zeroAllocationRtProcess()
{
    for (const bool multicore : {false, true})
    {
        std::atomic<int> workerCalls{0};
        SIEngine engine;
        buildGraph<6>(engine, false, &workerCalls);
        si_engine_set_multicore_enabled(&engine, multicore);
        Signal signal;
        for (auto& slot : g_dspThreads) slot.store(0, std::memory_order_relaxed);
        trackDspThread();
        g_trackDsp.store(true, std::memory_order_relaxed);
        for (int n = 0; n < 200; ++n)
        {
            signal.fill(maxSamples);
            signal.process(engine, maxSamples);
        }

#if defined(__APPLE__)
        malloc_statistics_t before{}, after{};
        if (!multicore) malloc_zone_statistics(nullptr, &before);
#endif
        g_rtAllocCount.store(0, std::memory_order_relaxed);
        for (int n = 0; n < 200; ++n)
        {
            const int samples = blockSizes[n % blockSizes.size()];
            signal.fill(samples);
            {
                const AllocationGuard guard;
                signal.process(engine, samples);
            }
            require(signal.safe(samples), "Allocation test produced unsafe output");
        }
#if defined(__APPLE__)
        if (!multicore) {
            malloc_zone_statistics(nullptr, &after);
            require(after.blocks_in_use == before.blocks_in_use, "Serial DSP changed malloc blocks in use");
        }
#endif
        g_trackDsp.store(false, std::memory_order_relaxed);
        const int allocations = g_rtAllocCount.load(std::memory_order_relaxed);
        if (allocations != 0)
            throw std::runtime_error(std::string(multicore ? "Multicore" : "Serial")
                                     + " DSP allocations: " + std::to_string(allocations));
        if (!multicore) require(workerCalls.load(std::memory_order_relaxed) == 0, "Serial DSP used a worker");
    }
}

void multicoreBitExactEquivalence()
{
    SIEngine parallel, serial;
    const auto parallelIds = buildGraph<8>(parallel, true);
    const auto serialIds = buildGraph<8>(serial, true);
    si_engine_set_multicore_enabled(&parallel, true);
    si_engine_set_multicore_enabled(&serial, false);
    Signal a, b;
    std::array<bool, channels> heardSignal{};
    for (int n = 0; n < 500; ++n)
    {
        if (n == 250)
        {
            require(si_engine_set_chain_pfl(&parallel, parallelIds.chains[1], true), "Change parallel PFL");
            require(si_engine_set_chain_pfl(&serial, serialIds.chains[1], true), "Change serial PFL");
        }

        const int samples = blockSizes[n % blockSizes.size()];
        a.fill(samples);
        b.input = a.input;
        for (auto& channel : b.output)
            std::fill_n(channel.begin(), samples, nan);
        a.process(parallel, samples);
        b.process(serial, samples);
        for (int c = 0; c < channels; ++c)
            for (int i = 0; i < samples; ++i)
            {
                const auto actual = a.output[c][i];
                const auto expected = b.output[c][i];
                // Compare exact float bits, which also enforces the requested 1e-6 tolerance.
                if (!std::isfinite(actual) || std::bit_cast<uint32_t>(actual) != std::bit_cast<uint32_t>(expected))
                    throw std::runtime_error("Parallel/serial mismatch at block " + std::to_string(n)
                                             + ", channel " + std::to_string(c) + ", sample " + std::to_string(i));
                heardSignal[c] |= std::abs(expected) > 0.001f;
            }
    }
    require(std::ranges::all_of(heardSignal, [](bool heard) { return heard; }), "Every hardware channel must carry audio");
}

void multicoreChaosSoak()
{
    SIEngine engine;
    si_engine_set_multicore_enabled(&engine, true);
    const auto ids = buildGraph<6>(engine);
    constexpr int rounds = 100;
    constexpr int blocksPerRound = 20;
    std::barrier<> roundBoundary(2);
    int firstUnsafeBlock = -1;
    std::thread audio([&] {
        Signal signal;
        for (int round = 0; round < rounds; ++round)
        {
            roundBoundary.arrive_and_wait();
            for (int n = 0; n < blocksPerRound; ++n)
            {
                const int block = round * blocksPerRound + n;
                const int samples = blockSizes[block % 4];
                signal.fill(samples);
                signal.process(engine, samples);
                if (!signal.safe(samples) && firstUnsafeBlock < 0)
                    firstUnsafeBlock = block;
            }
            roundBoundary.arrive_and_wait();
        }
    });

    bool commandsSucceeded = true;
    for (int round = 0; round < rounds; ++round)
    {
        roundBoundary.arrive_and_wait();
        const int target = ids.chains[round % ids.chains.size()];
        const int bus = ids.buses[(round / 6 + 1) % ids.buses.size()];
        commandsSucceeded &= si_engine_set_chain_params(&engine, target, -9.0f + round % 16,
                                                         round % 5 == 0, round % 11 == 0, round % 7 == 0,
                                                         0.25f * (round % 5));
        commandsSucceeded &= si_engine_set_slot_bypass(&engine, target, 0, round % 5 == 0);
        commandsSucceeded &= si_engine_set_slot_deactivated(&engine, target, 1, round % 7 == 0);
        commandsSucceeded &= si_engine_set_chain_pfl(&engine, target, round % 5 < 3);
        commandsSucceeded &= si_engine_set_pfl_bus(&engine, round % 11 == 0 ? SI_CHANNEL_UNASSIGNED : 4,
                                                   -12.0f + round % 13);
        si_engine_set_global_bypass(&engine, round % 13 == 0);
        si_engine_reset_all_peaks(&engine);
        commandsSucceeded &= si_engine_set_chain_output_bus(&engine, target, bus);
        const auto temporary = si_engine_add_chain(&engine, "Temporary insert", true, 0, 0);
        commandsSucceeded &= temporary > 0;
        if (temporary > 0)
        {
            commandsSucceeded &= si_engine_set_chain_output_bus(&engine, temporary, bus);
            commandsSucceeded &= si_engine_remove_chain(&engine, temporary);
        }
        roundBoundary.arrive_and_wait();
    }
    audio.join();
    require(commandsSucceeded, "A concurrent control command failed");
    if (firstUnsafeBlock >= 0)
        throw std::runtime_error("Unsafe output at chaos block " + std::to_string(firstUnsafeBlock));
}

class PoisonProcessor final : public MockProcessor
{
public:
    PoisonProcessor() : MockProcessor(true, 1.0f, 0) {}

    void processBlock(juce::AudioBuffer<float>& audio, juce::MidiBuffer&) override
    {
        constexpr float inf = std::numeric_limits<float>::infinity();
        constexpr std::array poison{nan, inf, -inf, 1000.0f, -1000.0f, 0.25f};
        for (int c = 0; c < audio.getNumChannels(); ++c)
            std::copy(poison.begin(), poison.end(), audio.getWritePointer(c));
    }
};

class SpyProcessor final : public MockProcessor
{
public:
    SpyProcessor() : MockProcessor(true, 1.0f, 0) {}

    void processBlock(juce::AudioBuffer<float>& audio, juce::MidiBuffer&) override
    {
        for (int c = 0; c < audio.getNumChannels(); ++c)
            for (int i = 0; i < audio.getNumSamples(); ++i)
            {
                const auto sample = audio.getSample(c, i);
                safe &= std::isfinite(sample) && std::abs(sample) <= 16.0f;
            }
        ++calls;
    }

    bool safe = true;
    int calls = 0;
};

void perSlotNanIsolationAndClamp()
{
    SIEngine engine;
    const int bus = si_engine_add_bus(&engine, "Safety bus", true, 0);
    const int chain = si_engine_add_chain(&engine, "Unsafe insert", true, 0, SI_CHANNEL_UNASSIGNED);
    require(bus > 0 && chain > 0 && si_engine_set_chain_output_bus(&engine, chain, bus), "Route safety insert");
    inject(engine, chain, 0, std::make_unique<PoisonProcessor>());
    auto spy = std::make_unique<SpyProcessor>();
    const auto* observed = spy.get();
    inject(engine, chain, 1, std::move(spy));
    inject(engine, bus, 0, std::make_unique<MockProcessor>(true, 0.5f, 0));

    Signal signal;
    for (const int samples : blockSizes)
    {
        signal.fill(samples);
        signal.process(engine, samples);
        require(signal.safe(samples), "Hardware output escaped the safety clamp");
        for (int c = 0; c < 2; ++c)
        {
            const auto& out = signal.output[c];
            require(out[0] == 0.0f && out[1] == 0.0f && out[2] == 0.0f, "Nonfinite input must become silence");
            require(out[3] == 1.0f && out[4] == -1.0f, "Hardware must clamp both polarities at 0 dBFS");
            require(out[5] == 0.125f, "Finite sample must survive both slots and the bus gain");
        }
    }
    require(observed->safe && observed->calls == static_cast<int>(blockSizes.size()),
            "Downstream slot must see only finite inputs within +/-16 on every block");
    require(readStatus(engine).safety_clamp_count > 0, "Safety clamps must be reported");
    si_engine_reset_safety_clamps(&engine);
    require(readStatus(engine).safety_clamp_count == 0, "Safety-clamp reset must clear the counter");
}

void coreAudioMonitorReconnect()
{
    si::DesiredAudioConfig desired;
    const juce::String usb{"USB Console"}, splitIn{"USB Interface In"}, splitOut{"USB Interface Out"};
    const juce::StringArray onboardIn{"MacBook Pro Microphone"}, onboardOut{"MacBook Pro Speakers"};
    auto available = [&](const juce::StringArray& inputs, const juce::StringArray& outputs) {
        return si::CoreAudioMonitor::available(desired, inputs, outputs);
    };

    require(!available({}, {}), "No device configuration has been requested");
    desired.hasDesired = true;
    desired.inputName = usb;
    desired.outputName = usb;
    require(available({onboardIn[0], usb}, {onboardOut[0], usb}), "USB device present in both directions");
    require(!available(onboardIn, onboardOut), "Unplugged USB must not fall back to built-in devices");
    require(available({usb}, {usb}), "Returning USB is available again");

    desired.inputName.clear();
    require(available({}, {usb}) && !available({}, onboardOut), "Output-only request still requires its exact output");
    desired.inputName = usb;
    desired.outputName.clear();
    require(available({usb}, {}) && !available(onboardIn, {}), "Input-only request still requires its exact input");
    desired.inputName.clear();
    require(available({}, {}), "Disabled input and output require no devices");

    desired.inputName = splitIn;
    desired.outputName = splitOut;
    require(available({splitIn}, {splitOut}), "Split input and output pair is present");
    require(!available({splitIn}, onboardOut) && !available(onboardIn, {splitOut}),
            "Split pair requires both configured directions");
    require(!available({splitOut}, {splitIn}), "Devices swapped between directions cannot satisfy the split pair");
}

void telemetryAndControls()
{
    SIEngine engine;
    const int chain = si_engine_add_chain(&engine, "PDC insert", true, 0, 0);
    const int bus = si_engine_add_bus(&engine, "PDC bus", true, SI_CHANNEL_UNASSIGNED);
    require(chain > 0 && bus > 0, "Create PDC routing");
    inject(engine, chain, 0, std::make_unique<MockProcessor>(true, 1.0f, 37));
    inject(engine, bus, 0, std::make_unique<MockProcessor>(true, 1.0f, 23));
    require(readStatus(engine).max_plugin_latency_samples == 37, "Standalone path uses insert latency");
    require(si_engine_set_chain_output_bus(&engine, chain, bus), "Route PDC insert to bus");
    require(readStatus(engine).max_plugin_latency_samples == 60, "Routed path adds insert and bus latency");
    require(si_engine_set_slot_bypass(&engine, chain, 0, true), "Bypass PDC slot");
    require(readStatus(engine).max_plugin_latency_samples == 60, "Bypassed slot retains PDC latency");
    require(si_engine_set_slot_deactivated(&engine, chain, 0, true), "Deactivate PDC insert slot");
    require(readStatus(engine).max_plugin_latency_samples == 23, "Only bus latency remains");
    require(si_engine_set_slot_deactivated(&engine, bus, 0, true), "Deactivate PDC bus slot");
    require(readStatus(engine).max_plugin_latency_samples == 0, "Inactive slots contribute zero latency");

    const auto initial = readStatus(engine);
    require(si_engine_get_multicore_enabled(&engine) && initial.multicore_enabled
                && initial.multicore_worker_count > 0
                && initial.multicore_worker_count == engine.core.workgroupPool.activeWorkerCount(),
            "Multicore defaults enabled with active workers");
    si_engine_set_multicore_enabled(&engine, false);
    const auto disabled = readStatus(engine);
    require(!si_engine_get_multicore_enabled(&engine) && !disabled.multicore_enabled && disabled.multicore_worker_count == 0,
            "Disabling multicore clears reported workers");
    si_engine_set_multicore_enabled(&engine, true);
    const auto enabled = readStatus(engine);
    require(si_engine_get_multicore_enabled(&engine) && enabled.multicore_enabled
                && enabled.multicore_worker_count == initial.multicore_worker_count,
            "Re-enabling multicore restores reported workers");

    si_engine_reset_peak_cpu(nullptr);
    si_engine_reset_safety_clamps(nullptr);
    si_engine_reset_peak_cpu(&engine);
    si_engine_reset_safety_clamps(&engine);
    const auto reset = readStatus(engine);
    require(reset.peak_cpu_load == 0.0f && reset.safety_clamp_count == 0, "Offline telemetry is zero after resets");
}
}

namespace {
struct WorkerStallControl
{
    const std::thread::id audioThreadId = std::this_thread::get_id();
    std::atomic<int> stalledChain{-1};
    std::atomic<bool> release{false}, doubleEnterDetected{false};

    void unblock()
    {
        release.store(true);
        release.notify_all();
    }
};

class WorkerStallProcessor final : public MockProcessor
{
public:
    WorkerStallProcessor(int channel, std::shared_ptr<WorkerStallControl> control)
        : MockProcessor(false, 0.5f, 0), channel(channel), control(std::move(control)) {}

    void processBlock(juce::AudioBuffer<float>& audio, juce::MidiBuffer& midi) override
    {
        using namespace std::chrono_literals;
        const ActiveProcessorCall call(activeInChain, control->doubleEnterDetected);
        if (!control->release.load())
        {
            if (std::this_thread::get_id() == control->audioThreadId)
            {
                // Give a woken worker time to claim work before the caller drains the batch.
                const auto deadline = std::chrono::steady_clock::now() + 5ms;
                while (control->stalledChain.load() < 0 && !control->release.load()
                       && std::chrono::steady_clock::now() < deadline)
                    std::this_thread::yield();
            }
            else
            {
                int unclaimed = -1;
                if (control->stalledChain.compare_exchange_strong(unclaimed, channel))
                    control->release.wait(false);
            }
        }
        MockProcessor::processBlock(audio, midi);
    }

    std::atomic<int> activeInChain{0};

private:
    int channel;
    std::shared_ptr<WorkerStallControl> control;
};

void workgroupStalledWorkerRecovery()
{
    using namespace std::chrono_literals;
    const auto control = std::make_shared<WorkerStallControl>();
    std::atomic<bool> multicore{true};
    si::AudioWorkgroupPool pool;
    pool.setDispatchTimeoutOverrideNs(2'000'000ULL);
    si::AudioGraph graph;
    graph.workgroupPool = &pool;
    graph.multicoreEnabled = &multicore;
    graph.forceMulticoreForTest = true;
    graph.prepare(48000.0, maxSamples);

    auto initial = std::make_unique<si::AudioSnapshot>();
    std::array<WorkerStallProcessor*, 4> processors{};
    for (int c = 0; c < 4; ++c)
    {
        si::Chain chain{};
        chain.id = c + 1;
        chain.input = chain.output = c;
        chain.width = 1;
        chain.state = std::make_shared<si::ChainState>(48000.0);
        chain.state->prepare(48000.0, maxSamples);
        if (c != 0)
        {
            auto plugin = std::make_unique<WorkerStallProcessor>(c, control);
            processors[c] = plugin.get();
            chain.slots[0] = std::make_shared<si::Slot>(std::move(plugin), "test", 1, 48000.0, maxSamples);
        }
        initial->chains.push_back(std::move(chain));
    }
    graph.publish(std::move(initial));

    // Release even if a regression makes process() or publish() wait on the worker.
    // The test checks the release flag before accepting any result from the stalled phase.
    std::atomic<bool> stopWatchdog{false};
    std::thread watchdog([control, &stopWatchdog] {
        const auto deadline = std::chrono::steady_clock::now() + 150ms;
        while (!stopWatchdog.load(std::memory_order_acquire) && std::chrono::steady_clock::now() < deadline)
            std::this_thread::sleep_for(1ms);
        control->unblock();
    });
    struct WatchdogGuard { std::atomic<bool>& stop; std::thread& t; ~WatchdogGuard() { stop.store(true, std::memory_order_release); if (t.joinable()) t.join(); } } watchdogGuard{stopWatchdog, watchdog};

    Signal signal;
    constexpr int samples = 64;
    for (int c = 0; c < channels; ++c)
        signal.input[c].fill((c + 1) * 0.125f);
    const auto process = [&] {
        graph.process(signal.inputs.data(), channels, signal.outputs.data(), channels, samples, maxSamples);
    };
    const auto checkOutputs = [&](int stalled, int firstInput) {
        for (int c = 0; c < channels; ++c)
        {
            const float expected = c == stalled || c >= 4 ? 0.0f
                : c == 0 ? signal.input[firstInput][0] : 0.5f * signal.input[c][0];
            for (int i = 0; i < samples; ++i)
                require(signal.output[c][i] == expected, "Unexpected output during workgroup stall or recovery");
        }
    };
    const auto start = std::chrono::steady_clock::now();
    process();
    require(std::chrono::steady_clock::now() - start < 100ms && !control->release.load(),
            "AudioGraph::process waited for the stalled worker");
    const int stalled = control->stalledChain.load();
    require(stalled > 0 && stalled < 4 && pool.stallCount() >= 1 && pool.inFlightWorkerCount() > 0,
            "Expected timed-out dispatch with a worker still in flight");
    require(processors[stalled]->activeInChain.load() == 1, "Stalled processor must still be active");
    checkOutputs(stalled, 0);

    const std::weak_ptr<si::ChainState> retiredState = graph.current().chains.front().state;
    for (int n = 0; n < 10; ++n)
    {
        if (n == 5)
        {
            auto updated = std::make_unique<si::AudioSnapshot>(graph.current());
            updated->chains.front().input = 4;
            updated->chains.front().state = std::make_shared<si::ChainState>(48000.0);
            updated->chains.front().state->prepare(48000.0, maxSamples);
            const auto publishStart = std::chrono::steady_clock::now();
            graph.publish(std::move(updated));
            require(std::chrono::steady_clock::now() - publishStart < 100ms && !control->release.load(),
                    "AudioGraph::publish waited for the stalled worker");
            require(!retiredState.expired(), "Publication reclaimed the old snapshot while a worker held it");
        }
        process();
        require(!control->release.load() && processors[stalled]->activeInChain.load() == 1,
                "Worker must stay stalled through serial fallback and publication");
        require(!control->doubleEnterDetected.load(), "A stalled chain was entered twice");
        checkOutputs(stalled, n >= 5 ? 4 : 0);
    }

    control->unblock();
    stopWatchdog.store(true, std::memory_order_release);
    watchdog.join();
    const auto deadline = std::chrono::steady_clock::now() + 500ms;
    while (pool.inFlightWorkerCount() != 0 && std::chrono::steady_clock::now() < deadline)
        std::this_thread::yield();
    require(pool.inFlightWorkerCount() == 0, "Released worker did not quiesce");
    const auto stallsBeforeRecovery = pool.stallCount();
    graph.publish(std::make_unique<si::AudioSnapshot>(graph.current()));
    require(retiredState.expired(), "Quiescent publication did not reclaim the retired snapshot");
    process();
    checkOutputs(-1, 4);
    require(!control->doubleEnterDetected.load() && pool.stallCount() == stallsBeforeRecovery,
            "Workgroup did not recover cleanly");
}

void workgroupConcurrentConfigureAndClosedBatch()
{
    si::AudioWorkgroupPool pool;
    std::atomic<int> calls{0};
    auto job = [](void* ctx, int) { static_cast<std::atomic<int>*>(ctx)->fetch_add(1, std::memory_order_relaxed); };
    std::thread configure([&] { for (int i = 0; i < 200; ++i) pool.configureWorkgroup({}); });
    for (int i = 0; i < 1000; ++i) pool.dispatch(8, job, &calls);
    configure.join();
    require(calls.load() == 8000, "Concurrent configuration lost work");
    const auto start = std::chrono::steady_clock::now();
    for (int i = 0; i < 1000; ++i) pool.dispatch(2, job, &calls);
    require(std::chrono::steady_clock::now() - start < std::chrono::seconds(5), "Closed batches stalled");
}
void coreAudioMonitorBackoffBeyondSixRetries()
{
    int retries = 0, cooldown = 0, attempts = 0;
    for (int tick = 0; tick < 30; ++tick) {
        if (si::CoreAudioMonitor::stepReconnectBackoff(retries, cooldown)) ++attempts;
    }
    require(attempts == 10, "Reconnect did not continue every six ticks after six attempts");
}
}

int main()
{
    juce::ScopedJuceInitialiser_GUI gui;
    struct Test
    {
        const char* name;
        void (*run)();
    };
    constexpr Test tests[]{
        {"workgroupConcurrentConfigureAndClosedBatch", workgroupConcurrentConfigureAndClosedBatch},
        {"coreAudioMonitorBackoffBeyondSixRetries", coreAudioMonitorBackoffBeyondSixRetries},
        {"zeroAllocationRtProcess", zeroAllocationRtProcess},
        {"multicoreBitExactEquivalence", multicoreBitExactEquivalence},
        {"multicoreChaosSoak", multicoreChaosSoak},
        {"perSlotNanIsolationAndClamp", perSlotNanIsolationAndClamp},
        {"coreAudioMonitorReconnect", coreAudioMonitorReconnect},
        {"telemetryAndControls", telemetryAndControls},
        {"concurrentStateRestoreAndDsp", concurrentStateRestoreAndDsp},
        {"workgroupStalledWorkerRecovery", workgroupStalledWorkerRecovery},
    };
    int failures = 0;
    for (const auto& test : tests)
    {
        try
        {
            test.run();
            std::printf("PASS %s\n", test.name);
        }
        catch (const std::exception& error)
        {
            ++failures;
            std::fprintf(stderr, "FAIL %s: %s\n", test.name, error.what());
        }
    }
    return failures == 0 ? EXIT_SUCCESS : EXIT_FAILURE;
}
