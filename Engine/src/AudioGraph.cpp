#include "AudioGraph.h"
#include <algorithm>
#include <thread>

namespace si
{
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
        for (const auto& chain : snapshot->chains)
            if (chain.isBus)
                chain.state->busAccumBuffer.clear(0, count);
        for (const auto& chain : snapshot->chains)
            if (!chain.isBus)
                chain.process(inputs, inputCount, outputs, outputCount, offset, count, bypass);
        for (const auto& chain : snapshot->chains)
            if (chain.isBus)
                chain.process(inputs, inputCount, outputs, outputCount, offset, count, bypass);
        for (int c = 0; c < outputCount; ++c)
            if (auto* channel = outputs[c])
                for (int i = offset; i < offset + count; ++i)
                    channel[i] = sanitize(channel[i]);
        offset += count;
    }
    callbackEpoch.fetch_add(1);
}
}
