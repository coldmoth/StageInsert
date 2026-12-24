#pragma once
#include <juce_audio_basics/juce_audio_basics.h>
#include <array>
#include <atomic>
#include <thread>
#include <mutex>
namespace si {
class AudioWorkgroupPool {
public:
    AudioWorkgroupPool();
    ~AudioWorkgroupPool();
    void configureWorkgroup(const juce::AudioWorkgroup&);
    int activeWorkerCount() const noexcept { return activeWorkers.load(std::memory_order_relaxed); }
    void dispatch(int, void (*)(void*, int), void*) noexcept;
private:
    struct alignas(64) Worker { std::atomic<uint32_t> wakeEpoch{0}; std::thread thread; };
    void run(Worker&);
    void steal() noexcept;
    std::array<Worker, 7> workers;
    int maxWorkers;
    static constexpr uint32_t kClosedBit = 1u << 31;
    std::mutex configMutex;
    std::atomic<bool> configuring{false}, stopping{false};
    std::atomic<int> inDispatch{0}, activeWorkers{0}, nextItem{0}, configRemaining{0};
    std::atomic<uint32_t> batchState{kClosedBit}, configGen{0};
    juce::AudioWorkgroup pendingWorkgroup;
    void (*jobFn)(void*, int) = nullptr;
    void* jobCtx = nullptr;
    int totalItems = 0;
};
}
