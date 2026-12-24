#pragma once

#include "ChainProcessor.h"
#include "AudioWorkgroupPool.h"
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
    const AudioSnapshot& current() const { return *owned; }
    void prepare(double rate, int blockSize);
    void publish(std::unique_ptr<AudioSnapshot>);
    void setPflBus(int32_t outputChannel, float trimDb) noexcept;
    void process(const float* const*, int, float* const*, int, int samples, int blockSize);

    AudioWorkgroupPool* workgroupPool = nullptr;
    std::atomic<bool>* multicoreEnabled = nullptr;
    bool forceMulticoreForTest = false;
    std::atomic<bool> globalBypass{false};
    std::atomic<uint64_t> safetyClampCount{0};

private:
    std::unique_ptr<AudioSnapshot> owned = std::make_unique<AudioSnapshot>();
    std::atomic<const AudioSnapshot*> active{owned.get()};
    std::atomic<uint64_t> callbackEpoch{0};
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
