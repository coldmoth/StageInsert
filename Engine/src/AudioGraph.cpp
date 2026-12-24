#include "AudioGraph.h"
#include <algorithm>
#include <thread>

namespace si
{
namespace
{
void atomicMax(std::atomic<float>& peak, float value) noexcept
{
    auto current = peak.load(std::memory_order_relaxed);
    if (value > current && !peak.compare_exchange_weak(current, value, std::memory_order_relaxed))
    {
        // The graph is the only writer of nonzero values. A poll or reset can only clear
        // the peak, so a store after a failed CAS also handles spurious failure without retrying.
        peak.store(value, std::memory_order_relaxed);
    }
}

float meterMagnitude(float value) noexcept
{
    return std::isfinite(value) ? std::abs(value) : 16.0f;
}
}

void AudioGraph::pollMasterMeters(SIMasterMeters& out) noexcept
{
    out.output_count = lastOutputChannelCount.load(std::memory_order_relaxed);
    for (int c = 0; c < SI_MAX_OUTPUT_METERS; ++c)
    {
        out.output_peaks[c] = outputPeak[c].exchange(0.0f, std::memory_order_relaxed);
        out.output_peak_holds[c] = outputPeakHold[c].load(std::memory_order_relaxed);
        out.output_clips[c] = outputClip[c].load(std::memory_order_relaxed);
        out.output_clamped[c] = outputClamped[c].load(std::memory_order_relaxed);
    }
    out.pfl_peak_l = pflPeakL.exchange(0.0f, std::memory_order_relaxed);
    out.pfl_peak_r = pflPeakR.exchange(0.0f, std::memory_order_relaxed);
    out.pfl_peak_hold_l = pflPeakHoldL.load(std::memory_order_relaxed);
    out.pfl_peak_hold_r = pflPeakHoldR.load(std::memory_order_relaxed);
    out.pfl_clip = pflClip.load(std::memory_order_relaxed);
}

void AudioGraph::resetMasterPeaks() noexcept
{
    for (int c = 0; c < SI_MAX_OUTPUT_METERS; ++c)
    {
        outputPeakHold[c].store(0.0f, std::memory_order_relaxed);
        outputClip[c].store(false, std::memory_order_relaxed);
    }
    pflPeakHoldL.store(0.0f, std::memory_order_relaxed);
    pflPeakHoldR.store(0.0f, std::memory_order_relaxed);
    pflClip.store(false, std::memory_order_relaxed);
}

void AudioGraph::resetMasterSafetyClamps() noexcept
{
    for (auto& clamped : outputClamped)
        clamped.store(false, std::memory_order_relaxed);
}

AudioGraph::~AudioGraph()
{
    if (workgroupPool && workgroupPool->inFlightWorkerCount() > 0) {
        workgroupPool->pinUntilQuiescent(phaseContexts);
        workgroupPool->pinUntilQuiescent(owned);
        for (const auto& snapshot : retiredSnapshots) workgroupPool->pinUntilQuiescent(snapshot);
    }
}
void AudioGraph::prepare(double rate, int blockSize)
{
    currentSampleRate = rate;
    pflBuffer.setSize(2, blockSize);
    pflTrimRamp.reset(rate, 0.010);
    pflTrimRamp.setCurrentAndTargetValue(juce::Decibels::decibelsToGain(pflTrimDb.load(std::memory_order_relaxed)));
    pflRouteRamp.reset(rate, 0.010);
    activePflOut = pflOutputChannel.load(std::memory_order_acquire);
    pflRouteRamp.setCurrentAndTargetValue(activePflOut >= 0 ? 1.0f : 0.0f);
    hasProcessedBlock = false;
}

void AudioGraph::setPflBus(int32_t outputChannel, float trimDb) noexcept
{
    pflTrimDb.store(trimDb, std::memory_order_relaxed);
    pflOutputChannel.store(outputChannel, std::memory_order_release);
}

void AudioGraph::publish(std::unique_ptr<AudioSnapshot> next)
{
    next->insertIndices.clear();
    next->busIndices.clear();
    for (size_t i = 0; i < next->chains.size(); ++i)
        (next->chains[i].isBus ? next->busIndices : next->insertIndices).push_back(static_cast<int>(i));
    // One writer and one serial reader. With both atomics in the same sequentially
    // consistent order, a reader of the retired pointer must either have finished
    // or have entered an odd epoch before the writer samples it.
    std::shared_ptr<AudioSnapshot> sharedNext(std::move(next));
    active.store(sharedNext.get());
    const auto epoch = callbackEpoch.load();
    if ((epoch & 1u) != 0)
        while (callbackEpoch.load() == epoch)
            std::this_thread::yield();
    if (owned) retiredSnapshots.push_back(std::move(owned));
    owned = std::move(sharedNext);
    if (!workgroupPool || workgroupPool->inFlightWorkerCount() == 0) retiredSnapshots.clear();
}

void AudioGraph::process(const float* const* inputs, int inputCount, float* const* outputs,
                         int outputCount, int samples, int blockSize)
{
    juce::ScopedNoDenormals noDenormals;
    const auto meteredOutputs = std::min<int32_t>(outputCount, SI_MAX_OUTPUT_METERS);
    if (meteredOutputs > 0)
        lastNonzeroOutputChannelCount.store(meteredOutputs, std::memory_order_relaxed);
    lastOutputChannelCount.store(meteredOutputs, std::memory_order_relaxed);
    for (int c = 0; c < outputCount; ++c)
        if (outputs[c])
            std::fill_n(outputs[c], samples, 0.0f);

    callbackEpoch.fetch_add(1);
    const auto* snapshot = active.load();
    const auto bypass = globalBypass.load(std::memory_order_relaxed);
    std::atomic<bool> safetyTriggered{false};
    for (int offset = 0; offset < samples;)
    {
        const auto count = std::min(blockSize, samples - offset);
        pflBuffer.clear(0, count);
        auto* pflL = pflBuffer.getWritePointer(0);
        auto* pflR = pflBuffer.getWritePointer(1);
        for (const auto& chain : snapshot->chains)
            if (chain.isBus && !chain.state->renderBusy.exchange(true, std::memory_order_acq_rel)) {
                chain.state->busAccumBuffer.clear(0, count);
                chain.state->renderBusy.store(false, std::memory_order_release);
            }
        const auto renderPhase = [&](const std::vector<int>& indices)
        {
            int activePlugins = 0;
            for (const auto index : indices)
                for (const auto& slot : snapshot->chains[index].slots)
                    if (slot && !slot->deactivated.load(std::memory_order_relaxed)
                        && !slot->bypassed.load(std::memory_order_relaxed))
                    {
                        ++activePlugins;
                        break;
                    }
            const auto batchId = ++renderBatchCounter;
            for (const auto index : indices) {
                const auto& chain = snapshot->chains[index];
                if (!chain.isBus && !chain.state->renderBusy.exchange(true, std::memory_order_acq_rel)) {
                    for (int c = 0; c < chain.width; ++c) {
                        if (chain.input >= 0 && inputs && chain.input + c < inputCount && inputs[chain.input + c])
                            std::copy_n(inputs[chain.input + c] + offset, count, chain.state->rawInput[c].data());
                        else
                            std::fill_n(chain.state->rawInput[c].data(), count, 0.0f);
                    }
                    chain.state->renderBusy.store(false, std::memory_order_release);
                }
            }
            const auto render = [](void* context, int index) {
                auto& c = *static_cast<RenderPhaseContext*>(context);
                c.snapshot->chains[(*c.indices)[index]].renderPrepared(c.count, c.bypass, c.batchId, c.safety);
            };
            if (multicoreEnabled && multicoreEnabled->load(std::memory_order_relaxed) && workgroupPool
                && workgroupPool->activeWorkerCount() > 0 && workgroupPool->inFlightWorkerCount() == 0
                && (activePlugins >= 2 || (forceMulticoreForTest && indices.size() >= 2))) {
                auto& ctx = (*phaseContexts)[nextPhaseContext++ % phaseContexts->size()];
                ctx.snapshot = snapshot; ctx.indices = &indices; ctx.count = count;
                ctx.bypass = bypass; ctx.batchId = batchId; ctx.safety.store(false, std::memory_order_relaxed);
                const auto blockDurationNs = static_cast<uint64_t>(1.0e9 * count / currentSampleRate);
                workgroupPool->dispatch(static_cast<int>(indices.size()), render, &ctx,
                                        std::max<uint64_t>(4'000'000ULL, blockDurationNs * 2));
                if (ctx.safety.load(std::memory_order_relaxed)) safetyTriggered.store(true, std::memory_order_relaxed);
            } else {
                for (const auto index : indices)
                    snapshot->chains[index].renderPrepared(count, bypass, batchId, safetyTriggered);
            }
            for (const auto index : indices) {
                const auto& chain = snapshot->chains[index];
                if (!chain.state->renderBusy.exchange(true, std::memory_order_acq_rel)) {
                    if (chain.state->renderedBatchId.load(std::memory_order_acquire) == batchId)
                        chain.sumToOutputs(outputs, outputCount, offset, count, pflL, pflR);
                    chain.state->renderBusy.store(false, std::memory_order_release);
                }
            }
        };
        renderPhase(snapshot->insertIndices);
        renderPhase(snapshot->busIndices);

        const auto desiredPflOut = pflOutputChannel.load(std::memory_order_acquire);
        if (!hasProcessedBlock && activePflOut != desiredPflOut)
        {
            activePflOut = desiredPflOut;
            pflRouteRamp.setCurrentAndTargetValue(activePflOut >= 0 ? 1.0f : 0.0f);
        }
        hasProcessedBlock = true;

        pflTrimRamp.setTargetValue(juce::Decibels::decibelsToGain(pflTrimDb.load(std::memory_order_relaxed)));
        float blockPflL = 0.0f, blockPflR = 0.0f;
        for (int i = 0; i < count; ++i)
        {
            if (activePflOut != desiredPflOut)
            {
                if (activePflOut >= 0)
                {
                    pflRouteRamp.setTargetValue(0.0f);
                    if (!pflRouteRamp.isSmoothing() && pflRouteRamp.getCurrentValue() == 0.0f)
                    {
                        activePflOut = desiredPflOut;
                        pflRouteRamp.setTargetValue(activePflOut >= 0 ? 1.0f : 0.0f);
                    }
                }
                else
                {
                    activePflOut = desiredPflOut;
                    pflRouteRamp.setTargetValue(activePflOut >= 0 ? 1.0f : 0.0f);
                }
            }
            else
            {
                pflRouteRamp.setTargetValue(activePflOut >= 0 ? 1.0f : 0.0f);
            }

            const auto trimGain = pflTrimRamp.getNextValue();
            blockPflL = std::max(blockPflL, meterMagnitude(pflL[i] * trimGain));
            blockPflR = std::max(blockPflR, meterMagnitude(pflR[i] * trimGain));
            const auto gain = trimGain * pflRouteRamp.getNextValue();
            if (activePflOut >= 0 && activePflOut < outputCount && gain > 0.0f)
            {
                if (auto* left = outputs[activePflOut])
                    left[offset + i] += pflL[i] * gain;
                if (activePflOut + 1 < outputCount)
                    if (auto* right = outputs[activePflOut + 1])
                        right[offset + i] += pflR[i] * gain;
            }
        }
        atomicMax(pflPeakL, blockPflL);
        atomicMax(pflPeakR, blockPflR);
        atomicMax(pflPeakHoldL, blockPflL);
        atomicMax(pflPeakHoldR, blockPflR);
        if (blockPflL >= 1.0f || blockPflR >= 1.0f)
            pflClip.store(true, std::memory_order_relaxed);

        for (int c = 0; c < outputCount; ++c)
        {
            auto* channel = outputs[c];
            if (!channel) continue;

            float chPeak = 0.0f;
            bool chClamped = false;
            for (int i = offset; i < offset + count; ++i)
            {
                const auto value = channel[i];
                const auto magnitude = meterMagnitude(value);
                chPeak = std::max(chPeak, magnitude);
                chClamped |= magnitude > 1.0f;
                channel[i] = sanitize(value);
            }
            if (chClamped)
                safetyTriggered.store(true, std::memory_order_relaxed);
            if (c < meteredOutputs)
            {
                atomicMax(outputPeak[c], chPeak);
                atomicMax(outputPeakHold[c], chPeak);
                if (chPeak >= 1.0f)
                    outputClip[c].store(true, std::memory_order_relaxed);
                if (chClamped)
                    outputClamped[c].store(true, std::memory_order_relaxed);
            }
        }
        offset += count;
    }
    if (safetyTriggered.load(std::memory_order_relaxed)) safetyClampCount.fetch_add(1, std::memory_order_relaxed);
    callbackEpoch.fetch_add(1);
}
}
