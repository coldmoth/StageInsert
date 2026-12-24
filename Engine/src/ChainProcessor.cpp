#include <chrono>
#include <thread>
#include "ChainProcessor.h"
#include <algorithm>
#include <cmath>
#include <limits>
#include <numeric>

namespace si
{
namespace
{
std::atomic<uint64_t> nextInstance{1};
constexpr double fadeSeconds = 0.010;
constexpr int midiCapacityBytes = 65536;

float finiteOrZero(float value) noexcept
{
    return std::isfinite(value) ? value : 0.0f;
}

int wetPrefix(const juce::SmoothedValue<float>& ramp, int samples) noexcept
{
    return ramp.getTargetValue() == 0.0f ? std::min(samples, ramp.getNumSamplesToReachTarget()) : samples;
}
}

float sanitize(float sample) noexcept
{
    return std::isfinite(sample) ? std::clamp(sample, -1.0f, 1.0f) : 0.0f;
}

ParamChangeQueue::ParamChangeQueue() noexcept
{
    for (uint32_t i = 0; i < capacity; ++i)
        entries[i].seq.store(i, std::memory_order_relaxed);
}

bool ParamChangeQueue::tryPush(uint64_t instanceId, int32_t paramIndex, float value) noexcept
{
    const auto gen = generation.load(std::memory_order_acquire);
    auto position = writeIndex.load(std::memory_order_relaxed);
    // Bound producer work on the audio thread even if other producers keep winning.
    for (int attempt = 0; attempt < 8; ++attempt)
    {
        auto& entry = entries[position & (capacity - 1)];
        const auto seq = entry.seq.load(std::memory_order_acquire);
        const auto difference = static_cast<int32_t>(seq - position);
        if (difference < 0)
            break;
        if (difference > 0)
        {
            position = writeIndex.load(std::memory_order_relaxed);
            continue;
        }
        if (writeIndex.compare_exchange_strong(position, position + 1, std::memory_order_relaxed))
        {
            entry.event = {instanceId, paramIndex, value, gen};
            entry.seq.store(position + 1, std::memory_order_release);
            return true;
        }
    }
    bool recorded = false;
    for (auto& slot : overflowInstances)
    {
        auto current = slot.load(std::memory_order_relaxed);
        if (current == instanceId)
        {
            recorded = true;
            break;
        }
        if (current == 0 && slot.compare_exchange_strong(current, instanceId, std::memory_order_acq_rel, std::memory_order_relaxed))
        {
            recorded = true;
            break;
        }
    }
    if (!recorded)
    {
        const auto index = overflowWrite.fetch_add(1, std::memory_order_relaxed) & (overflowCapacity - 1);
        overflowInstances[index].store(instanceId, std::memory_order_release);
    }
    overflowed.store(true, std::memory_order_release);
    return false;
}

bool ParamChangeQueue::tryPop(ParamEvent& out) noexcept
{
    auto& entry = entries[readIndex & (capacity - 1)];
    if (entry.seq.load(std::memory_order_acquire) != readIndex + 1)
        return false;
    out = entry.event;
    entry.seq.store(readIndex + capacity, std::memory_order_release);
    ++readIndex;
    return true;
}

void ParamChangeQueue::resetForNewGeneration() noexcept
{
    generation.fetch_add(1, std::memory_order_acq_rel);
    overflowed.store(false, std::memory_order_release);
    for (auto& slot : overflowInstances)
        slot.store(0, std::memory_order_relaxed);
    overflowWrite.store(0, std::memory_order_relaxed);
    ParamEvent discard;
    while (tryPop(discard)) {}
}

void Slot::ParamListener::audioProcessorParameterChanged(juce::AudioProcessor*, int paramIndex, float newValue) noexcept
{
    if (!queue || !queue->active.load(std::memory_order_relaxed)
               || slot.suppressedParamIndex.load(std::memory_order_acquire) == paramIndex)
        return;
    queue->tryPush(slot.instanceID, paramIndex, newValue);
}

void Slot::ParamListener::audioProcessorChanged(juce::AudioProcessor* processor, const ChangeDetails&)
{
    slot.cachedLatency.store(std::max(0, processor->getLatencySamples()), std::memory_order_relaxed);
}

Slot::Slot(std::unique_ptr<juce::AudioProcessor> plugin, juce::String pluginFormat, int channels,
           double rate, int blockSize, std::shared_ptr<ParamChangeQueue> queue)
    : processor(std::move(plugin)), instanceID(nextInstance.fetch_add(1)),
      name(processor->getName()), format(std::move(pluginFormat)),
      width(channels), hasEditor(processor->hasEditor()), paramListener(*this, std::move(queue))
{
    midi.ensureSize(midiCapacityBytes);
    prepare(rate, blockSize);
    processor->addListener(&paramListener);
}

Slot::~Slot()
{
    if (processor)
    {
        processor->removeListener(&paramListener);
        closeEditor();
        if (prepared) processor->releaseResources();
    }
}

std::unique_ptr<juce::AudioProcessor> Slot::releaseProcessor()
{
    closeEditor();
    processor->removeListener(&paramListener);
    if (prepared) processor->releaseResources();
    prepared = false;
    return std::move(processor);
}

void Slot::closeEditor()
{
    session.reset();
    if (editor)
    {
        editor->removeFromDesktop();
        processor->editorBeingDeleted(editor.get());
        editor.reset();
    }
}

void Slot::prepare(double rate, int blockSize)
{
    if (prepared)
        processor->releaseResources();
    prepared = false;
    processor->setRateAndBufferSizeDetails(rate, blockSize);
    processor->prepareToPlay(rate, blockSize);
    prepared = true;
    wet.setSize(std::max({width, processor->getTotalNumInputChannels(), processor->getTotalNumOutputChannels()}), maxBlockSize);
    buffer.setDataToReferTo(wet.getArrayOfWritePointers(), wet.getNumChannels(), maxBlockSize);
    cachedLatency.store(std::max(0, processor->getLatencySamples()), std::memory_order_relaxed);
    dryDelay.prepare(kMaxPdcDelaySamples + 1);
    mix.reset(rate, fadeSeconds);
    activeMix.reset(rate, fadeSeconds);
    validDrySamples = 0;
}

bool Slot::setStateSafe(const void* data, size_t size, juce::String& error)
{
    stateQuiesceRequested.store(true, std::memory_order_seq_cst);
    struct Guard { std::atomic<bool>& flag; ~Guard() noexcept { flag.store(false, std::memory_order_release); } } guard{stateQuiesceRequested};
    const auto epoch = processEpoch.load(std::memory_order_seq_cst);
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(250);
    if ((epoch & 1u) != 0)
        while (processEpoch.load(std::memory_order_acquire) == epoch)
        {
            if (std::chrono::steady_clock::now() >= deadline) { error = "Plugin audio thread busy; state restore timed out."; return false; }
            std::this_thread::yield();
        }
    try {
        processor->setStateInformation(data, static_cast<int>(size));
        cachedLatency.store(std::max(0, processor->getLatencySamples()), std::memory_order_release);
        return true;
    } catch (...) { error = "Plugin state restore failed"; return false; }
}

void Slot::process(Scratch& signal, int channels, int samples)
{
    process(signal, channels, samples, deactivated.load(std::memory_order_relaxed));
}

bool Slot::contributesAudioDelay(bool slotDeactivated) const noexcept
{
    const int delay = std::clamp(pluginLatency(), 0, dryDelay.maxDelay());
    return !slotDeactivated && (activeMix.getCurrentValue() > 0.0f || activeMix.isSmoothing()
                                || validDrySamples >= delay);
}

void Slot::process(Scratch& signal, int channels, int samples, bool slotDeactivated, bool* safetyTriggered)
{
    samples = std::min(samples, maxBlockSize);
    const int delay = std::clamp(pluginLatency(), 0, dryDelay.maxDelay());
    if (slotDeactivated)
    {
        activeMix.setTargetValue(0.0f);
        if (!activeMix.isSmoothing() && activeMix.getCurrentValue() == 0.0f)
        {
            validDrySamples = 0;
            return;
        }
    }
    const bool prewarming = !slotDeactivated && !activeMix.isSmoothing()
                            && activeMix.getCurrentValue() == 0.0f && validDrySamples < delay;
    if (!slotDeactivated && !prewarming) activeMix.setTargetValue(1.0f);
    const bool transitioning = activeMix.isSmoothing();
    if (transitioning || prewarming)
        for (int c = 0; c < channels; ++c)
            for (int i = 0; i < samples; ++i) rawDry[c][i] = finiteOrZero(signal[c][i]);
    mix.setTargetValue(bypassed.load(std::memory_order_relaxed) ? 0.0f : 1.0f);
    const int totalSamples = samples;
    const int wetSamples = wetPrefix(mix, samples);
    for (int i = 0; i < samples; ++i)
    {
        dryDelay.push(signal[0][i], signal[channels - 1][i]);
        for (int c = 0; c < channels; ++c) delayedDry[c][i] = delay > validDrySamples ? 0.0f : dryDelay.read(c, delay);
        validDrySamples = std::min(validDrySamples + 1, dryDelay.maxDelay());
    }
    auto copyDry = [&] { for (int c = 0; c < channels; ++c) for (int i = 0; i < totalSamples; ++i) signal[c][i] = delayedDry[c][i]; };
    auto blendActive = [&] {
        if (prewarming)
            for (int c = 0; c < channels; ++c)
                for (int i = 0; i < totalSamples; ++i) signal[c][i] = rawDry[c][i];
        if (transitioning)
            for (int i = 0; i < totalSamples; ++i) {
                const auto active = activeMix.getNextValue();
                for (int c = 0; c < channels; ++c)
                    signal[c][i] = std::lerp(rawDry[c][i], finiteOrZero(signal[c][i]), active);
            }
        if (slotDeactivated && !activeMix.isSmoothing() && activeMix.getCurrentValue() == 0.0f) validDrySamples = 0;
    };
    if (wetSamples == 0) { copyDry(); blendActive(); return; }
    samples = wetSamples;
    for (int c = width; c < wet.getNumChannels(); ++c)
        wet.clear(c, 0, samples);
    for (int i = 0; i < samples; ++i)
    {
        const auto left = finiteOrZero(signal[0][i]);
        const auto right = finiteOrZero(signal[channels - 1][i]);
        wet.getWritePointer(0)[i] = width == 1 && channels == 2 ? std::midpoint(left, right) : left;
        if (width == 2)
            wet.getWritePointer(1)[i] = right;
    }

    buffer.setDataToReferTo(wet.getArrayOfWritePointers(), wet.getNumChannels(), samples);
    midi.clear();
    try
    {
        processEpoch.fetch_add(1, std::memory_order_seq_cst);
        struct Guard { std::atomic<uint32_t>& epoch; ~Guard() noexcept { epoch.fetch_add(1, std::memory_order_release); } } guard{processEpoch};
        if (stateQuiesceRequested.load(std::memory_order_seq_cst)) { copyDry(); blendActive(); return; }
        processor->processBlock(buffer, midi);
    }
    catch (...)
    {
        // Preserve the dry signal and keep a throwing plugin out of later callbacks.
        bypassed.store(true, std::memory_order_relaxed);
        mix.setCurrentAndTargetValue(0.0f);
        copyDry();
        blendActive();
        return;
    }

    for (int c = 0; c < width; ++c)
        for (int i = 0; i < samples; ++i)
        {
            auto& value = buffer.getWritePointer(c)[i];
            if (!std::isfinite(value) || value < -16.0f || value > 16.0f)
            {
                value = std::isfinite(value) ? std::clamp(value, -16.0f, 16.0f) : 0.0f;
                if (safetyTriggered) *safetyTriggered = true;
            }
        }

    for (int i = 0; i < samples; ++i)
    {
        const auto amount = mix.getNextValue();
        for (int c = 0; c < channels; ++c)
        {
            auto* channel = buffer.getReadPointer(std::min(c, width - 1));
            const float processed = width == 2 && channels == 1
                ? std::midpoint(finiteOrZero(channel[i]), finiteOrZero(buffer.getReadPointer(1)[i])) : channel[i];
            signal[c][i] = amount == 1.0f ? processed : std::lerp(finiteOrZero(delayedDry[c][i]), finiteOrZero(processed), amount);
        }
    }
    for (int c = 0; c < channels; ++c)
        for (int i = samples; i < totalSamples; ++i) signal[c][i] = delayedDry[c][i];
    blendActive();
}

ChainState::ChainState(double rate)
{
    dryDelay.prepare(kMaxPdcDelaySamples + 1);
    prepare(rate, maxBlockSize);
}

void ChainState::prepare(double rate, int blockSize)
{
    renderedBatchId.store(0, std::memory_order_relaxed);
    busAccumBuffer.setSize(2, blockSize);
    outScratch.setSize(2, blockSize);
    pflScratch.setSize(2, blockSize);
    busAccumBuffer.clear();
    dryDelay.reset();
    activeDryDelay = -1;
    prevDryDelay = 0;
    dryDelayRamp.reset(rate, fadeSeconds);
    dryDelayRamp.setCurrentAndTargetValue(1.0f);
    for (auto* ramp : {&trimRamp, &polarityRamp, &muteRamp, &wetDryRamp, &bypassRamp})
        ramp->reset(rate, fadeSeconds);
    pflRamp.reset(rate, fadeSeconds);
    pflRamp.setCurrentAndTargetValue(0.0f);
    pflRamp.setTargetValue(pfl.load(std::memory_order_relaxed) ? 1.0f : 0.0f);
}

int Slot::pluginLatency() const noexcept
{
    return cachedLatency.load(std::memory_order_relaxed);
}

int Slot::currentLatency() const noexcept
{
    return deactivated.load(std::memory_order_relaxed) ? 0 : std::min(pluginLatency(), kMaxPdcDelaySamples);
}

int Chain::latency() const
{
    int64_t total = 0;
    for (const auto& slot : slots)
        if (slot)
            total += slot->currentLatency();
    return static_cast<int>(std::min<int64_t>(total, kMaxPdcDelaySamples));
}

namespace {
struct RenderGuard
{
    ChainState& state;
    uint64_t batchId;
    ~RenderGuard() noexcept {
        state.renderedBatchId.store(batchId, std::memory_order_release);
        state.renderBusy.store(false, std::memory_order_release);
    }
};
}
void Chain::process(const float* const* inputs, int inputCount, float* const* outputs, int outputCount,
                    int offset, int samples, bool bypass, float* pflL, float* pflR, bool* safety) const
{
    auto& s = *state;
    if (s.renderBusy.exchange(true, std::memory_order_acq_rel)) return;
    RenderGuard guard{s, 0};
    if (!isBus && input >= 0) {
        for (int c = 0; c < width; ++c) {
            if (inputs && input + c < inputCount && inputs[input + c])
                std::copy_n(inputs[input + c] + offset, samples, s.rawInput[c].data());
            else
                std::fill_n(s.rawInput[c].data(), samples, 0.0f);
        }
    }
    std::atomic<bool> triggered{false};
    renderBody(samples, bypass, triggered);
    sumToOutputs(outputs, outputCount, offset, samples, pflL, pflR);
    if (safety && triggered.load(std::memory_order_relaxed)) *safety = true;
}
void Chain::render(const float* const* inputs, int inputCount, int offset, int samples,
                   bool globalBypass, std::atomic<bool>& safetyTriggered) const
{
    auto& s = *state;
    if (s.renderBusy.exchange(true, std::memory_order_acq_rel)) return;
    RenderGuard guard{s, 0};
    if (!isBus && input >= 0) {
        for (int c = 0; c < width; ++c) {
            if (inputs && input + c < inputCount && inputs[input + c])
                std::copy_n(inputs[input + c] + offset, samples, s.rawInput[c].data());
            else
                std::fill_n(s.rawInput[c].data(), samples, 0.0f);
        }
    }
    renderBody(samples, globalBypass, safetyTriggered);
}
bool Chain::renderPrepared(int samples, bool globalBypass, uint64_t batchId,
                           std::atomic<bool>& safetyTriggered) const
{
    auto& s = *state;
    if (s.renderBusy.exchange(true, std::memory_order_acq_rel)) return false;
    RenderGuard guard{s, batchId};
    renderBody(samples, globalBypass, safetyTriggered);
    return true;
}
void Chain::renderBody(int samples, bool globalBypass, std::atomic<bool>& safetyTriggered) const
{
    auto& s = *state;
    s.inHold.beginBlock();
    s.outHold.beginBlock();
    s.trimRamp.setTargetValue(s.trim.load(std::memory_order_relaxed));
    s.polarityRamp.setTargetValue(s.polarity.load(std::memory_order_relaxed));
    if (s.snapMuteZero.exchange(false, std::memory_order_acq_rel))
        s.muteRamp.setCurrentAndTargetValue(0.0f);
    s.muteRamp.setTargetValue(s.muted.load(std::memory_order_relaxed) ? 0.0f : 1.0f);
    s.wetDryRamp.setTargetValue(s.wetDry.load(std::memory_order_relaxed));
    s.bypassRamp.setTargetValue(globalBypass || s.bypassed.load(std::memory_order_relaxed) ? 0.0f : 1.0f);
    s.pflRamp.setTargetValue(s.pfl.load(std::memory_order_relaxed) ? 1.0f : 0.0f);

    std::array<float, 2> inPeak{}, outPeak{};
    const float* source[2]{};
    bool localSafetyTriggered = false;
    s.renderedActive = true;
    s.renderedHasPfl = false;
    s.pflScratch.clear(0, samples);
    if (isBus)
    {
        for (int c = 0; c < width; ++c)
            source[c] = s.busAccumBuffer.getReadPointer(c);
    }
    else if (input >= 0)
    {
        for (int c = 0; c < width; ++c)
            source[c] = s.rawInput[c].data();
    }

    std::array<bool, SI_MAX_SLOTS_PER_CHAIN> slotDeactivated{};
    int64_t totalDelay = 0;
    for (size_t index = 0; index < slots.size(); ++index)
        if (const auto& slot = slots[index])
        {
            slotDeactivated[index] = slot->deactivated.load(std::memory_order_relaxed);
            if (slot->contributesAudioDelay(slotDeactivated[index])) totalDelay += slot->pluginLatency();
        }
    const int targetChainDelay = static_cast<int>(std::min<int64_t>(totalDelay, s.dryDelay.maxDelay()));
    if (s.activeDryDelay < 0)
    {
        s.activeDryDelay = s.prevDryDelay = targetChainDelay;
        s.dryDelayRamp.setCurrentAndTargetValue(1.0f);
    }
    else if (targetChainDelay != s.activeDryDelay)
    {
        if (!s.dryDelayRamp.isSmoothing())
        {
            s.prevDryDelay = s.activeDryDelay;
            s.dryDelayRamp.setCurrentAndTargetValue(0.0f);
            s.dryDelayRamp.setTargetValue(1.0f);
        }
        s.activeDryDelay = targetChainDelay;
    }
    for (int i = 0; i < samples; ++i)
    {
        auto gain = s.trimRamp.getNextValue() * s.polarityRamp.getNextValue();
        for (int c = 0; c < width; ++c)
        {
            const auto raw = source[c] ? source[c][i] : 0.0f;
            if (std::isfinite(raw))
                inPeak[c] = std::max(inPeak[c], std::abs(raw));
            s.wet[c][i] = finiteOrZero(raw * gain);
        }
        s.dryDelay.push(s.wet[0][i], s.wet[width - 1][i]);
        const bool fadingDelay = s.dryDelayRamp.isSmoothing();
        const float delayMix = fadingDelay ? s.dryDelayRamp.getNextValue() : 1.0f;
        for (int c = 0; c < width; ++c)
            s.dry[c][i] = fadingDelay ? std::lerp(s.dryDelay.read(c, s.prevDryDelay), s.dryDelay.read(c, s.activeDryDelay), delayMix)
                                      : s.dryDelay.read(c, s.activeDryDelay);
    }

    const auto wetSamples = wetPrefix(s.bypassRamp, samples);
    if (wetSamples > 0)
        for (size_t index = 0; index < slots.size(); ++index)
            if (const auto& slot = slots[index])
                slot->process(s.wet, width, wetSamples, slotDeactivated[index], &localSafetyTriggered);

    for (int i = 0; i < samples; ++i)
    {
        auto mix = s.wetDryRamp.getNextValue() * s.bypassRamp.getNextValue();
        auto mute = s.muteRamp.getNextValue();
        const auto pflGain = s.pflRamp.getNextValue();
        std::array<float, 2> processed{};
        for (int c = 0; c < width; ++c)
        {
            const auto wet = s.wet[c][i];
            const auto dry = s.dry[c][i];
            const auto preMute = mix == 1.0f ? wet : std::lerp(dry, finiteOrZero(wet), mix);
            if (pflGain > 0.0f)
            {
                s.renderedHasPfl = true;
                const auto listen = finiteOrZero(preMute) * pflGain;
                if (c == 0)
                    s.pflScratch.getWritePointer(0)[i] = listen;
                if (c == width - 1)
                    s.pflScratch.getWritePointer(1)[i] = listen;
            }
            const auto raw = preMute * mute;
            if (std::isfinite(raw))
                outPeak[c] = std::max(outPeak[c], std::abs(raw));
            processed[c] = raw;
        }

        for (int c = 0; c < width; ++c)
            s.outScratch.getWritePointer(c)[i] = finiteOrZero(processed[c]);
    }

    for (size_t c = 0; c < 2; ++c)
    {
        s.inPeak[c].store(inPeak[c], std::memory_order_relaxed);
        s.outPeak[c].store(outPeak[c], std::memory_order_relaxed);
    }
    s.inHold.finishBlock(std::max(inPeak[0], inPeak[1]));
    s.outHold.finishBlock(std::max(outPeak[0], outPeak[1]));
    if (localSafetyTriggered) safetyTriggered.store(true, std::memory_order_relaxed);
}

void Chain::sumToOutputs(float* const* outputs, int outputCount, int offset, int samples,
                         float* pflL, float* pflR) const
{
    const auto& s = *state;
    if (!s.renderedActive) return;
    if (s.renderedHasPfl && pflL && pflR)
        for (int i = 0; i < samples; ++i) {
            pflL[i] += s.pflScratch.getReadPointer(0)[i];
            pflR[i] += s.pflScratch.getReadPointer(1)[i];
        }
    if (targetBusState && !targetBusState->renderBusy.exchange(true, std::memory_order_acq_rel)) {
        auto* left = targetBusState->busAccumBuffer.getWritePointer(0);
        auto* right = targetBusChannels == 2 ? targetBusState->busAccumBuffer.getWritePointer(1) : nullptr;
        const auto* srcL = s.outScratch.getReadPointer(0);
        const auto* srcR = s.outScratch.getReadPointer(width - 1);
        for (int i = 0; i < samples; ++i) {
            left[i] += right ? srcL[i] : std::midpoint(srcL[i], srcR[i]);
            if (right) right[i] += srcR[i];
        }
        targetBusState->renderBusy.store(false, std::memory_order_release);
    } else if (!targetBusState && output >= 0) {
        for (int c = 0; c < width; ++c)
            if (output + c < outputCount && outputs[output + c]) {
                const auto* src = s.outScratch.getReadPointer(c);
                for (int i = 0; i < samples; ++i) outputs[output + c][offset + i] += src[i];
            }
    }
}
}
