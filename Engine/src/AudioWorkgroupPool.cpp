#include "AudioWorkgroupPool.h"
#include <algorithm>
#include <os/os_sync_wait_on_address.h>
#include <pthread/qos.h>
namespace si {
namespace {
void wakeWorker(std::atomic<uint32_t>& epoch)
{
    epoch.fetch_add(1, std::memory_order_release);
    if (__builtin_available(macOS 14.4, *))
        os_sync_wake_by_address_any(&epoch, sizeof(uint32_t), OS_SYNC_WAKE_BY_ADDRESS_NONE);
    else epoch.notify_one();
}
void waitWorker(std::atomic<uint32_t>& epoch, uint32_t seen)
{
    while (epoch.load(std::memory_order_acquire) == seen)
        if (__builtin_available(macOS 14.4, *))
            os_sync_wait_on_address(&epoch, seen, sizeof(uint32_t), OS_SYNC_WAIT_ON_ADDRESS_NONE);
        else epoch.wait(seen, std::memory_order_acquire);
}
}
AudioWorkgroupPool::AudioWorkgroupPool()
    : maxWorkers(std::clamp(static_cast<int>(std::thread::hardware_concurrency()) - 1, 1, 7))
{
    activeWorkers.store(maxWorkers, std::memory_order_relaxed);
    for (int i = 0; i < maxWorkers; ++i)
        workers[i].thread = std::thread([this, i] { run(workers[i]); });
}
AudioWorkgroupPool::~AudioWorkgroupPool()
{
    std::lock_guard lock(configMutex);
    configuring.store(true, std::memory_order_seq_cst);
    while (inDispatch.load(std::memory_order_seq_cst) != 0) std::this_thread::yield();
    stopping.store(true, std::memory_order_release);
    for (int i = 0; i < maxWorkers; ++i) wakeWorker(workers[i].wakeEpoch);
    for (int i = 0; i < maxWorkers; ++i) workers[i].thread.join();
}
void AudioWorkgroupPool::configureWorkgroup(const juce::AudioWorkgroup& wg)
{
    std::lock_guard lock(configMutex);
    configuring.store(true, std::memory_order_seq_cst);
    while (inDispatch.load(std::memory_order_seq_cst) != 0) std::this_thread::yield();
    const auto parallel = wg ? wg.getMaxParallelThreadCount() : static_cast<size_t>(maxWorkers + 1);
    activeWorkers.store(static_cast<int>(std::min(static_cast<size_t>(maxWorkers), parallel > 0 ? parallel - 1 : 0)), std::memory_order_relaxed);
    pendingWorkgroup = wg;
    configRemaining.store(maxWorkers, std::memory_order_relaxed);
    configGen.fetch_add(1, std::memory_order_release);
    for (int i = 0; i < maxWorkers; ++i) wakeWorker(workers[i].wakeEpoch);
    while (configRemaining.load(std::memory_order_acquire) != 0) std::this_thread::yield();
    configuring.store(false, std::memory_order_release);
}
void AudioWorkgroupPool::steal() noexcept
{
    for (int index; (index = nextItem.fetch_add(1, std::memory_order_relaxed)) < totalItems;)
        jobFn(jobCtx, index);
}
void AudioWorkgroupPool::dispatch(int count, void (*fn)(void*, int), void* ctx) noexcept
{
    const auto inlineWork = [&] { for (int i = 0; i < count; ++i) fn(ctx, i); };
    if (configuring.load(std::memory_order_acquire)) { inlineWork(); return; }
    inDispatch.fetch_add(1, std::memory_order_seq_cst);
    if (configuring.load(std::memory_order_seq_cst)) {
        inDispatch.fetch_sub(1, std::memory_order_release);
        inlineWork(); return;
    }
    const auto countWorkers = std::min(activeWorkerCount(), count - 1);
    if (countWorkers <= 0) {
        inlineWork();
        inDispatch.fetch_sub(1, std::memory_order_release);
        return;
    }
    jobFn = fn; jobCtx = ctx; totalItems = count;
    nextItem.store(0, std::memory_order_relaxed);
    batchState.store(0, std::memory_order_release);
    for (int i = 0; i < countWorkers; ++i) wakeWorker(workers[i].wakeEpoch);
    steal();
    batchState.fetch_or(kClosedBit, std::memory_order_acq_rel);
    unsigned spins = 0;
    while ((batchState.load(std::memory_order_acquire) & ~kClosedBit) != 0) {
        if (spins++ < 256) {
#if defined(__aarch64__)
            asm volatile("yield");
#endif
        } else std::this_thread::yield();
    }
    inDispatch.fetch_sub(1, std::memory_order_release);
}
void AudioWorkgroupPool::run(Worker& worker)
{
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    juce::WorkgroupToken token;
    uint32_t seenWake = 0, seenConfig = 0;
    for (;;) {
        waitWorker(worker.wakeEpoch, seenWake);
        seenWake = worker.wakeEpoch.load(std::memory_order_acquire);
        if (stopping.load(std::memory_order_acquire)) break;
        const auto targetCfg = configGen.load(std::memory_order_acquire);
        if (seenConfig != targetCfg) {
            token.reset();
            if (pendingWorkgroup) pendingWorkgroup.join(token);
            seenConfig = targetCfg;
            configRemaining.fetch_sub(1, std::memory_order_acq_rel);
            continue;
        }
        uint32_t state = batchState.load(std::memory_order_acquire);
        while ((state & kClosedBit) == 0) {
            if (batchState.compare_exchange_weak(state, state + 1, std::memory_order_acq_rel, std::memory_order_acquire)) {
                juce::ScopedNoDenormals noDenormals;
                steal();
                batchState.fetch_sub(1, std::memory_order_release);
                break;
            }
        }
    }
    token.reset();
}
}
