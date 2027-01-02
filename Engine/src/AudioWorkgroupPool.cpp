#include "AudioWorkgroupPool.h"
#include <juce_events/juce_events.h>
#include <algorithm>
#include <chrono>
#if defined(__APPLE__)
#include <os/os_sync_wait_on_address.h>
#include <pthread/qos.h>
#elif defined(_WIN32)
#include <windows.h>
#include <avrt.h>
#endif
namespace si {
namespace {
#if defined(_WIN32)
static_assert(std::atomic<uint32_t>::is_always_lock_free);
static_assert(sizeof(std::atomic<uint32_t>) == sizeof(uint32_t));
#endif

void wakeWorker(std::atomic<uint32_t>& epoch)
{
    epoch.fetch_add(1, std::memory_order_release);
#if defined(_WIN32)
    WakeByAddressSingle(&epoch);
#else
    if (__builtin_available(macOS 14.4, *))
        os_sync_wake_by_address_any(&epoch, sizeof(uint32_t), OS_SYNC_WAKE_BY_ADDRESS_NONE);
    else epoch.notify_one();
#endif
}
void waitWorker(std::atomic<uint32_t>& epoch, uint32_t seen)
{
    while (epoch.load(std::memory_order_acquire) == seen)
    {
#if defined(_WIN32)
        WaitOnAddress(&epoch, &seen, sizeof(uint32_t), INFINITE);
#else
        if (__builtin_available(macOS 14.4, *))
            os_sync_wait_on_address(&epoch, seen, sizeof(uint32_t), OS_SYNC_WAIT_ON_ADDRESS_NONE);
        else epoch.wait(seen, std::memory_order_acquire);
#endif
    }
}
template <typename Predicate> bool waitBounded(Predicate done)
{
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(500);
    while (!done()) {
        if (std::chrono::steady_clock::now() >= deadline) return false;
        std::this_thread::yield();
    }
    return true;
}
}
AudioWorkgroupPool::AudioWorkgroupPool() : state(std::make_shared<PoolState>())
{
    state->maxWorkers = std::clamp(static_cast<int>(std::thread::hardware_concurrency()) - 1, 1, 7);
    state->activeWorkers.store(state->maxWorkers, std::memory_order_relaxed);
    for (int i = 0; i < state->maxWorkers; ++i)
        threads[i] = std::thread([s = state, i] { run(s, i); });
}
AudioWorkgroupPool::~AudioWorkgroupPool()
{
    {
        std::lock_guard lock(state->configMutex);
        state->configuring.store(true, std::memory_order_seq_cst);
        waitBounded([&] { return state->inDispatch.load(std::memory_order_seq_cst) == 0; });
        state->stopping.store(true, std::memory_order_release);
        for (int i = 0; i < state->maxWorkers; ++i) wakeWorker(state->workerStates[i].wakeEpoch);
    }
    waitBounded([&] {
        for (int i = 0; i < state->maxWorkers; ++i)
            if (!state->workerStates[i].exited.load(std::memory_order_acquire)) return false;
        return true;
    });
    for (int i = 0; i < state->maxWorkers; ++i)
        if (threads[i].joinable()) {
            if (state->workerStates[i].exited.load(std::memory_order_acquire)) threads[i].join();
            else threads[i].detach();
        }
}
int AudioWorkgroupPool::activeWorkerCount() const noexcept { return state->activeWorkers.load(std::memory_order_relaxed); }
int AudioWorkgroupPool::inFlightWorkerCount() const noexcept { return state->inFlightWorkers.load(std::memory_order_acquire); }
uint64_t AudioWorkgroupPool::stallCount() const noexcept { return state->stalls.load(std::memory_order_relaxed); }
void AudioWorkgroupPool::setDispatchTimeoutOverrideNs(uint64_t ns) noexcept { state->dispatchTimeoutOverrideNs.store(ns, std::memory_order_relaxed); }
void AudioWorkgroupPool::pinUntilQuiescent(std::shared_ptr<void> obj)
{
    if (obj) {
        std::lock_guard lock(state->configMutex);
        state->pinnedLifetimes.push_back(std::move(obj));
        state->hasPinnedLifetimes.store(true, std::memory_order_release);
    }
}
void AudioWorkgroupPool::configureWorkgroup(const juce::AudioWorkgroup& wg)
{
    std::lock_guard lock(state->configMutex);
    state->configuring.store(true, std::memory_order_seq_cst);
    if (!waitBounded([&] { return state->inDispatch.load(std::memory_order_seq_cst) == 0; }) ||
        !waitBounded([&] { return state->configRemaining.load(std::memory_order_acquire) == 0; })) {
        state->activeWorkers.store(0, std::memory_order_relaxed);
        state->configuring.store(false, std::memory_order_release);
        return;
    }
    const auto parallel = wg ? wg.getMaxParallelThreadCount() : static_cast<size_t>(state->maxWorkers + 1);
    state->activeWorkers.store(static_cast<int>(std::min(static_cast<size_t>(state->maxWorkers), parallel > 0 ? parallel - 1 : 0)), std::memory_order_relaxed);
    state->pendingWorkgroup = wg;
    state->configRemaining.store(state->maxWorkers, std::memory_order_relaxed);
    state->configGen.fetch_add(1, std::memory_order_release);
    for (int i = 0; i < state->maxWorkers; ++i) wakeWorker(state->workerStates[i].wakeEpoch);
    if (!waitBounded([&] { return state->configRemaining.load(std::memory_order_acquire) == 0; }))
        state->activeWorkers.store(0, std::memory_order_relaxed);
    state->configuring.store(false, std::memory_order_release);
}
void AudioWorkgroupPool::steal(PoolState::Batch& batch) noexcept
{
    for (int index; (index = batch.nextItem.fetch_add(1, std::memory_order_relaxed)) < batch.totalItems;)
        batch.jobFn(batch.jobCtx, index);
}
bool AudioWorkgroupPool::dispatch(int count, void (*fn)(void*, int), void* ctx, uint64_t timeoutNs) noexcept
{
    const auto inlineWork = [&] { for (int i = 0; i < count; ++i) fn(ctx, i); };
    if (state->configuring.load(std::memory_order_acquire)) { inlineWork(); return true; }
    state->inDispatch.fetch_add(1, std::memory_order_seq_cst);
    if (state->configuring.load(std::memory_order_seq_cst)) {
        state->inDispatch.fetch_sub(1, std::memory_order_release);
        inlineWork(); return true;
    }
    const auto countWorkers = std::min(activeWorkerCount(), count - 1);
    auto& batch = state->batches[nextBatchSlot++ % PoolState::kBatchSlots];
    if (countWorkers <= 0 || state->inFlightWorkers.load(std::memory_order_acquire) > 0 ||
        (batch.state.load(std::memory_order_acquire) & ~PoolState::kClosedBit) != 0) {
        inlineWork(); state->inDispatch.fetch_sub(1, std::memory_order_release); return true;
    }
    batch.jobFn = fn; batch.jobCtx = ctx; batch.totalItems = count;
    batch.nextItem.store(0, std::memory_order_relaxed);
    batch.state.store(0, std::memory_order_release);
    state->currentBatch.store(static_cast<uint32_t>(&batch - state->batches.data()), std::memory_order_release);
    for (int i = 0; i < countWorkers; ++i) wakeWorker(state->workerStates[i].wakeEpoch);
    steal(batch);
    batch.state.fetch_or(PoolState::kClosedBit, std::memory_order_acq_rel);
    const auto overrideNs = state->dispatchTimeoutOverrideNs.load(std::memory_order_relaxed);
    const auto effectiveNs = overrideNs > 0 ? overrideNs : (timeoutNs > 0 ? timeoutNs : 20'000'000ULL);
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::nanoseconds(effectiveNs);
    unsigned spins = 0;
    while ((batch.state.load(std::memory_order_acquire) & ~PoolState::kClosedBit) != 0) {
        if (spins++ < 256) {
#if defined(__aarch64__)
            asm volatile("yield");
#endif
        } else if (std::chrono::steady_clock::now() >= deadline) {
            batch.nextItem.store(count, std::memory_order_release);
            state->stalls.fetch_add(1, std::memory_order_relaxed);
            state->inDispatch.fetch_sub(1, std::memory_order_release);
            return false;
        } else std::this_thread::yield();
    }
    state->inDispatch.fetch_sub(1, std::memory_order_release);
    return true;
}
void AudioWorkgroupPool::run(std::shared_ptr<PoolState> s, int idx)
{
#if defined(__APPLE__)
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
#elif defined(_WIN32)
    DWORD taskIndex = 0;
    struct ScopedMmcss
    {
        HANDLE handle;
        ~ScopedMmcss() { if (handle) AvRevertMmThreadCharacteristics(handle); }
    } mmcss{AvSetMmThreadCharacteristicsW(L"Pro Audio", &taskIndex)};
#endif
    juce::WorkgroupToken token;
    uint32_t seenWake = 0, seenConfig = 0;
    for (;;) {
        auto& worker = s->workerStates[idx];
        waitWorker(worker.wakeEpoch, seenWake);
        seenWake = worker.wakeEpoch.load(std::memory_order_acquire);
        if (s->stopping.load(std::memory_order_acquire)) break;
        const auto targetCfg = s->configGen.load(std::memory_order_acquire);
        if (seenConfig != targetCfg) {
            token.reset();
            if (s->pendingWorkgroup) s->pendingWorkgroup.join(token);
            seenConfig = targetCfg;
            s->configRemaining.fetch_sub(1, std::memory_order_acq_rel);
            continue;
        }
        s->inFlightWorkers.fetch_add(1, std::memory_order_acq_rel);
        auto& batch = s->batches[s->currentBatch.load(std::memory_order_acquire)];
        auto current = batch.state.load(std::memory_order_acquire);
        while ((current & PoolState::kClosedBit) == 0) {
            if (batch.state.compare_exchange_weak(current, current + 1, std::memory_order_acq_rel, std::memory_order_acquire)) {
                juce::ScopedNoDenormals noDenormals;
                steal(batch);
                batch.state.fetch_sub(1, std::memory_order_release);
                break;
            }
        }
        s->inFlightWorkers.fetch_sub(1, std::memory_order_release);
    }
    token.reset();
    s->workerStates[idx].exited.store(true, std::memory_order_release);
    if (s->hasPinnedLifetimes.load(std::memory_order_acquire)
        && s->inFlightWorkers.load(std::memory_order_acquire) == 0) {
        std::vector<std::shared_ptr<void>> pinned;
        {
            std::lock_guard lock(s->configMutex);
            bool allExited = true;
            for (int i = 0; i < s->maxWorkers; ++i)
                if (!s->workerStates[i].exited.load(std::memory_order_acquire)) { allExited = false; break; }
            if (allExited && !s->pinnedLifetimes.empty()) {
                pinned.swap(s->pinnedLifetimes);
                s->hasPinnedLifetimes.store(false, std::memory_order_release);
            }
        }
        if (!pinned.empty()) {
            auto holder = std::make_shared<std::vector<std::shared_ptr<void>>>(std::move(pinned));
            if (auto* mm = juce::MessageManager::getInstanceWithoutCreating()) {
                if (!mm->callAsync([holder]() mutable { holder->clear(); }))
                    holder.reset();
            }
        }
    }
}
}
