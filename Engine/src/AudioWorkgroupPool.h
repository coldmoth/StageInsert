#pragma once
#include <juce_audio_basics/juce_audio_basics.h>
#include <array>
#include <atomic>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>
namespace si {
class AudioWorkgroupPool {
public:
    AudioWorkgroupPool();
    ~AudioWorkgroupPool();
    void configureWorkgroup(const juce::AudioWorkgroup&);
    int activeWorkerCount() const noexcept;
    int inFlightWorkerCount() const noexcept;
    uint64_t stallCount() const noexcept;
    void setDispatchTimeoutOverrideNs(uint64_t) noexcept;
    void pinUntilQuiescent(std::shared_ptr<void>);
    bool dispatch(int, void (*)(void*, int), void*, uint64_t timeoutNs = 20'000'000ULL) noexcept;
private:
    struct PoolState {
        static constexpr int kBatchSlots = 8;
        static constexpr uint32_t kClosedBit = 1u << 31;
        struct alignas(64) WorkerState { std::atomic<uint32_t> wakeEpoch{0}; std::atomic<bool> exited{false}; };
        struct alignas(64) Batch {
            void (*jobFn)(void*, int) = nullptr;
            void* jobCtx = nullptr;
            int totalItems = 0;
            std::atomic<int> nextItem{0};
            std::atomic<uint32_t> state{kClosedBit};
        };
        std::array<WorkerState, 7> workerStates;
        std::array<Batch, kBatchSlots> batches;
        int maxWorkers = 1;
        std::mutex configMutex;
        std::atomic<bool> configuring{false}, stopping{false}, hasPinnedLifetimes{false};
        std::atomic<int> inDispatch{0}, activeWorkers{0}, configRemaining{0}, inFlightWorkers{0};
        std::atomic<uint32_t> currentBatch{0}, configGen{0};
        std::atomic<uint64_t> stalls{0}, dispatchTimeoutOverrideNs{0};
        juce::AudioWorkgroup pendingWorkgroup;
        std::vector<std::shared_ptr<void>> pinnedLifetimes;
    };
    static void run(std::shared_ptr<PoolState>, int);
    static void steal(PoolState::Batch&) noexcept;
    std::shared_ptr<PoolState> state;
    std::array<std::thread, 7> threads;
    uint32_t nextBatchSlot = 0;
};
}
