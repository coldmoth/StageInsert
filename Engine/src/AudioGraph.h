#pragma once

#include "ChainProcessor.h"
#include "AudioWorkgroupPool.h"
#include "StageInsertEngine.h"
#include <vector>

namespace si
{
struct AudioSnapshot
{
    std::vector<Chain> chains;
    std::vector<int> insertIndices, busIndices;
};

class AudioGraph
{
public:
    ~AudioGraph();
    const AudioSnapshot& current() const { return *owned; }
    void prepare(double rate, int blockSize);
    void publish(std::unique_ptr<AudioSnapshot>);
    void setPflBus(int32_t outputChannel, float trimDb) noexcept;
    void process(const float* const*, int, float* const*, int, int samples, int blockSize);
    void pollMasterMeters(SIMasterMeters& out) noexcept;
    int32_t lastNonzeroOutputCount() const noexcept { return lastNonzeroOutputChannelCount.load(std::memory_order_relaxed); }
    void resetMasterPeaks() noexcept;
    void resetMasterSafetyClamps() noexcept;

    AudioWorkgroupPool* workgroupPool = nullptr;
    std::atomic<bool>* multicoreEnabled = nullptr;
    bool forceMulticoreForTest = false;
    std::atomic<bool> globalBypass{false};
    std::atomic<uint64_t> safetyClampCount{0};

private:
    struct RenderPhaseContext {
        const AudioSnapshot* snapshot = nullptr;
        const std::vector<int>* indices = nullptr;
        int count = 0;
        bool bypass = false;
        uint64_t batchId = 0;
        std::atomic<bool> safety{false};
    };
    std::shared_ptr<AudioSnapshot> owned = std::make_shared<AudioSnapshot>();
    std::vector<std::shared_ptr<AudioSnapshot>> retiredSnapshots;
    std::shared_ptr<std::array<RenderPhaseContext, 8>> phaseContexts = std::make_shared<std::array<RenderPhaseContext, 8>>();
    size_t nextPhaseContext = 0;
    double currentSampleRate = 48000.0;
    uint64_t renderBatchCounter = 0;
    std::atomic<const AudioSnapshot*> active{owned.get()};
    std::atomic<uint64_t> callbackEpoch{0};
    std::array<std::atomic<float>, SI_MAX_OUTPUT_METERS> outputPeak{}, outputPeakHold{};
    std::array<std::atomic<bool>, SI_MAX_OUTPUT_METERS> outputClip{}, outputClamped{};
    std::atomic<int32_t> lastOutputChannelCount{0};
    std::atomic<int32_t> lastNonzeroOutputChannelCount{0};
    std::atomic<float> pflPeakL{0.0f}, pflPeakR{0.0f}, pflPeakHoldL{0.0f}, pflPeakHoldR{0.0f};
    std::atomic<bool> pflClip{false};
    juce::AudioBuffer<float> pflBuffer;
    std::atomic<int32_t> pflOutputChannel{-1};
    std::atomic<float> pflTrimDb{0.0f};
    int32_t activePflOut{-1};
    bool hasProcessedBlock{false};
    juce::LinearSmoothedValue<float> pflTrimRamp{1.0f};
    juce::LinearSmoothedValue<float> pflRouteRamp{0.0f};
};

static_assert(std::atomic<const AudioSnapshot*>::is_always_lock_free);
static_assert(std::atomic<uint64_t>::is_always_lock_free);
static_assert(std::atomic<int32_t>::is_always_lock_free);
static_assert(std::atomic<float>::is_always_lock_free);
static_assert(std::atomic<bool>::is_always_lock_free);
}
