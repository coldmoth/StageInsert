#include "AudioGraph.h"
#include <algorithm>
#include <thread>

namespace si
{
void AudioGraph::prepare(double rate, int blockSize)
{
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
    // One writer and one serial reader. With both atomics in the same sequentially
    // consistent order, a reader of the retired pointer must either have finished
    // or have entered an odd epoch before the writer samples it.
    active.store(next.get());
    const auto epoch = callbackEpoch.load();
    if ((epoch & 1u) != 0)
        while (callbackEpoch.load() == epoch)
            std::this_thread::yield();
    owned = std::move(next);
}

void AudioGraph::process(const float* const* inputs, int inputCount, float* const* outputs,
                         int outputCount, int samples, int blockSize)
{
    juce::ScopedNoDenormals noDenormals;
    for (int c = 0; c < outputCount; ++c)
        if (outputs[c])
            std::fill_n(outputs[c], samples, 0.0f);

    callbackEpoch.fetch_add(1);
    const auto* snapshot = active.load();
    const auto bypass = globalBypass.load(std::memory_order_relaxed);
    for (int offset = 0; offset < samples;)
    {
        const auto count = std::min(blockSize, samples - offset);
        pflBuffer.clear(0, count);
        auto* pflL = pflBuffer.getWritePointer(0);
        auto* pflR = pflBuffer.getWritePointer(1);
        for (const auto& chain : snapshot->chains)
            if (chain.isBus)
                chain.state->busAccumBuffer.clear(0, count);
        for (const auto& chain : snapshot->chains)
            if (!chain.isBus)
                chain.process(inputs, inputCount, outputs, outputCount, offset, count, bypass, pflL, pflR);
        for (const auto& chain : snapshot->chains)
            if (chain.isBus)
                chain.process(inputs, inputCount, outputs, outputCount, offset, count, bypass, pflL, pflR);

        const auto desiredPflOut = pflOutputChannel.load(std::memory_order_acquire);
        if (!hasProcessedBlock && activePflOut != desiredPflOut)
        {
            activePflOut = desiredPflOut;
            pflRouteRamp.setCurrentAndTargetValue(activePflOut >= 0 ? 1.0f : 0.0f);
        }
        hasProcessedBlock = true;

        pflTrimRamp.setTargetValue(juce::Decibels::decibelsToGain(pflTrimDb.load(std::memory_order_relaxed)));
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

            const auto gain = pflTrimRamp.getNextValue() * pflRouteRamp.getNextValue();
            if (activePflOut >= 0 && activePflOut < outputCount && gain > 0.0f)
            {
                if (auto* left = outputs[activePflOut])
                    left[offset + i] += pflL[i] * gain;
                if (activePflOut + 1 < outputCount)
                    if (auto* right = outputs[activePflOut + 1])
                        right[offset + i] += pflR[i] * gain;
            }
        }

        for (int c = 0; c < outputCount; ++c)
            if (auto* channel = outputs[c])
                for (int i = offset; i < offset + count; ++i)
                    channel[i] = sanitize(channel[i]);
        offset += count;
    }
    callbackEpoch.fetch_add(1);
}
}
