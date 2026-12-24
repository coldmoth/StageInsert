#pragma once

#include "EditorSession.h"
#include <juce_audio_processors/juce_audio_processors.h>
#include <array>
#include <atomic>
#include <cstdint>
#include <memory>
#include <vector>
#include <algorithm>

namespace si
{
constexpr int maxBlockSize = 4096;
constexpr int kMaxPdcDelaySamples = 262143;
using Scratch = std::array<std::array<float, maxBlockSize>, 2>;

struct ParamEvent
{
    uint64_t instanceId;
    int32_t paramIndex;
    float value;
    uint32_t generation;
};

class ParamChangeQueue
{
public:
    static constexpr uint32_t capacity = 512;
    static constexpr uint32_t overflowCapacity = 16;

    ParamChangeQueue() noexcept;
    bool tryPush(uint64_t instanceId, int32_t paramIndex, float value) noexcept;
    bool tryPop(ParamEvent& out) noexcept;
    void resetForNewGeneration() noexcept;

    std::atomic<bool> active{false};
    std::atomic<uint32_t> generation{1};
    std::atomic<bool> overflowed{false};
    std::array<std::atomic<uint64_t>, overflowCapacity> overflowInstances{};
    std::atomic<uint32_t> overflowWrite{0};

private:
    static_assert(std::atomic<uint32_t>::is_always_lock_free);
    static_assert(std::atomic<bool>::is_always_lock_free);
    static_assert(std::atomic<uint64_t>::is_always_lock_free);
    struct Entry
    {
        std::atomic<uint32_t> seq{0};
        ParamEvent event{};
    };

    std::array<Entry, capacity> entries;
    std::atomic<uint32_t> writeIndex{0};
    uint32_t readIndex = 0;
};

class DryDelayLine
{
public:
    void prepare(int minCapacity)
    {
        size_t capacity = 1;
        while (capacity < static_cast<size_t>(std::max(1, minCapacity))) capacity <<= 1;
        for (auto& channel : data) channel.assign(capacity, 0.0f);
        mask = capacity - 1;
        writePos = 0;
    }
    void reset() noexcept { for (auto& channel : data) std::fill(channel.begin(), channel.end(), 0.0f); writePos = 0; }
    int maxDelay() const noexcept { return data[0].empty() ? 0 : static_cast<int>(mask); }
    void push(float l, float r) noexcept { if (data[0].empty()) return; data[0][writePos] = l; data[1][writePos] = r; writePos = (writePos + 1) & mask; }
    float read(int channel, int delaySamples) const noexcept { return data[0].empty() ? 0.0f : data[static_cast<size_t>(channel)][(writePos - 1 - static_cast<size_t>(std::clamp(delaySamples, 0, maxDelay()))) & mask]; }
private:
    std::array<std::vector<float>, 2> data;
    size_t mask = 0, writePos = 0;
};

struct Slot
{
    Slot(std::unique_ptr<juce::AudioProcessor>, juce::String format, int channels, double rate, int blockSize,
         std::shared_ptr<ParamChangeQueue> queue = {});
    ~Slot();
    void prepare(double rate, int blockSize);
    void process(Scratch&, int channels, int samples);
    void process(Scratch&, int channels, int samples, bool slotDeactivated, bool* safetyTriggered = nullptr);
    bool contributesAudioDelay(bool slotDeactivated) const noexcept;
    int pluginLatency() const noexcept;
    int currentLatency() const noexcept;
    void closeEditor();
    bool setStateSafe(const void*, size_t, juce::String&);
    std::unique_ptr<juce::AudioProcessor> releaseProcessor();

    std::unique_ptr<juce::AudioProcessor> processor;
    std::unique_ptr<juce::AudioProcessorEditor> editor;
    std::unique_ptr<EditorSession> session;
    const uint64_t instanceID;
    juce::String pluginIdentifier;
    const juce::String name, format;
    void initialiseBypass(bool value)
    {
        bypassed.store(value);
        mix.setCurrentAndTargetValue(value ? 0.0f : 1.0f);
    }
    void initialiseDeactivated(bool value)
    {
        deactivated.store(value, std::memory_order_relaxed);
        activeMix.setCurrentAndTargetValue(value ? 0.0f : 1.0f);
    }
    const int width;
    const bool hasEditor;
    std::atomic<int> cachedLatency{0};
    std::atomic<int>& latency = cachedLatency;
    std::atomic<bool> stateQuiesceRequested{false};
    std::atomic<uint32_t> processEpoch{0};
    std::atomic<bool> bypassed{false};
    std::atomic<bool> deactivated{false};
    std::atomic<int32_t> suppressedParamIndex{-1};

private:
    struct ParamListener final : juce::AudioProcessorListener
    {
        ParamListener(Slot& slot, std::shared_ptr<ParamChangeQueue> queue)
            : slot(slot), queue(std::move(queue)) {}

        void audioProcessorParameterChanged(juce::AudioProcessor*, int paramIndex, float newValue) noexcept override;
        void audioProcessorChanged(juce::AudioProcessor*, const ChangeDetails&) override;

        Slot& slot;
        const std::shared_ptr<ParamChangeQueue> queue;
    };

    ParamListener paramListener;
    DryDelayLine dryDelay;
    Scratch delayedDry{};
    Scratch rawDry{};
    int validDrySamples{0};
    juce::SmoothedValue<float> activeMix{1.0f};
    juce::AudioBuffer<float> wet;
    juce::AudioBuffer<float> buffer;
    juce::MidiBuffer midi;
    juce::SmoothedValue<float> mix{1.0f};
    bool prepared = false;
};

struct PeakAccumulator
{
    void reset() noexcept { resetGeneration.fetch_add(1, std::memory_order_release); }

    float read() const noexcept
    {
        const auto applied = appliedGeneration.load(std::memory_order_acquire);
        const auto peak = published.load(std::memory_order_acquire);
        return applied == resetGeneration.load(std::memory_order_acquire) ? peak : 0.0f;
    }

    void beginBlock() noexcept
    {
        const auto requested = resetGeneration.load(std::memory_order_acquire);
        if (requested != generation)
        {
            generation = requested;
            maximum = 0.0f;
        }
    }

    void finishBlock(float peak) noexcept
    {
        maximum = std::max(maximum, peak);
        published.store(maximum, std::memory_order_release);
        appliedGeneration.store(generation, std::memory_order_release);
    }

private:
    std::atomic<uint64_t> resetGeneration{0}, appliedGeneration{0};
    std::atomic<float> published{0};
    // Only the audio thread accesses these fields.
    uint64_t generation = 0;
    float maximum = 0;
};

struct ChainState
{
    explicit ChainState(double rate);
    void prepare(double rate, int blockSize);

    std::atomic<float> trim{1.0f}, polarity{1.0f}, wetDry{1.0f};
    std::atomic<bool> muted{false}, bypassed{false}, snapMuteZero{false};
    std::atomic<bool> pfl{false};
    std::array<std::atomic<float>, 2> inPeak{}, outPeak{};
    PeakAccumulator inHold, outHold;

    Scratch dry{}, wet{}, rawInput{};
    std::atomic<bool> renderBusy{false};
    std::atomic<uint64_t> renderedBatchId{0};
    juce::AudioBuffer<float> busAccumBuffer, outScratch, pflScratch;
    bool renderedHasPfl = false, renderedActive = false;
    DryDelayLine dryDelay;
    int activeDryDelay{-1}, prevDryDelay{0};
    juce::SmoothedValue<float> dryDelayRamp{1.0f};
    juce::SmoothedValue<float> trimRamp{1.0f}, polarityRamp{1.0f}, muteRamp{1.0f};
    juce::SmoothedValue<float> wetDryRamp{1.0f}, bypassRamp{1.0f};
    juce::LinearSmoothedValue<float> pflRamp{0.0f};
};

struct Chain
{
    int32_t id;
    int input, output, width;
    juce::String name;
    std::shared_ptr<ChainState> state;
    std::array<std::shared_ptr<Slot>, SI_MAX_SLOTS_PER_CHAIN> slots{};
    bool isBus = false;
    int32_t outputBusId = 0;
    ChainState* targetBusState = nullptr;
    int32_t targetBusChannels = 0;

    int latency() const;
    void process(const float* const*, int, float* const*, int, int offset, int samples, bool globalBypass,
                 float* pflL = nullptr, float* pflR = nullptr, bool* safetyTriggered = nullptr) const;
    void render(const float* const*, int, int offset, int samples, bool globalBypass,
                std::atomic<bool>& safetyTriggered) const;
    bool renderPrepared(int samples, bool globalBypass, uint64_t batchId, std::atomic<bool>& safetyTriggered) const;
    void sumToOutputs(float* const*, int, int offset, int samples, float* pflL, float* pflR) const;
private:
    void renderBody(int samples, bool globalBypass, std::atomic<bool>& safetyTriggered) const;
};

float sanitize(float sample) noexcept;
}
