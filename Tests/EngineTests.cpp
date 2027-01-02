#include "EngineCore.h"
#include <cmath>
#include <cstdlib>
#include <string>
#include <iostream>
#include <limits>
#include <stdexcept>
#if defined(__APPLE__)
#include <CoreFoundation/CoreFoundation.h>
#elif defined(_WIN32)
#include <windows.h>
#undef near
#endif

namespace
{
constexpr int block = 256;
constexpr double rate = 48000.0;

void pumpEditorMessages()
{
#if defined(__APPLE__)
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, false);
#elif defined(_WIN32)
    const auto deadline = juce::Time::getMillisecondCounterHiRes() + 50.0;
    while (juce::Time::getMillisecondCounterHiRes() < deadline)
    {
        MSG message{};
        if (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE))
            DispatchMessageW(&message);
        else
            juce::Thread::sleep(1);
    }
#endif
}

void require(bool condition, const char* message)
{
    if (!condition)
        throw std::runtime_error(message);
}

void near(float actual, float expected, const char* message, float tolerance = 0.0001f)
{
    if (!std::isfinite(actual) || std::abs(actual - expected) > tolerance)
        throw std::runtime_error(std::string(message) + " (expected " + std::to_string(expected)
                                 + ", got " + std::to_string(actual) + ")");
}

class GainProcessor : public juce::AudioProcessor
{
public:
    explicit GainProcessor(BusesProperties buses = BusesProperties().withInput("Input", juce::AudioChannelSet::stereo(), true)
                                           .withOutput("Output", juce::AudioChannelSet::stereo(), true))
        : AudioProcessor(buses)
    {
    }

    void prepareToPlay(double, int) override {}
    void releaseResources() override {}
    void processBlock(juce::AudioBuffer<float>& audio, juce::MidiBuffer&) override
    {
        ++calls;
        processedSamples += audio.getNumSamples();
        if (emitInvalid)
        {
            audio.setSample(0, 0, std::numeric_limits<float>::quiet_NaN());
            audio.setSample(0, 1, std::numeric_limits<float>::infinity());
            audio.setSample(0, 2, 9.0f);
            audio.setSample(0, 3, -9.0f);
        }
        else
            audio.applyGain(0.0f);
    }

    const juce::String getName() const override { return "Test gain"; }
    double getTailLengthSeconds() const override { return 0.0; }
    bool acceptsMidi() const override { return false; }
    bool producesMidi() const override { return false; }
    bool hasEditor() const override { return false; }
    juce::AudioProcessorEditor* createEditor() override { return nullptr; }
    int getNumPrograms() override { return 1; }
    int getCurrentProgram() override { return 0; }
    void setCurrentProgram(int) override {}
    const juce::String getProgramName(int) override { return {}; }
    void changeProgramName(int, const juce::String&) override {}
    void getStateInformation(juce::MemoryBlock&) override {}
    void setStateInformation(const void*, int) override {}
    int calls = 0;
    int processedSamples = 0;
    bool emitInvalid = false;
};

class ParamProcessor final : public GainProcessor, private juce::AudioProcessorListener
{
public:
    ParamProcessor()
    {
        parameter = new juce::AudioParameterFloat(juce::ParameterID{"linked", 1}, "Linked", 0.0f, 1.0f, 0.0f);
        addParameter(parameter);
        addListener(this);
    }

    ~ParamProcessor() override { removeListener(this); }

    juce::AudioParameterFloat* parameter = nullptr;
    int notifications = 0;

private:
    void audioProcessorParameterChanged(juce::AudioProcessor*, int, float) override { ++notifications; }
    void audioProcessorChanged(juce::AudioProcessor*, const juce::AudioProcessorListener::ChangeDetails&) override {}
};

class BusProcessor final : public GainProcessor
{
public:
    explicit BusProcessor(bool inputAux)
        : GainProcessor(inputAux
            ? BusesProperties().withInput("Main", juce::AudioChannelSet::stereo(), true)
                               .withInput("Sidechain", juce::AudioChannelSet::stereo(), true)
                               .withOutput("Main", juce::AudioChannelSet::stereo(), true)
            : BusesProperties().withInput("Main", juce::AudioChannelSet::stereo(), true)
                               .withOutput("Main", juce::AudioChannelSet::stereo(), true)
                               .withOutput("Aux", juce::AudioChannelSet::stereo(), true)), sidechain(inputAux) {}
    void processBlock(juce::AudioBuffer<float>& audio, juce::MidiBuffer&) override
    {
        require(audio.getNumChannels() >= 4, "Missing plugin channels");
        if (sidechain)
            for (int c = 2; c < 4; ++c)
                for (int i = 0; i < audio.getNumSamples(); ++i)
                    near(audio.getSample(c, i), 0.0f, "Sidechain input was not cleared");
        for (int c = 2; c < 4; ++c)
            for (int i = 0; i < audio.getNumSamples(); ++i)
                audio.setSample(c, i, 1.0f);
        ++calls;
    }
    bool sidechain;
};

void multiBus()
{
    for (bool sidechain : {true, false})
    {
        auto plugin = std::make_unique<BusProcessor>(sidechain);
        auto* mock = plugin.get();
        si::Slot slot(std::move(plugin), "mock", 2, rate, block);
        si::Scratch signal{};
        for (int i = 0; i < 3; ++i)
            slot.process(signal, 2, block);
        require(mock->calls == 3, "Multi-bus processor calls");
    }
    for (bool stereo : {true})
    {
        si::EngineCore core;
        auto id = core.addChain("Sidechain", stereo, 0, 0);
        auto plugin = std::make_unique<BusProcessor>(true);
        auto* mock = plugin.get();
        juce::String error;
        require(core.injectPlugin(id, 0, std::move(plugin), error), "Could not inject sidechain processor");
        require(mock->getBus(true, 1)->isEnabled(), "Default sidechain must stay enabled");
        std::array<float, block> input{}, output{};
        const float* inputs[] = {input.data()};
        float* outputs[] = {output.data()};
        core.processOfflineBlock(inputs, 1, outputs, 1, block);
        require(mock->calls == 1, "Sidechain processor was not called");
    }
}

class ArithmeticProcessor final : public GainProcessor
{
public:
    explicit ArithmeticProcessor(bool multiply) : multiply(multiply) {}
    void processBlock(juce::AudioBuffer<float>& audio, juce::MidiBuffer&) override
    {
        for (int c = 0; c < audio.getNumChannels(); ++c)
            for (int i = 0; i < audio.getNumSamples(); ++i)
                audio.setSample(c, i, multiply ? audio.getSample(c, i) * 2.0f : audio.getSample(c, i) + 0.25f);
    }
    bool multiply;
};

struct Signal
{
    std::array<std::array<float, block>, 4> inputs{}, outputs{};

    void sine(int offset)
    {
        for (int i = 0; i < block; ++i)
        {
            const auto value = static_cast<float>(std::sin((offset + i) * 440.0
                * juce::MathConstants<double>::twoPi / rate) * 0.5);
            inputs[0][i] = value;
            inputs[1][i] = value;
        }
    }

    void process(si::EngineCore& core)
    {
        const float* in[]{inputs[0].data(), inputs[1].data(), inputs[2].data(), inputs[3].data()};
        float* out[]{outputs[0].data(), outputs[1].data(), outputs[2].data(), outputs[3].data()};
        core.processOfflineBlock(in, 4, out, 4, block);
    }
};

void peakHold()
{
    SIEngine engine;
    auto* e = &engine;
    const auto mono = si_engine_add_chain(e, "Mono", false, 0, 0);
    const auto stereo = si_engine_add_chain(e, "Stereo", true, 0, 2);
    Signal signal;
    signal.inputs[0][7] = -1;
    signal.inputs[1][12] = 2;
    signal.process(engine.core);
    signal.inputs = {};
    for (int i = 0; i < 100; ++i)
        signal.process(engine.core);
    SIPeakHold peak{};
    require(si_engine_get_chain_peak_hold(e, mono, &peak) && peak.in_max == 1 && peak.out_max == 1
            && peak.in_clipped && peak.out_clipped, "Mono 0 dBFS clip boundary");
    require(si_engine_get_chain_peak_hold(e, stereo, &peak) && peak.in_max == 2 && peak.out_max == 2,
            "Stereo right transient lost");
    near(20 * std::log10(peak.out_max), 6.0206f, "Peak dBFS");
    require(si_engine_reset_chain_peaks(e, stereo, SI_PEAK_RESET_IN)
            && si_engine_get_chain_peak_hold(e, stereo, &peak) && !peak.in_clipped && peak.in_max == 0
            && peak.out_clipped && peak.out_max == 2, "Stopped IN reset");
    signal.inputs[0][0] = 0.25f;
    signal.process(engine.core);
    require(si_engine_reset_chain_peaks(e, stereo, SI_PEAK_RESET_OUT)
            && si_engine_get_chain_peak_hold(e, stereo, &peak) && peak.in_max == 0.25f
            && !peak.out_clipped && peak.out_max == 0, "Independent OUT reset");
    si_engine_reset_chain_clips(e, mono);
    SIChainMeter meter{};
    require(si_engine_poll_chain_meter(e, mono, &meter) && !meter.in_clip && !meter.out_clip,
            "Legacy reset");
    si_engine_reset_all_peaks(e);
    require(si_engine_get_chain_peak_hold(e, stereo, &peak) && peak.in_max == 0, "Reset all");
    si_engine_set_chain_params(e, mono, -6.0206f, false, false, false, 1);
    signal.inputs = {};
    signal.process(engine.core);
    signal.process(engine.core);
    signal.inputs[0][0] = 1;
    signal.process(engine.core);
    require(si_engine_get_chain_peak_hold(e, mono, &peak) && peak.in_clipped && !peak.out_clipped,
            "Pre and post trim taps");
    near(peak.out_max, 0.5f, "Post trim hold");
}

class Stateful final : public GainProcessor
{
public:
    int value = 0;
    void getStateInformation(juce::MemoryBlock& blockData) override { blockData.append(&value, sizeof(value)); }
    void setStateInformation(const void* data, int size) override
    {
        require(size == sizeof(value), "Invalid state");
        std::memcpy(&value, data, sizeof(value));
        setLatencySamples(value);
    }
};

void slotStateRoundTrip()
{
    SIEngine engine;
    auto id = engine.core.addChain("State", true, 0, 0);
    juce::String error;
    auto first = std::make_unique<Stateful>();
    first->value = 96;
    require(engine.core.injectPlugin(id, 0, std::move(first), error, "test", "test.identifier"), "Inject source");
    require(engine.core.injectPlugin(id, 1, std::make_unique<Stateful>(), error), "Inject destination");
    SISlotInfo info{};
    require(si_engine_get_slot_info(&engine, id, 0, &info) && std::string(info.plugin_identifier) == "test.identifier", "Identifier");
    int32_t size = -1;
    require(!si_engine_get_slot_state(&engine, id, 0, nullptr, 0, &size) && size == sizeof(int), "State size");
    std::vector<uint8_t> bytes(static_cast<size_t>(size));
    require(si_engine_get_slot_state(&engine, id, 0, bytes.data(), size, &size), "Get state");
    char message[128]{};
    auto* slot = engine.core.findSlot(id, 1);
    require(slot->pluginLatency() == 0 && engine.core.findChain(id)->latency() == 0, "Initial cached latency");
    require(si_engine_set_slot_state(&engine, id, 1, bytes.data(), size, message, sizeof(message)), "Set state");
    require(static_cast<Stateful*>(slot->processor.get())->value == 96 && slot->pluginLatency() == 96
                && engine.core.findChain(id)->latency() == 96, "State restore updates cached slot and chain latency immediately");
    const int lowerLatency = 17;
    require(engine.core.setSlotState(id, 1, &lowerLatency, sizeof(lowerLatency), error), "Restore lower latency");
    require(slot->pluginLatency() == lowerLatency && engine.core.findChain(id)->latency() == lowerLatency,
            "Cached latency also decreases immediately");
    require(!si_engine_get_slot_state(&engine, -1, 0, nullptr, 0, &size) && size == -1, "Invalid state query");
}

class DelayedGainProcessor final : public GainProcessor
{
public:
    DelayedGainProcessor() { setLatencySamples(64); }
    void processBlock(juce::AudioBuffer<float>& audio, juce::MidiBuffer&) override
    {
        ++calls;
        for (int i = 0; i < audio.getNumSamples(); ++i)
        {
            for (int c = 0; c < audio.getNumChannels(); ++c)
            {
                auto value = audio.getSample(c, i);
                audio.setSample(c, i, history[c][(pos + 256 - getLatencySamples()) % 256]);
                history[c][pos] = value;
            }
            pos = (pos + 1) % 256;
        }
    }
    float history[2][256]{};
    int pos = 0;
};

void pdcAlignment()
{
    si::Chain chain{};
    chain.width = 2; chain.input = chain.output = 0;
    chain.state = std::make_shared<si::ChainState>(rate);
    chain.state->wetDry.store(0.5f);
    chain.state->wetDryRamp.setCurrentAndTargetValue(0.5f);
    auto plugin = std::make_unique<DelayedGainProcessor>();
    auto* raw = plugin.get();
    chain.slots[0] = std::make_shared<si::Slot>(std::move(plugin), "test", 2, rate, block);
    float inL[block]{}, inR[block]{}, outL[block]{}, outR[block]{};
    const float* in[]{inL, inR}; float* out[]{outL, outR};
    auto impulse = [&](int delay) {
        std::fill_n(inL, block, 0.0f); std::fill_n(inR, block, 0.0f);
        std::fill_n(outL, block, 0.0f); std::fill_n(outR, block, 0.0f);
        inL[0] = inR[0] = 1.0f;
        chain.process(in, 2, out, 2, 0, block, false);
        for (int i = 0; i < block; ++i) near(outL[i], i == delay ? 1.0f : 0.0f, "PDC impulse");
    };
    impulse(64);
    raw->setLatencySamples(96);
    for (int n = 0; n < 3; ++n) {
        std::fill_n(inL, block, 0.0f); std::fill_n(inR, block, 0.0f);
        chain.process(in, 2, out, 2, 0, block, false);
    }
    impulse(96);
    chain.slots[0]->bypassed.store(true);
    impulse(96); impulse(96); impulse(96);
    auto calls = raw->calls; impulse(96);
    require(raw->calls == calls, "Slot bypass stops processing");
    chain.slots[0]->bypassed.store(false);
    impulse(96); impulse(96); impulse(96);
    require(raw->calls > calls, "Slot unbypass resumes processing");
    chain.state->bypassed.store(true);
    impulse(96); impulse(96); impulse(96);
    calls = raw->calls; impulse(96);
    require(raw->calls == calls, "Chain bypass stops active slot processing");
    chain.state->bypassed.store(false);
    impulse(96); impulse(96); impulse(96);
    chain.slots[0]->deactivated.store(true);
    for (int n = 0; n < 3; ++n) {
        std::fill_n(inL, block, 0.0f); std::fill_n(inR, block, 0.0f);
        chain.process(in, 2, out, 2, 0, block, false);
    }
    calls = raw->calls;
    impulse(0);
    require(raw->calls == calls, "Powered off chain stops plugin processing");
}

class LongDelayProcessor final : public GainProcessor
{
public:
    explicit LongDelayProcessor(int delay = 1024, float gain = 1.0f)
        : history{std::vector<float>(delay), std::vector<float>(delay)}, gain(gain)
    {
        setLatencySamples(delay);
    }

    void processBlock(juce::AudioBuffer<float>& audio, juce::MidiBuffer&) override
    {
        ++calls;
        for (int i = 0; i < audio.getNumSamples(); ++i)
        {
            for (int c = 0; c < audio.getNumChannels(); ++c)
            {
                const float value = audio.getSample(c, i);
                audio.setSample(c, i, history[c][position]);
                history[c][position] = value * gain;
            }
            if (++position == history[0].size())
                position = 0;
        }
    }

private:
    std::array<std::vector<float>, 2> history;
    float gain;
    size_t position = 0;
};

void checkLongPdcImpulse(int reported, int compensated, float mix, bool slotBypassed, bool chainBypassed)
{
    SIEngine engine;
    auto& core = engine.core;
    const int id = core.addChain("Long PDC", true, 0, 0);
    require(id > 0, "Create long PDC chain");
    juce::String error;
    require(core.injectPlugin(id, 0, std::make_unique<LongDelayProcessor>(reported, 0.5f), error),
            "Inject long PDC processor");
    auto* slot = core.findSlot(id, 0);
    const auto* chain = core.findChain(id);
    slot->initialiseBypass(slotBypassed);
    chain->state->wetDry.store(mix);
    chain->state->bypassed.store(chainBypassed);

    SISlotInfo info{};
    require(slot->pluginLatency() == reported, "Slot caches the raw processor latency");
    require(slot->currentLatency() == compensated && chain->latency() == compensated
                && si_engine_get_slot_info(&engine, id, 0, &info) && info.latency_samples == compensated,
            "The public slot and chain latency match dry-path compensation");

    Signal signal;
    for (int n = 0; n < 8; ++n)
        signal.process(core); // Settle control ramps in silence.

    constexpr int impulse = 13;
    constexpr std::array amplitudes{0.5f, -0.25f};
    const float gain = slotBypassed || chainBypassed ? 1.0f : std::lerp(1.0f, 0.5f, mix);
    for (int offset = 0; offset < reported + 2 * block; offset += block)
    {
        for (size_t c = 0; c < amplitudes.size(); ++c)
            signal.inputs[c][impulse] = offset == 0 ? amplitudes[c] : 0.0f;
        signal.process(core);
        for (size_t c = 0; c < amplitudes.size(); ++c)
            for (int i = 0; i < block; ++i)
                near(signal.outputs[c][i], offset + i == impulse + compensated ? amplitudes[c] * gain : 0.0f,
                     "Long PDC impulse amplitude or sample position", 0.0f);
    }
}

void highLatencyPowerOn(bool bypass)
{
    auto plugin = std::make_unique<LongDelayProcessor>();
    si::Slot slot(std::move(plugin), "test", 2, rate, block);
    slot.initialiseBypass(bypass);
    slot.initialiseDeactivated(true);
    si::Scratch audio{};
    auto dc = [&] {
        audio[0].fill(1.0f); audio[1].fill(1.0f);
        slot.process(audio, 2, block);
        for (int i = 0; i < block; ++i)
            require(audio[0][i] >= 0.5f && audio[1][i] >= 0.5f, "Power on must not drop out");
    };
    dc();
    slot.deactivated.store(false);
    for (int i = 0; i < 12; ++i) dc();
    for (int n = 0; n < 9; ++n)
    {
        audio[0].fill(0.0f); audio[1].fill(0.0f);
        if (n == 4) audio[0][0] = audio[1][0] = 1.0f;
        slot.process(audio, 2, block);
        if (n >= 4)
            for (int i = 0; i < block; ++i)
                near(audio[0][i], n == 8 && i == 0 ? 1.0f : 0.0f, "High latency impulse");
    }
}

void chainDelayPowerFade(bool bypass)
{
    si::Chain chain{};
    chain.width = 2; chain.input = chain.output = 0;
    chain.state = std::make_shared<si::ChainState>(rate);
    chain.state->wetDry.store(0.5f);
    chain.state->wetDryRamp.setCurrentAndTargetValue(0.5f);
    chain.state->bypassed.store(bypass);
    chain.state->bypassRamp.setCurrentAndTargetValue(bypass ? 0.0f : 1.0f);
    chain.slots[0] = std::make_shared<si::Slot>(std::make_unique<LongDelayProcessor>(), "test", 2, rate, block);
    float input[block]{}, output[block]{};
    const float* in[]{input, input}; float* out[]{output, nullptr};
    int sample = 0;
    float previous = 0.0f;
    auto run = [&](bool check) {
        for (int i = 0; i < block; ++i) input[i] = 0.8f * std::sin(0.002f * static_cast<float>(sample + i));
        std::fill_n(output, block, 0.0f);
        chain.process(in, 2, out, 2, 0, block, false);
        for (int i = 0; i < block; ++i)
        {
            if (check)
                require(std::abs(output[i] - previous) < 0.01f, "Chain delay transition clicks");
            previous = output[i];
        }
        sample += block;
    };
    for (int n = 0; n < 12; ++n) run(false);
    chain.slots[0]->deactivated.store(true);
    for (int n = 0; n < 6; ++n) run(true);
    chain.slots[0]->deactivated.store(false);
    for (int n = 0; n < 12; ++n) run(true);
}

void slotPowerOff()
{
    SIEngine engine;
    auto& core = engine.core;
    const auto id = core.addChain("Power", true, 0, 0);
    juce::String error;
    auto plugin = std::make_unique<DelayedGainProcessor>();
    auto* raw = plugin.get();
    raw->setLatencySamples(96);
    require(core.injectPlugin(id, 0, std::move(plugin), error), "Inject delayed plugin");
    auto* slot = core.findSlot(id, 0);
    SISlotInfo info{};
    SIChainMeter meter{};
    require(si_engine_set_slot_bypass(&engine, id, 0, true), "Set bypass");
    require(si_engine_get_slot_info(&engine, id, 0, &info) && info.bypassed && info.latency_samples == 96, "Bypass retains latency");
    require(si_engine_set_slot_deactivated(&engine, id, 0, true), "Power off");
    require(si_engine_get_slot_info(&engine, id, 0, &info) && info.deactivated && info.bypassed && info.latency_samples == 0
            && core.findChain(id)->latency() == 0 && si_engine_poll_chain_meter(&engine, id, &meter)
            && meter.total_latency_samples == 0, "Power off removes latency");
    si::Scratch audio{};
    for (int n = 0; n < 3; ++n) {
        audio[0].fill(1.0f); audio[1].fill(1.0f);
        slot->process(audio, 2, block);
    }
    const auto calls = raw->calls;
    audio[0].fill(0.0f); audio[1].fill(0.0f);
    audio[0][0] = audio[1][0] = 1.0f;
    slot->process(audio, 2, block);
    near(audio[0][0], 1.0f, "Power off passes impulse immediately");
    require(raw->calls == calls, "Power off suspends plugin");
    require(si_engine_set_slot_deactivated(&engine, id, 0, false), "Power on");
    require(si_engine_get_slot_info(&engine, id, 0, &info) && !info.deactivated && info.latency_samples == 96, "Power on restores latency");
    audio[0].fill(0.0f); audio[1].fill(0.0f);
    slot->process(audio, 2, block);
    for (int n = 0; n < block; ++n) near(audio[0][n], 0.0f, "Power on clears dry history logically");
    require(si_engine_set_slot_bypass(&engine, id, 0, false), "Enable plugin");
    slot->process(audio, 2, block);
    require(raw->calls > calls, "Power on resumes plugin");
}

void copyOperations()
{
    SIEngine engine;
    auto* e = &engine;
    auto& core = engine.core;
    const int a = core.addChain("A", true, 0, 0), b = core.addChain("B", true, 0, 0);
    juce::String error;
    auto id = [&](int chain, int slot) { return si_engine_get_slot_instance_id(e, chain, slot); };
    auto processor = [&](int chain, int slot) { return static_cast<Stateful*>(core.findSlot(chain, slot)->processor.get()); };
    for (int i : {0, 1, 3})
    {
        require(core.injectPlugin(a, i, std::make_unique<Stateful>(), error), "Inject stateful");
        processor(a, i)->value = i + 10;
    }
    const auto x = id(a, 0), y = id(a, 1), z = id(a, 3);
    require(x && y && z && x != y && y != z, "Unique IDs");
    require(si_engine_move_slot(e, a, 0, b, 5) && id(b, 5) == x && !id(a, 0), "Move ID");
    require(si_engine_move_slot(e, b, 5, a, 1) && id(b, 5) == y && id(a, 1) == x, "Swap IDs");
    require(si_engine_move_slot(e, b, 5, a, 0), "Move back");
    require(si_engine_reorder_slot(e, a, 0, 3) && id(a, 0) == x && !id(a, 1)
            && id(a, 2) == z && id(a, 3) == y, "Rotate forward");
    require(si_engine_reorder_slot(e, a, 3, 0) && id(a, 0) == y && id(a, 1) == x
            && !id(a, 2) && id(a, 3) == z, "Rotate backward");
    si_engine_set_slot_bypass(e, a, 3, true);
    int attempts = 0, failAt = 0;
    core.cloneFactory = [&](const si::Slot&) { return ++attempts == failAt ? nullptr : std::make_unique<Stateful>(); };
    char buf[64]{};
    require(si_engine_copy_slot(e, a, 3, b, 7, false, buf, sizeof(buf)) == 0 && id(b, 7) != z
            && processor(b, 7) != processor(a, 3) && processor(b, 7)->value == 13
            && core.findSlot(b, 7)->bypassed, "Independent clone");
    processor(b, 7)->value = 99;
    require(processor(a, 3)->value == 13, "Shared clone state");
    const auto old = id(b, 7);
    require(si_engine_copy_slot(e, a, 0, b, 7, false, buf, sizeof(buf)) == SI_COPY_ERR_OCCUPIED
            && buf[0] && id(b, 7) == old, "Overwrite protection");
    require(!si_engine_copy_slot(e, a, 0, b, 7, true, buf, sizeof(buf)) && !buf[0]
            && id(b, 7) != old && processor(b, 7)->value == 11, "Confirmed overwrite");
    const auto retained = id(b, 7);
    require(si_engine_copy_chain_slots(e, a, b, false, nullptr, 0) == SI_COPY_ERR_OCCUPIED, "Chain protection");
    failAt = attempts + 2;
    require(si_engine_copy_chain_slots(e, a, b, true, nullptr, 0) == SI_COPY_ERR_CREATE_FAILED
            && id(b, 7) == retained && !id(b, 0) && processor(b, 7)->value == 11, "Partial commit");
    require(!si_engine_copy_chain_slots(e, a, b, true, nullptr, 0) && !id(b, 7) && !id(b, 2)
            && processor(b, 0)->value == 11 && processor(b, 1)->value == 10 && processor(b, 3)->value == 13
            && core.findSlot(b, 3)->bypassed && core.findChain(b)->latency() == 34, "Chain state");
    processor(b, 1)->setLatencySamples(50);
    SISlotInfo info{};
    require(si_engine_get_slot_info(e, b, 1, &info) && info.latency_samples == 50, "Live latency");
    require(si_engine_set_slot_deactivated(e, a, 3, true), "Deactivate source");
    require(!si_engine_copy_slot(e, a, 3, b, 7, true, buf, sizeof(buf)) && core.findSlot(b, 7)->deactivated.load(), "Copy preserves power");
    si_engine_set_chain_params(e, a, -6, true, false, true, 0.4f);
    failAt = attempts + 2;
    require(si_engine_duplicate_chain(e, a, "C", 2, 2, nullptr, 0) == SI_COPY_ERR_CREATE_FAILED
            && core.graph.current().chains.size() == 2, "Duplicate rollback");
    const int c = si_engine_duplicate_chain(e, a, "C", 2, 2, nullptr, 0);
    const auto* chain = core.findChain(c);
    require(c > 0 && chain && chain->width == 2 && chain->input == 2 && chain->output == 2
            && chain->name == "C" && chain->state->muted && chain->state->bypassed
            && chain->state->polarity == -1 && chain->state->wetDry == 0.4f
            && chain->state->trim == core.findChain(a)->state->trim.load()
            && processor(c, 3)->value == 13 && core.findSlot(c, 3)->deactivated.load() && id(c, 3) != z && !id(c, 2), "Duplicate settings");
    Signal signal;
    signal.inputs[2].fill(1);
    signal.process(core);
    for (auto sample : signal.outputs[2])
        require(sample == 0, "Duplicate leaked first block");
}

void editorGeometry()
{
    SIEngine engine;
    auto* e = &engine;
    auto& core = engine.core;
    int a = core.addChain("Editor", true, 0, 0);
    juce::String error;
    struct Editor final : juce::AudioProcessorEditor
    {
        explicit Editor(juce::AudioProcessor& p) : AudioProcessorEditor(p) { setSize(300, 150); }
    };
    struct WithEditor final : GainProcessor
    {
        bool hasEditor() const override { return true; }
        juce::AudioProcessorEditor* createEditor() override { return new Editor(*this); }
    };
    require(core.injectPlugin(a, 0, std::make_unique<WithEditor>(), error), "Editor processor");
    auto* slot = core.findSlot(a, 0);
    const auto id = slot->instanceID;
    slot->editor.reset(slot->processor->createEditorAndMakeActive());
    auto& editor = *slot->editor;
    slot->session = std::make_unique<si::EditorSession>(editor, id, core.editorCallback);
    SIEditorGeometry g{};
    int w{}, h{};
    require(si_engine_get_editor_geometry(e, id, &g) && !g.resizable && g.min_width == 300
            && si_engine_set_editor_size(e, id, 800, 700, &w, &h) && w == 300 && h == 150, "Fixed editor");
    editor.setResizable(true, false);
    editor.setResizeLimits(200, 100, 800, 400);
    editor.getConstrainer()->setFixedAspectRatio(2);
    require(si_engine_get_editor_geometry(e, id, &g) && g.resizable && g.min_height == 100
            && g.max_width == 800 && g.fixed_aspect_ratio == 2, "Editor limits");
    require(si_engine_constrain_editor_size(e, id, 30, 20, true, false, false, false, &w, &h)
            && w == 200 && h == 100 && editor.getWidth() == 300, "Constrain without resizing");
    require(si_engine_set_editor_size(e, id, 1200, 900, &w, &h) && w == 800 && h == 400, "Max editor");
    si_engine_resize_slot_editor(e, a, 0, 50, 25);
    require(editor.getWidth() == 200 && editor.getHeight() == 100, "Legacy editor resize");
    struct Event { int count{}; uint64_t id{}; int width{}, height{}; } event;
    si_engine_set_editor_bounds_callback(e, [](void* context, uint64_t instance, int width, int height)
    {
        auto& ev = *static_cast<Event*>(context);
        ev = {ev.count + 1, instance, width, height};
    }, &event);
    editor.setSize(500, 250);
    require(si_engine_reorder_slot(e, a, 0, 4), "Reorder editor");
    pumpEditorMessages();
    require(event.count == 1 && event.id == id && event.width == 500 && event.height == 250, "Resize callback");
    editor.setSize(600, 300);
    require(si_engine_close_editor_by_instance(e, id) && !si_engine_get_editor_geometry(e, id, &g), "Close editor");
    pumpEditorMessages();
    require(event.count == 1 && !slot->processor->getActiveEditor(), "Late callback or stale editor");
}

void trimAndPolarity()
{
    si::EngineCore core;
    const auto id = core.addChain("Trim", false, 0, 0);
    require(id > 0, "Could not create trim chain");
    auto& state = *core.findChain(id)->state;
    const auto gain = std::pow(10.0f, -6.0f / 20.0f);
    state.trim.store(gain);
    state.polarity.store(-1.0f);
    Signal signal;
    signal.inputs[0].fill(0.5f);
    signal.process(core);
    signal.process(core);
    near(signal.outputs[0].back(), -0.5f * gain, "Trim and polarity after ramp");
    require(signal.outputs[0].front() > signal.outputs[0].back(), "Polarity did not ramp");
}

void trueBypass(bool chainBypass)
{
    si::EngineCore core;
    const auto id = core.addChain("Bypass", true, 0, 0);
    auto plugin = std::make_unique<GainProcessor>();
    auto* mock = plugin.get();
    juce::String error;
    require(core.injectPlugin(id, 0, std::move(plugin), error), "Could not inject gain processor");

    Signal signal;
    signal.sine(0);
    signal.process(core);
    near(signal.outputs[0].back(), 0.0f, "Wet signal must be silent");
    require(mock->calls == 1, "Wet processor should run");

    if (chainBypass)
        core.findChain(id)->state->bypassed.store(true);
    else
        core.findSlot(id, 0)->bypassed.store(true);

    constexpr int fadeSamples = 480;
    float previous = signal.outputs[0].back();
    for (int b = 1; b <= 3; ++b)
    {
        signal.sine(b * block);
        signal.process(core);
        for (int i = 0; i < block; ++i)
        {
            const auto wetToDry = std::min(1.0f, static_cast<float>((b - 1) * block + i + 1) / fadeSamples);
            const auto actual = signal.outputs[0][i];
            near(actual, signal.inputs[0][i] * wetToDry, "10 ms bypass envelope");
            require(std::abs(actual - previous) < 0.032f, "Bypass introduced a discontinuity");
            previous = actual;
        }
    }
    require(mock->calls == 3 && mock->processedSamples == block + fadeSamples,
            "Processor should stop at the fade-out boundary");

    if (chainBypass)
        core.findChain(id)->state->bypassed.store(false);
    else
        core.findSlot(id, 0)->bypassed.store(false);
    signal.sine(4 * block);
    signal.process(core);
    require(mock->calls == 4, "Processor should resume on fade-in");
    near(signal.outputs[0][0], signal.inputs[0][0] * (1.0f - 1.0f / fadeSamples), "Bypass fade-in");
}

void sanitize()
{
    si::EngineCore core;
    const auto id = core.addChain("Safety", true, 0, 0);
    auto plugin = std::make_unique<GainProcessor>();
    plugin->emitInvalid = true;
    juce::String error;
    require(core.injectPlugin(id, 0, std::move(plugin), error), "Could not inject unsafe processor");
    Signal signal;
    signal.inputs[0][4] = 0.25f;
    signal.process(core);
    const auto& out = signal.outputs[0];
    near(out[0], 0.0f, "NaN sanitation");
    near(out[1], 0.0f, "Infinity sanitation");
    near(out[2], 1.0f, "Positive clamp");
    near(out[3], -1.0f, "Negative clamp");
    near(out[4], 0.25f, "Finite sample");
}

void routing()
{
    si::EngineCore core;
    core.addChain("First", true, 0, 0);
    const auto second = core.addChain("Second", true, 2, 2);
    Signal signal;
    for (int c = 0; c < 4; ++c)
        signal.inputs[c].fill(static_cast<float>(c + 1) / 10.0f);
    signal.process(core);
    for (int c = 0; c < 4; ++c)
        near(signal.outputs[c][0], signal.inputs[c][0], "Independent output routing");

    require(core.routeChain(second, true, 2, 0), "Could not reroute second insert");
    signal.process(core);
    near(signal.outputs[0][0], 0.4f, "Left sum");
    near(signal.outputs[1][0], 0.6f, "Right sum");
    near(signal.outputs[2][0], 0.0f, "Previously used output must be cleared");
    near(signal.outputs[3][0], 0.0f, "Previously used output must be cleared");
}

void expectHardwareOutputs(const Signal& signal, const std::array<float, 4>& expected, const char* message)
{
    for (size_t c = 0; c < expected.size(); ++c)
        for (const auto sample : signal.outputs[c])
            near(sample, expected[c], message);
}

void unassignedInsertRouting(bool stereo)
{
    SIEngine engine;
    auto* e = &engine;
    Signal signal;
    signal.inputs[0].fill(0.25f);
    signal.inputs[1].fill(-0.5f);
    signal.inputs[2].fill(0.125f);
    signal.inputs[3].fill(-0.25f);
    const auto id = si_engine_add_chain(e, "Insert", stereo, SI_CHANNEL_UNASSIGNED, 0);
    require(id > 0, "Create insert with unassigned input");
    const std::array<float, 4> hardware{0.25f, stereo ? -0.5f : 0.0f};
    signal.process(engine.core);
    expectHardwareOutputs(signal, {}, "Unassigned input supplies silence");
    require(si_engine_set_chain_routing(e, id, stereo, 0, 0), "Assign insert input");
    signal.process(engine.core);
    expectHardwareOutputs(signal, hardware, "Assigned insert input reaches hardware");
    require(si_engine_set_chain_routing(e, id, stereo, SI_CHANNEL_UNASSIGNED, 0), "Unassign insert input");
    signal.process(engine.core);
    expectHardwareOutputs(signal, {}, "Unassigning input clears the previously used signal");

    juce::String error;
    require(engine.core.injectPlugin(id, 0, std::make_unique<ArithmeticProcessor>(false), error),
            "Insert processor that generates signal on silence");
    signal.process(engine.core);
    expectHardwareOutputs(signal, {0.25f, stereo ? 0.25f : 0.0f}, "Plugin processes unassigned input");
    require(si_engine_set_chain_routing(e, id, stereo, 0, 0), "Reassign insert input");
    signal.process(engine.core);
    const std::array<float, 4> processed{0.5f, stereo ? -0.25f : 0.0f};
    expectHardwareOutputs(signal, processed, "Reassigned input reaches plugin");

    require(si_engine_set_chain_routing(e, id, stereo, 0, SI_CHANNEL_UNASSIGNED), "Unassign insert output");
    signal.process(engine.core);
    expectHardwareOutputs(signal, {}, "Unassigned insert output leaves all hardware channels silent");
    SIChainMeter meter{};
    require(si_engine_poll_chain_meter(e, id, &meter), "Read unassigned insert meters");
    near(meter.in_peak_l, 0.25f, "Unassigned insert output retains input metering");
    near(meter.out_peak_l, 0.5f, "Unassigned insert output meters processed signal");
    near(meter.in_peak_r, stereo ? 0.5f : 0.0f, "Unassigned insert right input meter");
    near(meter.out_peak_r, stereo ? 0.25f : 0.0f, "Unassigned insert right output meter");
    require(si_engine_set_pfl_bus(e, 2, 0.0f) && si_engine_set_chain_pfl(e, id, true), "Listen to unassigned insert");
    for (int i = 0; i < 3; ++i)
        signal.process(engine.core);
    expectHardwareOutputs(signal, {0.0f, 0.0f, 0.5f, stereo ? -0.25f : 0.5f}, "Unassigned insert feeds PFL");
    require(si_engine_set_chain_pfl(e, id, false)
            && si_engine_set_chain_routing(e, id, stereo, 0, 0), "Reassign insert output");
    for (int i = 0; i < 3; ++i)
        signal.process(engine.core);
    expectHardwareOutputs(signal, processed, "Reassigned insert output reaches hardware");
}

void unassignedBusRouting(bool stereo)
{
    SIEngine engine;
    auto* e = &engine;
    auto& core = engine.core;
    const auto bus = si_engine_add_bus(e, "Bus", stereo, SI_CHANNEL_UNASSIGNED);
    const auto first = si_engine_add_chain(e, "First", stereo, 0, SI_CHANNEL_UNASSIGNED);
    const auto second = si_engine_add_chain(e, "Second", stereo, 2, SI_CHANNEL_UNASSIGNED);
    require(bus > 0 && first > 0 && second > 0, "Create unassigned output routes");
    require(si_engine_set_chain_output_bus(e, first, bus)
            && si_engine_set_chain_output_bus(e, second, bus), "Connect feeders with unassigned physical outputs");
    juce::String error;
    require(core.injectPlugin(bus, 0, std::make_unique<ArithmeticProcessor>(true), error),
            "Insert gain on unassigned bus");
    Signal signal;
    signal.inputs[0].fill(0.25f);
    signal.inputs[1].fill(-0.25f);
    signal.inputs[2].fill(0.125f);
    signal.inputs[3].fill(-0.5f);
    signal.process(core);
    expectHardwareOutputs(signal, {}, "Unassigned bus output leaves all hardware channels silent");
    SIChainMeter meter{};
    require(si_engine_poll_chain_meter(e, bus, &meter), "Read unassigned bus meters");
    near(meter.in_peak_l, 0.375f, "Unassigned bus input meter sees both feeders");
    near(meter.out_peak_l, 0.75f, "Unassigned bus output meter sees processed sum");
    near(meter.in_peak_r, stereo ? 0.75f : 0.0f, "Unassigned bus right input meter");
    near(meter.out_peak_r, stereo ? 1.5f : 0.0f, "Unassigned bus right output meter");
    require(si_engine_set_pfl_bus(e, 2, 0.0f) && si_engine_set_chain_pfl(e, bus, true), "Listen to unassigned bus");
    for (int i = 0; i < 3; ++i)
        signal.process(core);
    expectHardwareOutputs(signal, {0.0f, 0.0f, 0.75f, stereo ? -1.0f : 0.75f}, "Unassigned bus feeds PFL");

    require(si_engine_remove_chain(e, bus), "Remove unassigned bus");
    for (const auto id : {first, second})
    {
        const auto* feeder = core.findChain(id);
        require(feeder && feeder->outputBusId == 0 && feeder->targetBusState == nullptr
                && feeder->output == SI_CHANNEL_UNASSIGNED && feeder->state->muted.load(),
                "Bus removal disconnects and mutes unassigned feeder");
        require(si_engine_set_chain_params(e, id, 0.0f, false, false, false, 1.0f), "Unmute disconnected feeder");
    }
    for (int i = 0; i < 3; ++i)
        signal.process(core);
    expectHardwareOutputs(signal, {}, "Disconnected feeders remain physically unassigned");
}

void unassignedRoutingValidation()
{
    SIEngine engine;
    auto* e = &engine;
    constexpr auto maxChannel = std::numeric_limits<int32_t>::max();
    for (bool stereo : {false, true})
    {
        const auto limit = maxChannel - static_cast<int>(stereo);
        const auto insert = si_engine_add_chain(e, "Insert", stereo, limit, limit);
        const auto bus = si_engine_add_bus(e, "Bus", stereo, limit);
        require(insert > 0 && bus > 0, "Accept the largest valid physical channel");
        for (const auto invalid : {-2, stereo ? maxChannel : std::numeric_limits<int32_t>::min()})
        {
            require(si_engine_add_chain(e, "Bad input", stereo, invalid, 0) <= 0, "Reject invalid insert input");
            require(si_engine_add_chain(e, "Bad output", stereo, 0, invalid) <= 0, "Reject invalid insert output");
            require(si_engine_add_bus(e, "Bad bus", stereo, invalid) < 0, "Reject invalid bus output");
            require(!si_engine_set_chain_routing(e, insert, stereo, invalid, 0), "Reject invalid insert input route");
            require(!si_engine_set_chain_routing(e, insert, stereo, 0, invalid), "Reject invalid insert output route");
            require(!si_engine_set_chain_routing(e, bus, stereo, 0, invalid), "Reject invalid bus output route");
        }
        require(engine.core.findChain(insert)->input == limit && engine.core.findChain(insert)->output == limit
                && engine.core.findChain(bus)->output == limit, "Rejected routing preserves existing physical routes");
        require(si_engine_set_chain_routing(e, bus, stereo, -99, SI_CHANNEL_UNASSIGNED)
                && engine.core.findChain(bus)->input == SI_CHANNEL_UNASSIGNED, "Ignore bus input while unassigning output");
        require(si_engine_set_chain_routing(e, bus, stereo, -99, limit), "Reassign bus output");
        const auto insertCopy = si_engine_duplicate_chain(e, insert, "Insert copy", SI_CHANNEL_UNASSIGNED,
                                                        SI_CHANNEL_UNASSIGNED, nullptr, 0);
        const auto busCopy = si_engine_duplicate_chain(e, bus, "Bus copy", -99, SI_CHANNEL_UNASSIGNED, nullptr, 0);
        for (const auto id : {insertCopy, busCopy})
        {
            const auto* copy = engine.core.findChain(id);
            require(copy && copy->input == SI_CHANNEL_UNASSIGNED && copy->output == SI_CHANNEL_UNASSIGNED,
                    "Duplicate supports unassigned physical routes");
        }
    }
}

void summingBusRouting()
{
    SIEngine engine;
    auto* e = &engine;
    auto& core = engine.core;
    const auto bus = si_engine_add_bus(e, "Sum", true, 2);
    const auto mono = si_engine_add_chain(e, "Mono", false, 0, 0);
    const auto stereo = si_engine_add_chain(e, "Stereo", true, 1, 0);
    const auto otherBus = si_engine_add_bus(e, "Other sum", false, 3);
    require(bus > 0 && otherBus > 0 && core.findChain(bus)->input == -1, "Create buses");
    require(si_engine_add_bus(nullptr, "Invalid", true, 0) == -1
            && si_engine_add_bus(e, nullptr, true, 0) == -1
            && si_engine_add_bus(e, "Invalid", true, -2) == -1, "Invalid bus creation");
    require(si_engine_set_chain_output_bus(e, mono, bus)
            && si_engine_set_chain_output_bus(e, stereo, bus), "Route inserts to sum");
    require(!si_engine_set_chain_output_bus(e, bus, bus)
            && !si_engine_set_chain_output_bus(e, bus, otherBus)
            && !si_engine_set_chain_output_bus(e, bus, 0)
            && !si_engine_set_chain_output_bus(e, mono, stereo)
            && !si_engine_set_chain_output_bus(e, mono, -1)
            && !si_engine_set_chain_output_bus(e, mono, 999), "Reject invalid routes and cycles");

    constexpr int samples = si::maxBlockSize + 3;
    std::array<std::array<float, samples>, 3> input{};
    std::array<std::array<float, samples>, 4> output{};
    const float* in[]{input[0].data(), input[1].data(), input[2].data()};
    float* out[]{output[0].data(), output[1].data(), output[2].data(), output[3].data()};
    input[0].fill(0.25f);
    input[1].fill(0.5f);
    input[2].fill(-0.125f);
    input[0].back() = input[1].back() = input[2].back() = 0.0f;
    core.processOfflineBlock(in, 3, out, 4, samples);
    for (int i = 0; i < samples; ++i)
    {
        near(output[0][i], 0.0f, "Routed insert must not write hardware left");
        near(output[1][i], 0.0f, "Routed insert must not write hardware right");
        near(output[2][i], input[0][i] + input[1][i], "Stereo bus left sum across chunks");
        near(output[3][i], input[0][i] + input[2][i], "Stereo bus right sum across chunks");
    }

    require(si_engine_set_chain_routing(e, bus, false, -99, 2)
            && core.findChain(bus)->input == -1, "Bus resize ignores hardware input");
    core.processOfflineBlock(in, 3, out, 4, samples);
    near(output[2][0], 0.4375f, "Mono sum uses unity mono and averaged stereo");
    near(output[3][0], 0.0f, "Mono bus only writes one output");

    require(si_engine_set_chain_output_bus(e, mono, 0), "Explicit hardware route");
    core.processOfflineBlock(in, 3, out, 4, samples);
    near(output[0][0], 0.25f, "Explicit hardware fallback");
    near(output[2][0], 0.1875f, "Stereo downmix after mono disconnect");
    require(si_engine_set_chain_output_bus(e, mono, bus), "Reconnect mono");

    const auto busCopy = si_engine_duplicate_chain(e, bus, "Bus copy", -1, 3, nullptr, 0);
    const auto monoCopy = si_engine_duplicate_chain(e, mono, "Insert copy", 0, 0, nullptr, 0);
    require(busCopy > 0 && core.findChain(busCopy)->isBus && core.findChain(busCopy)->input == -1
            && core.findChain(busCopy)->state != core.findChain(bus)->state
            && monoCopy > 0 && core.findChain(monoCopy)->outputBusId == bus, "Duplicate bus and insert routes");

    require(si_engine_remove_chain(e, bus), "Remove routed bus");
    for (const auto id : {mono, stereo, monoCopy})
        require(core.findChain(id)->outputBusId == 0 && core.findChain(id)->targetBusState == nullptr
                && core.findChain(id)->state->muted.load(),
                "Removal clears every route to the bus and mutes feeders for safety");
    core.processOfflineBlock(in, 3, out, 4, samples);
    near(output[0][0], 0.0f, "Removed bus feeders stay silent until unmuted (L)");
    near(output[1][0], 0.0f, "Removed bus feeders stay silent until unmuted (R)");
    near(output[2][0], 0.0f, "Removed bus output is silent");
    for (const auto id : {mono, stereo})
        require(si_engine_set_chain_params(e, id, 0.0f, false, false, false, 1.0f), "Unmute feeder after bus removal");
    for (int i = 0; i < 2; ++i)
        core.processOfflineBlock(in, 3, out, 4, samples);
    near(output[0][0], 0.75f, "Unmuted feeders route to hardware left");
    near(output[1][0], -0.125f, "Unmuted feeders route to hardware right");
}

void summingBusControls()
{
    SIEngine engine;
    auto* e = &engine;
    const auto insert = si_engine_add_chain(e, "Source", false, 0, 0);
    const auto bus = si_engine_add_bus(e, "Sum", false, 1);
    require(si_engine_set_chain_output_bus(e, insert, bus), "Connect source");
    Signal signal;
    signal.inputs[0].fill(0.25f);
    require(si_engine_set_chain_params(e, bus, 20.0f * std::log10(2.0f), true, false, false, 1.0f),
            "Set bus trim and polarity");
    for (int i = 0; i < 2; ++i)
        signal.process(engine.core);
    near(signal.outputs[1].back(), -0.5f, "Bus trim and phase");
    SIChainMeter meter{};
    require(si_engine_poll_chain_meter(e, bus, &meter), "Read bus meters");
    near(meter.in_peak_l, 0.25f, "Bus input meter precedes trim");
    near(meter.out_peak_l, 0.5f, "Bus output meter follows trim");

    require(si_engine_set_chain_params(e, bus, 0, false, true, false, 1.0f), "Mute bus");
    // Measure a full silent block after the mute ramp completes.
    for (int i = 0; i < 3; ++i)
        signal.process(engine.core);
    near(signal.outputs[1].back(), 0.0f, "Bus mute");
    require(si_engine_poll_chain_meter(e, bus, &meter), "Read muted bus meters");
    near(meter.in_peak_l, 0.25f, "Muted bus retains input meter");
    near(meter.out_peak_l, 0.0f, "Muted bus output meter");
    require(si_engine_set_chain_params(e, bus, 0, false, false, false, 1.0f), "Unmute bus");

    auto processor = std::make_unique<GainProcessor>();
    auto* mock = processor.get();
    juce::String error;
    require(engine.core.injectPlugin(bus, 0, std::move(processor), error), "Insert processor on bus");
    for (int b = 0; b < 2; ++b)
        signal.process(engine.core);
    near(signal.outputs[1].back(), 0.0f, "Bus plugin processes the sum after unmute");
    for (bool global : {false, true})
    {
        if (global)
            si_engine_set_global_bypass(e, true);
        else
            require(si_engine_set_chain_params(e, bus, 0, false, false, true, 1.0f), "Bypass bus");
        constexpr int fadeSamples = 480;
        const auto processed = mock->processedSamples;
        for (int b = 0; b < 3; ++b)
        {
            signal.process(engine.core);
            for (int i = 0; i < block; ++i)
            {
                const auto dry = std::min(1.0f, static_cast<float>(b * block + i + 1) / fadeSamples);
                near(signal.outputs[1][i], 0.25f * dry, "10 ms bus bypass envelope");
                near(signal.outputs[0][i], 0.0f, "Bypass retains bus routing");
            }
        }
        require(mock->processedSamples - processed == fadeSamples, "Bus plugin stops after bypass fade");
        require(si_engine_set_chain_params(e, bus, 0, false, false, false, 1.0f), "Restore bus processing");
        si_engine_set_global_bypass(e, false);
        for (int b = 0; b < 2; ++b)
            signal.process(engine.core);
        near(signal.outputs[1].back(), 0.0f, "Bus plugin resumes after bypass");
    }
}

void masterMetering()
{
    SIEngine engine;
    auto* e = &engine;
    SIMasterMeters meters{};
    const auto poll = [&] { require(si_engine_poll_master_meters(e, &meters), "Poll master meters"); };
    require(!si_engine_poll_master_meters(nullptr, &meters) && !si_engine_poll_master_meters(e, nullptr),
            "Reject invalid master meter poll");
    poll();
    require(meters.output_count == 0, "No outputs before processing");

    const auto first = si_engine_add_chain(e, "First stereo", true, 0, 0);
    const auto second = si_engine_add_chain(e, "Second stereo", true, 2, 0);
    require(first > 0 && second > 0, "Route two stereo chains to the same hardware pair");
    require(si_engine_set_pfl_bus(e, -1, -6.0f) && si_engine_set_chain_pfl(e, first, true),
            "Listen to the first chain with trim and no PFL hardware output");

    Signal signal;
    signal.inputs[0].fill(0.25f);
    signal.inputs[1].fill(-0.5f);
    signal.inputs[2].fill(0.5f);
    signal.inputs[3].fill(0.125f);
    for (int i = 0; i < 4; ++i)
        signal.process(engine.core);
    poll();
    signal.process(engine.core);
    poll();
    const auto trim = juce::Decibels::decibelsToGain(-6.0f);
    require(meters.output_count == 4, "Report the offline hardware outputs");
    near(meters.output_peaks[0], 0.75f, "Summed hardware left peak");
    near(meters.output_peaks[1], 0.375f, "Summed hardware right peak");
    near(meters.output_peak_holds[0], 0.75f, "Summed hardware left hold");
    near(meters.pfl_peak_l, 0.25f * trim, "Trimmed unassigned PFL left peak");
    near(meters.pfl_peak_r, 0.5f * trim, "Trimmed unassigned PFL right peak");
    near(meters.pfl_peak_hold_r, 0.5f * trim, "Trimmed unassigned PFL right hold");
    near(meters.output_peaks[2], 0.0f, "Unassigned PFL does not feed hardware");
    require(!meters.pfl_clip && !meters.output_clips[0] && !meters.output_clamped[0], "Clean signals are not clipped");
    poll();
    near(meters.output_peaks[0], 0.0f, "Polling consumes the hardware peak");
    near(meters.pfl_peak_l, 0.0f, "Polling consumes the PFL peak");
    near(meters.output_peak_holds[0], 0.75f, "Polling preserves the hardware hold");

    signal.inputs[0].fill(0.75f);
    signal.inputs[1].fill(-0.75f);
    signal.inputs[3].fill(-0.25f);
    require(si_engine_set_pfl_bus(e, -1, 6.0f), "Raise PFL trim into clipping");
    for (int i = 0; i < 4; ++i)
        signal.process(engine.core);
    poll();
    near(meters.output_peaks[0], 1.25f, "Overdrive measured before the hardware clamp");
    near(signal.outputs[0].back(), 1.0f, "Hardware output remains clamped");
    require(meters.output_clips[0] && meters.output_clamped[0] && meters.pfl_clip, "Latch output and PFL overdrive");
    require(meters.output_clips[1] && !meters.output_clamped[1], "Unity magnitude clips without clamping");
    require(!meters.output_clips[2] && !meters.output_clamped[2], "Silent output stays clear");
    SIAudioStatus status{};
    engine.core.audioStatus(status);
    require(status.safety_clamp_count > 0, "Count output safety clamps");

    si_engine_reset_master_peaks(e);
    poll();
    near(meters.output_peak_holds[0], 0.0f, "Reset clears hardware holds");
    near(meters.pfl_peak_hold_l, 0.0f, "Reset clears PFL holds");
    near(meters.pfl_peak_hold_r, 0.0f, "Reset clears both PFL holds");
    require(!meters.output_clips[0] && !meters.output_clips[1] && !meters.pfl_clip && meters.output_clamped[0],
            "Peak reset clears clip latches and preserves clamp latches");
    signal.process(engine.core);
    si_engine_reset_all_peaks(e);
    poll();
    near(meters.output_peak_holds[0], 0.0f, "All-peak reset includes hardware holds");
    near(meters.pfl_peak_hold_r, 0.0f, "All-peak reset includes PFL holds");
    require(!meters.output_clips[0] && !meters.pfl_clip, "All-peak reset includes master clips");
    si_engine_reset_safety_clamps(e);
    poll();
    engine.core.audioStatus(status);
    require(!meters.output_clamped[0] && status.safety_clamp_count == 0, "Safety reset clears the latch and counter");

    engine.core.processOfflineBlock(nullptr, 0, nullptr, 0, block);
    poll();
    require(meters.output_count == 4, "Zero outputs fall back to the last hardware count");
    std::array<float*, SI_MAX_OUTPUT_METERS + 1> manyOutputs{};
    engine.core.processOfflineBlock(nullptr, 0, manyOutputs.data(), static_cast<int>(manyOutputs.size()), block);
    poll();
    require(meters.output_count == SI_MAX_OUTPUT_METERS, "Limit the exposed hardware count");
}

void pflRouting()
{
    SIEngine engine;
    auto* e = &engine;
    const auto stereo = si_engine_add_chain(e, "Stereo", true, 0, 0);
    require(stereo > 0 && si_engine_set_pfl_bus(e, 2, 0.0f), "Configure PFL pair");
    juce::String error;
    require(engine.core.injectPlugin(stereo, 0, std::make_unique<ArithmeticProcessor>(true), error),
            "Insert gain on stereo chain");
    require(si_engine_set_chain_params(e, stereo, 0.0f, false, true, false, 0.5f),
            "Mute stereo chain and blend wet and dry");
    require(si_engine_set_chain_pfl(e, stereo, true), "Listen to muted stereo chain");
    Signal signal;
    signal.inputs[0].fill(0.25f);
    signal.inputs[1].fill(-0.5f);
    const auto settle = [&]
    {
        signal.process(engine.core);
        signal.process(engine.core);
    };
    settle();
    near(signal.outputs[0].back(), 0.0f, "Muted stereo main left");
    near(signal.outputs[1].back(), 0.0f, "Muted stereo main right");
    near(signal.outputs[2].back(), 0.375f, "Stereo PFL left follows wet/dry");
    near(signal.outputs[3].back(), -0.75f, "Stereo PFL right follows wet/dry");
    si_engine_set_global_bypass(e, true);
    settle();
    near(signal.outputs[2].back(), 0.25f, "Stereo PFL left follows bypass");
    near(signal.outputs[3].back(), -0.5f, "Stereo PFL right follows bypass");
    si_engine_set_global_bypass(e, false);
    require(si_engine_set_chain_pfl(e, stereo, false), "Stop stereo PFL");

    const auto mono = si_engine_add_chain(e, "Mono", false, 0, 0);
    const auto other = si_engine_add_chain(e, "Other", false, 2, 0);
    const auto bus = si_engine_add_bus(e, "Sum", false, 1);
    require(si_engine_set_chain_output_bus(e, mono, bus)
            && si_engine_set_chain_output_bus(e, other, bus), "Route both mono feeds to bus");
    require(si_engine_set_chain_params(e, bus, 0.0f, false, true, false, 1.0f), "Mute bus");
    require(engine.core.injectPlugin(bus, 0, std::make_unique<ArithmeticProcessor>(true), error),
            "Insert gain on bus");
    signal.inputs[2].fill(0.125f);
    require(si_engine_set_chain_pfl(e, mono, true), "Listen to mono chain");
    settle();
    near(signal.outputs[2].back(), 0.25f, "Mono PFL left");
    near(signal.outputs[3].back(), 0.25f, "Mono PFL right");
    require(si_engine_set_chain_pfl(e, bus, true), "Listen to muted bus");
    settle();
    near(signal.outputs[1].back(), 0.0f, "Muted bus main output");
    near(signal.outputs[2].back(), 1.0f, "Bus post-insert sum plus mono PFL left");
    near(signal.outputs[3].back(), 1.0f, "Bus post-insert sum plus mono PFL right");

    si_engine_clear_all_pfl(e);
    signal.process(engine.core);
    near(signal.outputs[2].front(), 479.0f / 480.0f, "Clear fades both taps");
    near(signal.outputs[3].front(), signal.outputs[2].front(), "Clear fades both sides together");
    signal.process(engine.core);
    near(signal.outputs[2].back(), 0.0f, "Clear silences all PFL taps left");
    near(signal.outputs[3].back(), 0.0f, "Clear silences all PFL taps right");
}

void pflFadesAndTrim()
{
    SIEngine engine;
    auto* e = &engine;
    const auto mono = si_engine_add_chain(e, "Mono", false, 0, 0);
    require(mono > 0 && si_engine_set_pfl_bus(e, 2, 0.0f), "Configure mono PFL");
    require(si_engine_set_chain_params(e, mono, 0.0f, false, true, false, 1.0f), "Mute mono main");
    Signal signal;
    signal.inputs[0].fill(1.0f);
    constexpr int fadeSamples = static_cast<int>(rate * 0.010);
    const auto checkFade = [&](float from, float to)
    {
        for (int b = 0; b < 2; ++b)
        {
            signal.process(engine.core);
            for (int i = 0; i < block; ++i)
            {
                const auto t = std::min(b * block + i + 1, fadeSamples) / static_cast<float>(fadeSamples);
                near(signal.outputs[2][i], std::lerp(from, to, t), "10 ms PFL fade left");
                near(signal.outputs[3][i], signal.outputs[2][i], "PFL gain advances once per stereo sample");
            }
        }
    };
    require(si_engine_set_chain_pfl(e, mono, true), "Enable PFL");
    checkFade(0.0f, 1.0f);
    require(si_engine_set_chain_pfl(e, mono, false), "Disable PFL tap");
    checkFade(1.0f, 0.0f);
    require(si_engine_set_chain_pfl(e, mono, true), "Re-enable PFL");
    checkFade(0.0f, 1.0f);
    require(si_engine_set_pfl_bus(e, 2, -6.0f), "Set PFL trim");
    const auto minusSix = std::pow(10.0f, -6.0f / 20.0f);
    checkFade(1.0f, minusSix);
    require(!si_engine_set_pfl_bus(e, -2, 0.0f)
            && !si_engine_set_pfl_bus(e, 0, std::numeric_limits<float>::quiet_NaN())
            && !si_engine_set_pfl_bus(e, 0, std::numeric_limits<float>::infinity())
            && !si_engine_set_chain_pfl(e, 0, true), "Reject invalid PFL settings");
    checkFade(minusSix, minusSix);
    require(si_engine_set_pfl_bus(e, -1, -100.0f), "Disable PFL hardware output");
    signal.process(engine.core);
    require(signal.outputs[2].front() > 0.0f && signal.outputs[2].back() < signal.outputs[2].front(),
            "Disabling PFL hardware output fades smoothly without clicking");
    signal.process(engine.core);
    signal.process(engine.core);
    for (const auto& channel : signal.outputs)
        for (const auto sample : channel)
            near(sample, 0.0f, "Disabled PFL hardware output is silent after fade");

    const auto minimum = std::pow(10.0f, -48.0f / 20.0f);
    require(si_engine_set_pfl_bus(e, 3, -48.0f), "Select pair with only the left output available");
    for (int b = 0; b < 3; ++b)
        signal.process(engine.core);
    near(signal.outputs[3].back(), minimum, "Re-enabled PFL settles at lower clamp after fade");
    signal.inputs[0].fill(0.25f);
    require(si_engine_set_pfl_bus(e, 2, 100.0f), "Set trim above upper clamp");
    const auto maximum = std::pow(10.0f, 12.0f / 20.0f);
    for (int b = 0; b < 5; ++b)
        signal.process(engine.core);
    near(signal.outputs[2].back(), 0.25f * maximum, "Route switch fades out old pair and settles at upper clamp");
    signal.inputs[0].fill(2.0f);
    checkFade(1.0f, 1.0f);
    require(si_engine_set_pfl_bus(e, std::numeric_limits<int32_t>::max(), 0.0f),
            "Accept an output index independent of the current device");
    for (int b = 0; b < 3; ++b)
        signal.process(engine.core);
    checkFade(0.0f, 0.0f);

    require(si_engine_set_pfl_bus(e, 2, 0.0f), "Restore PFL hardware pair");
    for (int b = 0; b < 5; ++b)
        signal.process(engine.core);
    constexpr int longBlock = si::maxBlockSize + 8;
    std::array<float, longBlock> input{}, output{};
    input[si::maxBlockSize - 1] = 0.25f;
    input[si::maxBlockSize] = -0.5f;
    const float* inputs[]{input.data()};
    float* outputs[]{nullptr, nullptr, nullptr, output.data()};
    engine.core.processOfflineBlock(inputs, 1, outputs, 4, longBlock);
    near(output[0], 0.0f, "First PFL chunk starts silent");
    near(output[si::maxBlockSize - 1], 0.25f, "PFL writes the end of the first chunk");
    near(output[si::maxBlockSize], -0.5f, "PFL writes the second chunk at its hardware offset");
    near(output.back(), 0.0f, "PFL scratch is cleared between chunks");
}

#if JUCE_PLUGINHOST_AU
void summingBusAppleAU()
{
    SIEngine engine;
    auto* e = &engine;
    const auto bus = si_engine_add_bus(e, "Low-pass sum", true, 0);
    const auto mono = si_engine_add_chain(e, "Mono", false, 0, 0);
    const auto stereo = si_engine_add_chain(e, "Stereo", true, 1, 0);
    const auto reference = si_engine_add_chain(e, "Pre-summed reference", true, 3, 2);
    require(si_engine_set_chain_output_bus(e, mono, bus)
            && si_engine_set_chain_output_bus(e, stereo, bus), "Route sources to AU bus");
    require(si_engine_scan_apple_aus_fast(e) > 0, "Discover Apple Audio Units");
    juce::String identifier;
    for (const auto& description : engine.core.plugins.descriptions())
        if (description.fileOrIdentifier.endsWith(",lpas,appl"))
            identifier = description.createIdentifierString();
    require(identifier.isNotEmpty(), "Discover Apple AULowpass");
    juce::String error;
    for (const auto id : {bus, reference})
        if (!engine.core.loadPlugin(id, 0, identifier.toRawUTF8(), error))
            throw std::runtime_error("Load AULowpass: " + error.toStdString());

    std::array<std::array<float, block>, 5> input{};
    std::array<std::array<float, block>, 4> output{};
    const float* in[]{input[0].data(), input[1].data(), input[2].data(), input[3].data(), input[4].data()};
    float* out[]{output[0].data(), output[1].data(), output[2].data(), output[3].data()};
    bool changed = false;
    for (int b = 0; b < 4; ++b)
    {
        for (int i = 0; i < block; ++i)
        {
            const auto high = i % 2 == 0 ? 0.25f : -0.25f;
            input[0][i] = high;
            input[1][i] = 0.125f;
            input[2][i] = -0.25f;
            input[3][i] = input[0][i] + input[1][i];
            input[4][i] = input[0][i] + input[2][i];
        }
        engine.core.processOfflineBlock(in, 5, out, 4, block);
        for (int c = 0; c < 2; ++c)
            for (int i = 0; i < block; ++i)
            {
                near(output[c][i], output[c + 2][i], "Bus AU matches pre-summed input through the same AU");
                changed |= std::abs(output[c][i] - input[3 + c][i]) > 0.01f;
            }
    }
    require(changed, "The real AU filtered the summed signal");
    SIChainMeter meter{};
    require(si_engine_poll_chain_meter(e, bus, &meter), "Read AU bus meters");
    near(meter.in_peak_l, 0.375f, "AU bus left input peak");
    near(meter.in_peak_r, 0.5f, "AU bus right input peak");
    for (auto& channel : output)
        for (auto& sample : channel)
            sample = std::abs(sample);
    near(meter.out_peak_l, *std::max_element(output[0].begin(), output[0].end()), "AU bus left output peak");
    near(meter.out_peak_r, *std::max_element(output[1].begin(), output[1].end()), "AU bus right output peak");
}

void appleAU()
{
    si::EngineCore core;
    require(core.plugins.scanAppleAUsFast() > 0, "No built-in Apple Audio Units discovered");
    const auto id = core.addChain("Apple AU", true, 0, 0);
    const auto descriptions = core.plugins.descriptions();
    juce::String error;
    bool loaded = false;
    for (const auto* subtype : {",lpas,appl", ",lmtr,appl", ",mrev,appl"})
        for (const auto& description : descriptions)
            if (!loaded && !description.isInstrument && description.fileOrIdentifier.endsWith(subtype))
                loaded = core.loadPlugin(id, 0, description.createIdentifierString().toRawUTF8(), error);
    for (const auto& description : descriptions)
        if (!loaded && !description.isInstrument && description.fileOrIdentifier.startsWith("AudioUnit:Effects/"))
            loaded = core.loadPlugin(id, 0, description.createIdentifierString().toRawUTF8(), error);
    if (!loaded)
        throw std::runtime_error("Could not instantiate an Apple AU effect: " + error.toStdString());

    SIPluginLoadDiagnostic completed{};
    require(core.loadDiagnostics.get(0, completed) && completed.request_id > 0
            && completed.chain_id == id && completed.slot_index == 0
            && completed.phase == SI_LOAD_PHASE_COMPLETED && completed.result == 0
            && juce::String(completed.format) == "AudioUnit" && completed.plugin_name[0] != '\0'
            && completed.on_main_thread && completed.error_message[0] == '\0',
            "Sync AudioUnit load records metadata and completion");
    require(completed.queue_ms >= 0 && completed.create_ms >= 0 && completed.prepare_ms >= 0
            && completed.publish_ms >= 0 && completed.editor_ms == 0
            && completed.total_ms >= completed.queue_ms + completed.create_ms
                                     + completed.prepare_ms + completed.publish_ms,
            "Load phase durations fit within elapsed time");

    require(!core.loadPlugin(id, 1, "unknown", error), "Reject unknown sync plugin");
    SIPluginLoadDiagnostic failed{};
    require(core.loadDiagnostics.get(0, failed) && failed.request_id > completed.request_id
            && failed.phase == SI_LOAD_PHASE_FAILED && failed.result == -1
            && juce::String(failed.plugin_identifier) == "unknown"
            && juce::String(failed.error_message) == "Unknown plugin identifier.",
            "Unknown sync plugin records a failure");

    require(core.copySlot(id, 0, id, 1, false) == 0
            && core.findSlot(id, 0)->pluginIdentifier == core.findSlot(id, 1)->pluginIdentifier
            && core.findSlot(id, 0)->instanceID != core.findSlot(id, 1)->instanceID, "Apple AU clone");
    Signal signal;
    bool audible = false;
    for (int b = 0; b < 4; ++b)
    {
        signal.sine(b * block);
        signal.process(core);
        for (int c = 0; c < 2; ++c)
            for (float sample : signal.outputs[c])
            {
                require(std::isfinite(sample), "Apple AU output must be finite");
                audible |= std::abs(sample) > 0.0001f;
            }
    }
    require(audible, "Apple AU returned silence for all four blocks");
    require(core.findChain(id)->latency() >= 0, "Apple AU latency cannot be negative");
    std::cout << "Apple Audio Unit: " << core.findSlot(id, 0)->name << '\n';
}

void asyncAppleAU()
{
    struct Completion
    {
        int calls = 0;
        bool onMainThread = false;
        int32_t chain = -1, slot = -1, result = -1;
        juce::String error;
    };
    Completion success, removed, unknown, cancelled, shutdown, mainThreadCheck;
    const auto callback = [](void* context, int32_t chain, int32_t slot, int32_t result, const char* error)
    {
        auto& completion = *static_cast<Completion*>(context);
        ++completion.calls;
        completion.onMainThread = juce::MessageManager::getInstance()->isThisTheMessageThread();
        completion.chain = chain;
        completion.slot = slot;
        completion.result = result;
        completion.error = juce::String::fromUTF8(error);
    };

    std::unique_ptr<SIEngine, decltype(&si_engine_destroy)> engine(si_engine_create(), si_engine_destroy);
    require(engine && si_engine_scan_apple_aus_fast(engine.get()) > 0, "Discover built-in Audio Units");
    juce::String identifier;
    for (const auto& description : engine->core.plugins.descriptions())
        if (description.fileOrIdentifier.endsWith(",lmtr,appl"))
            identifier = description.createIdentifierString();
    require(identifier.isNotEmpty(), "Discover Apple's AUPeakLimiter");

    const auto id = si_engine_add_chain(engine.get(), "Async Apple AU", true, 0, 0);
    const auto resizingId = si_engine_add_chain(engine.get(), "Resize during load", false, 0, 0);
    const auto removedId = si_engine_add_chain(engine.get(), "Removed during load", true, 0, 0);
    char syncError[512]{};
    require(si_engine_load_plugin(engine.get(), id, 2, identifier.toRawUTF8(), syncError, sizeof syncError) == 0,
            "Synchronous AudioUnit load on message thread completes");
    require(resizingId > 0 && engine->core.findChain(resizingId)->width == 1, "Start with a mono chain");
    require(si_engine_load_plugin_async(engine.get(), resizingId, 3, identifier.toRawUTF8(), callback, &mainThreadCheck)
            && mainThreadCheck.calls == 0, "Asynchronous AudioUnit load returns before creation");
    require(engine->core.routeChain(resizingId, true, 0, 0), "Change chain width before queued load runs");
    const auto mainThreadDeadline = juce::Time::getMillisecondCounterHiRes() + 10000.0;
    while (!mainThreadCheck.calls && juce::Time::getMillisecondCounterHiRes() < mainThreadDeadline)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
    SIPluginLoadDiagnostic mainThreadRecord{};
    require(mainThreadCheck.calls == 1 && mainThreadCheck.onMainThread && mainThreadCheck.result == 0
            && mainThreadCheck.chain == resizingId && mainThreadCheck.slot == 3
            && si_engine_get_load_diagnostic(engine.get(), 0, &mainThreadRecord)
            && mainThreadRecord.on_main_thread && mainThreadRecord.phase == SI_LOAD_PHASE_COMPLETED,
            "Asynchronous AudioUnit creation and completion run on message thread");
    const auto* resizedSlot = engine->core.findSlot(resizingId, 3);
    require(resizedSlot && resizedSlot->width == 2 && engine->core.findChain(resizingId)->width == 2
                && resizedSlot->processor->getMainBusNumInputChannels() == 2
                && resizedSlot->processor->getMainBusNumOutputChannels() == 2,
            "Async load uses the latest chain and processor layout");
    si_engine_clear_load_diagnostics(engine.get());
    require(!si_engine_load_plugin_async(engine.get(), id, 0, nullptr, callback, &success)
            && !si_engine_load_plugin_async(engine.get(), id, -1, identifier.toRawUTF8(), callback, &success)
            && !si_engine_load_plugin_async(engine.get(), id, 0, identifier.toRawUTF8(), nullptr, nullptr),
            "Reject invalid async load arguments");
    require(si_engine_load_plugin_async(engine.get(), id, 0, identifier.toRawUTF8(), callback, &success)
            && si_engine_load_plugin_async(engine.get(), removedId, 0, identifier.toRawUTF8(), callback, &removed)
            && si_engine_load_plugin_async(engine.get(), id, 1, "unknown", callback, &unknown),
            "Accept async load requests");
    require(success.calls == 0 && removed.calls == 0 && unknown.calls == 0, "Completion must be deferred");
    require(si_engine_remove_chain(engine.get(), removedId), "Remove chain while loading");

    const auto deadline = juce::Time::getMillisecondCounterHiRes() + 10000.0;
    while ((!success.calls || !removed.calls || !unknown.calls)
           && juce::Time::getMillisecondCounterHiRes() < deadline)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);

    require(success.calls == 1 && success.onMainThread && success.chain == id && success.slot == 0
            && success.result == 0 && success.error.isEmpty(), "AudioUnit success on the message thread");
    require(removed.calls == 1 && removed.onMainThread && removed.chain == removedId && removed.result == -1
            && removed.error == "Channel was removed while loading plugin.", "Removed chain completion");
    require(unknown.calls == 1 && unknown.onMainThread && unknown.chain == id && unknown.slot == 1
            && unknown.result == -1 && unknown.error == "Unknown plugin identifier.", "Unknown plugin completion");
    SISlotInfo info{};
    require(si_engine_get_slot_info(engine.get(), id, 0, &info) && info.occupied
            && identifier == juce::String(info.plugin_identifier), "Async AudioUnit occupies the requested slot");
    Signal signal;
    bool audible = false;
    for (int b = 0; b < 4; ++b)
    {
        signal.sine(b * block);
        signal.process(engine->core);
        for (const auto sample : signal.outputs[0])
        {
            require(std::isfinite(sample), "Async AudioUnit output must be finite");
            audible |= std::abs(sample) > 0.001f;
        }
    }
    require(audible, "Async AudioUnit must pass audio");
    require(!si_engine_cancel_plugin_load(engine.get(), id, 0), "Cannot cancel an idle slot");
    SIPluginLoadDiagnostic active{};
    require(si_engine_load_plugin_async(engine.get(), id, 0, identifier.toRawUTF8(), callback, &cancelled)
            && si_engine_get_slot_load_status(engine.get(), id, 0, &active)
            && active.request_id > 0 && active.phase >= SI_LOAD_PHASE_QUEUED
            && active.phase <= SI_LOAD_PHASE_PREPARING && active.total_ms >= 0,
            "Query a pending AudioUnit load");
    const auto previousInstance = si_engine_get_slot_instance_id(engine.get(), id, 0);
    require(si_engine_get_load_diagnostic_count(engine.get()) == 3, "Record all finished async loads");
    si_engine_clear_load_diagnostics(engine.get());
    require(si_engine_get_load_diagnostic_count(engine.get()) == 0
            && !si_engine_get_load_diagnostic(engine.get(), 0, &active)
            && si_engine_get_slot_load_status(engine.get(), id, 0, &active),
            "Clear history while preserving pending loads");

    require(si_engine_cancel_plugin_load(engine.get(), id, 0) && cancelled.calls == 0,
            "Accept cancellation and defer its callback");
    const auto cancelDeadline = juce::Time::getMillisecondCounterHiRes() + 10000.0;
    while (!cancelled.calls && juce::Time::getMillisecondCounterHiRes() < cancelDeadline)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
    require(cancelled.calls == 1 && cancelled.onMainThread && cancelled.chain == id && cancelled.slot == 0
            && cancelled.result == -2 && cancelled.error == "Plugin load cancelled."
            && previousInstance == si_engine_get_slot_instance_id(engine.get(), id, 0),
            "Cancelled AudioUnit preserves the slot and completes on the message thread");
    SIPluginLoadDiagnostic record{};
    require(!si_engine_get_slot_load_status(engine.get(), id, 0, &record)
            && si_engine_get_load_diagnostic(engine.get(), 0, &record)
            && record.request_id == active.request_id && record.phase == SI_LOAD_PHASE_CANCELLED
            && record.result == -2 && juce::String(record.error_message) == cancelled.error,
            "Cancellation moves the active request into history");

    require(si_engine_load_plugin_async(engine.get(), id, 1, identifier.toRawUTF8(), callback, &shutdown),
            "Accept AudioUnit load before shutdown");
    require(si_engine_load_plugin_async(engine.get(), id, 1, "unknown", callback, &shutdown),
            "Post a completion before shutdown");
    engine.reset();
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, false);
    require(shutdown.calls == 0, "Engine destruction suppresses pending completions");
}

#endif

void moveSlots()
{
    si::EngineCore core;
    const auto a = core.addChain("A", true, 0, 0);
    const auto b = core.addChain("B", true, 2, 2);
    juce::String error;
    require(core.injectPlugin(a, 0, std::make_unique<ArithmeticProcessor>(true), error), "Inject multiply");
    require(core.injectPlugin(a, 1, std::make_unique<ArithmeticProcessor>(false), error), "Inject offset");
    Signal signal;
    signal.inputs[0].fill(0.25f);
    signal.process(core);
    near(signal.outputs[0][0], 0.75f, "Original DSP order");
    require(core.moveSlot(a, 0, a, 1), "Swap within chain");
    signal.process(core);
    near(signal.outputs[0][0], 1.0f, "Reversed DSP order");
    auto* first = core.findSlot(a, 0);
    auto* second = core.findSlot(a, 1);
    require(core.moveSlot(a, 0, a, 2) && core.findSlot(a, 2) == first && !core.findSlot(a, 0), "Move to empty slot");
    require(core.moveSlot(a, 2, b, 0) && core.findSlot(b, 0) == first, "Move across chains");
    require(core.moveSlot(a, 1, b, 0) && core.findSlot(a, 1) == first && core.findSlot(b, 0) == second, "Swap across chains");
    require(core.moveSlot(a, 1, a, 1), "Same slot");
    require(!core.moveSlot(a, 0, a, 1) && !core.moveSlot(-1, 0, a, 0)
            && !core.moveSlot(a, 1, -1, 0) && !core.moveSlot(a, -1, b, 0)
            && !core.moveSlot(a, 1, b, SI_MAX_SLOTS_PER_CHAIN), "Invalid move arguments");
}

void linkedParameters()
{
    SIEngine engine;
    const auto first = si_engine_add_chain(&engine, "First", true, 0, 0);
    const auto second = si_engine_add_chain(&engine, "Second", true, 0, 0);
    const auto third = si_engine_add_chain(&engine, "Third", true, 0, 0);
    require(first > 0 && second > 0 && third > 0, "linked test chains");

    auto inject = [&](int32_t chain, int slot, juce::String identifier = {})
    {
        juce::String error;
        auto processor = std::make_unique<ParamProcessor>();
        auto* raw = processor.get();
        require(engine.core.injectPlugin(chain, slot, std::move(processor), error, {}, identifier), "linked test plugin");
        return raw;
    };
    auto* source = inject(first, 0);
    auto* peer = inject(second, 0);
    auto* unlinked = inject(third, 0);
    auto* otherSource = inject(first, 1, "plugin.one");
    auto* mismatch = inject(second, 1, "plugin.two");

    const int32_t linked[] = {first, second, first, -1};
    require(si_engine_set_linked_chains(&engine, linked, 4), "set linked chains");
    require(!si_engine_set_linked_chains(&engine, linked, -1), "reject negative count");
    source->parameter->setValueNotifyingHost(0.7f);
    otherSource->parameter->setValueNotifyingHost(0.8f);
    near(peer->parameter->get(), 0.0f, "peer is untouched until pump");
    si_engine_pump_link_events(&engine);
    near(peer->parameter->get(), 0.7f, "same-name peer updated");
    near(unlinked->parameter->get(), 0.0f, "unlinked chain untouched");
    near(mismatch->parameter->get(), 0.0f, "same-slot different identifier untouched");
    si_engine_pump_link_events(&engine);
    require(source->notifications == 1 && peer->notifications == 1, "no mirroring echo");

    peer->parameter->setValueNotifyingHost(0.4f);
    si_engine_pump_link_events(&engine);
    near(source->parameter->get(), 0.4f, "mirroring works in the reverse direction");

    source->parameter->setValueNotifyingHost(0.65f);
    require(si_engine_set_linked_chains(&engine, linked, 0), "clear linked chains");
    source->parameter->setValueNotifyingHost(0.6f);
    si_engine_pump_link_events(&engine);
    near(peer->parameter->get(), 0.4f, "unlinked peer stays unchanged");

    require(si_engine_set_linked_chains(&engine, linked, 4), "relink chains");
    require(si_engine_remove_chain(&engine, second), "remove linked chain");
    source->parameter->setValueNotifyingHost(0.9f);
    const int32_t remaining[] = {first, third};
    require(si_engine_set_linked_chains(&engine, remaining, 2), "link remaining chains");
    si_engine_pump_link_events(&engine);
    near(unlinked->parameter->get(), 0.0f, "removal deactivates queue for the remaining chain");
    source->parameter->setValueNotifyingHost(1.0f);
    si_engine_pump_link_events(&engine);
    near(unlinked->parameter->get(), 1.0f, "new group mirrors again");
}

void independentLinkGroups()
{
    SIEngine engine;
    const auto a = si_engine_add_chain(&engine, "A", true, 0, 0);
    const auto b = si_engine_add_chain(&engine, "B", true, 0, 0);
    const auto c = si_engine_add_chain(&engine, "C", true, 0, 0);
    const auto d = si_engine_add_chain(&engine, "D", true, 0, 0);
    constexpr int lastSlot = SI_MAX_SLOTS_PER_CHAIN - 1;
    static_assert(lastSlot == 15);
    auto inject = [&](int32_t chain)
    {
        juce::String error;
        auto processor = std::make_unique<ParamProcessor>();
        auto* raw = processor.get();
        require(engine.core.injectPlugin(chain, lastSlot, std::move(processor), error), "inject into slot 15");
        return raw->parameter;
    };
    auto* aParam = inject(a);
    auto* bParam = inject(b);
    auto* cParam = inject(c);
    auto* dParam = inject(d);
    SISlotInfo slot{};
    require(si_engine_get_slot_info(&engine, a, lastSlot, &slot) && slot.occupied, "slot 15 is occupied");
    require(!si_engine_get_slot_info(&engine, a, SI_MAX_SLOTS_PER_CHAIN, &slot), "reject slot 16");

    const int32_t ab[] = {a, b};
    const int32_t cd[] = {c, d};
    require(si_engine_set_link_group(&engine, 0, ab, 2, true), "configure group 0");
    require(si_engine_set_link_group(&engine, 1, cd, 2, true), "configure group 1");
    require(!si_engine_set_link_group(&engine, -1, ab, 2, true), "reject negative group index");
    require(!si_engine_set_link_group(&engine, SI_MAX_LINK_GROUPS, ab, 2, true), "reject out-of-range group index");
    require(!si_engine_set_link_group(&engine, 1, cd, -1, false), "reject negative group count");

    aParam->setValueNotifyingHost(0.2f);
    si_engine_pump_link_events(&engine);
    near(bParam->get(), 0.2f, "group 0 mirrors to B");
    near(cParam->get(), 0.0f, "group 0 does not change C");
    near(dParam->get(), 0.0f, "group 0 does not change D");
    cParam->setValueNotifyingHost(0.3f);
    si_engine_pump_link_events(&engine);
    near(dParam->get(), 0.3f, "group 1 mirrors to D");
    near(aParam->get(), 0.2f, "group 1 does not change A");
    near(bParam->get(), 0.2f, "group 1 does not change B");

    aParam->setValueNotifyingHost(0.4f);
    require(si_engine_set_link_group(&engine, 0, ab, 2, false), "disable group 0 parameter sync");
    aParam->setValueNotifyingHost(0.5f);
    cParam->setValueNotifyingHost(0.6f);
    si_engine_pump_link_events(&engine);
    near(bParam->get(), 0.2f, "disabled group discards queued and new events");
    near(dParam->get(), 0.6f, "group 1 still mirrors");

    for (uint32_t i = 0; i < si::ParamChangeQueue::capacity; ++i)
        cParam->setValueNotifyingHost(0.7f);
    cParam->setValueNotifyingHost(0.8f);
    si_engine_pump_link_events(&engine);
    near(dParam->get(), 0.8f, "overflow resync reaches group 1 peer");
    near(aParam->get(), 0.5f, "overflow resync leaves A untouched");
    near(bParam->get(), 0.2f, "overflow resync leaves B untouched");

    require(si_engine_set_linked_chains(&engine, ab, 2), "compatibility API re-enables group 0");
    aParam->setValueNotifyingHost(0.1f);
    si_engine_pump_link_events(&engine);
    near(bParam->get(), 0.1f, "compatibility API restores group 0 mirroring");

    const int32_t bcd[] = {b, c, d};
    require(si_engine_set_link_group(&engine, 1, bcd, 3, true), "move B from group 0 to group 1");
    aParam->setValueNotifyingHost(0.4f);
    si_engine_pump_link_events(&engine);
    near(bParam->get(), 0.1f, "A no longer mirrors to B after group 0 shrinks");
    bParam->setValueNotifyingHost(0.9f);
    si_engine_pump_link_events(&engine);
    near(cParam->get(), 0.9f, "B mirrors to C in its new group");
    near(dParam->get(), 0.9f, "B mirrors to D in its new group");
    near(aParam->get(), 0.4f, "B no longer mirrors to A");
}

void bridge()
{
    const std::unique_ptr<SIEngine, decltype(&si_engine_destroy)> engine(si_engine_create(), si_engine_destroy);
    require(engine != nullptr, "C ABI could not create engine");
    SIAudioStatus status{};
    require(si_engine_get_audio_status(engine.get(), &status) && !status.is_running, "Engine opened hardware on creation");
    const auto id = si_engine_add_chain(engine.get(), "ABI", true, 0, 0);
    SISlotInfo slot{};
    require(!si_engine_move_slot(nullptr, id, 0, id, 0)
            && !si_engine_move_slot(engine.get(), id, 0, id, 0)
            && !si_engine_move_slot(engine.get(), -1, 0, id, 0)
            && !si_engine_move_slot(engine.get(), id, -1, id, 0), "Invalid C ABI moves");
    require(id > 0 && si_engine_get_slot_info(engine.get(), id, 0, &slot) && !slot.occupied, "Empty C ABI slot");
    char error[8]{};
    require(si_engine_load_plugin(engine.get(), id, 0, "unknown", error, sizeof(error)) != 0
            && error[0] != '\0' && error[sizeof(error) - 1] == '\0', "C ABI plugin error");
    require(si_engine_remove_chain(engine.get(), id) && !si_engine_remove_chain(engine.get(), id), "C ABI chain removal");
}
void offlinePrepDevice()
{
    const std::unique_ptr<SIEngine, decltype(&si_engine_destroy)> engine(si_engine_create(), si_engine_destroy);
    require(engine != nullptr, "Offline Prep engine");
    SIAudioDeviceCapabilities caps{};
    require(si_engine_get_device_capabilities(engine.get(), "", "", &caps), "Offline Prep capabilities");
    const double rates[] = {44100.0, 48000.0, 88200.0, 96000.0, 176400.0, 192000.0};
    const int sizes[] = {32, 64, 128, 256, 512, 1024};
    require(caps.sample_rate_count == std::size(rates)
                && std::equal(std::begin(rates), std::end(rates), caps.sample_rates),
            "Offline Prep sample rates");
    require(caps.buffer_size_count == std::size(sizes)
                && std::equal(std::begin(sizes), std::end(sizes), caps.buffer_sizes),
            "Offline Prep buffer sizes");
    require(engine->core.selectDevice("", "", 96000.0, 128), "Select Offline Prep");
    require(engine->core.selectDevice("", "", 0.0, 0), "Retain Offline Prep rate and buffer");
    SIAudioStatus status{};
    require(si_engine_get_audio_status(engine.get(), &status)
                && !status.is_running && !status.device_disconnected
                && status.sample_rate == 96000.0 && status.buffer_size == 128,
            "Offline Prep audio status");
}

void deviceCapabilities()
{
    const std::unique_ptr<SIEngine, decltype(&si_engine_destroy)> engine(si_engine_create(), si_engine_destroy);
    require(engine != nullptr, "Device capability engine");
    SIAudioDeviceCapabilities caps{};
    require(!si_engine_get_device_capabilities(nullptr, nullptr, nullptr, &caps)
            && !si_engine_get_device_capabilities(engine.get(), nullptr, nullptr, nullptr)
            && !si_engine_get_device_capabilities(engine.get(), "invalid StageInsert input", nullptr, &caps)
            && !si_engine_get_device_capabilities(engine.get(), nullptr, "invalid StageInsert output", &caps),
            "Invalid capability arguments");
#if defined(_WIN32)
    if (si_engine_get_device_count(engine.get()) == 0)
    {
        require(!si_engine_get_device_capabilities(engine.get(), nullptr, nullptr, &caps)
                    && !si_engine_start_default_device(engine.get()),
                "No default device on a headless runner");
        return;
    }
#endif
    require(si_engine_get_device_capabilities(engine.get(), nullptr, nullptr, &caps), "Default device capabilities");
    require(caps.sample_rate_count > 0 && caps.sample_rate_count <= 16, "Sample rate count");
    require(caps.buffer_size_count > 0 && caps.buffer_size_count <= 16, "Buffer size count");
    require(!engine->core.selectDevice(nullptr, nullptr, -1.0, caps.buffer_sizes[0]), "Reject negative device sample rate");
    require(!engine->core.selectDevice(nullptr, nullptr, caps.sample_rates[0], -1), "Reject negative device buffer size");
    require(!engine->core.selectDevice(nullptr, nullptr, caps.sample_rates[0], si::maxBlockSize + 1),
            "Reject device buffer size above engine capacity");
    for (int i = 0; i < caps.sample_rate_count; ++i)
        require(std::isfinite(caps.sample_rates[i]) && caps.sample_rates[i] > 0
                && (i == 0 || caps.sample_rates[i - 1] < caps.sample_rates[i]), "Sorted positive sample rates");
    for (int i = 0; i < caps.buffer_size_count; ++i)
        require(caps.buffer_sizes[i] > 0 && caps.buffer_sizes[i] <= si::maxBlockSize
                && (i == 0 || caps.buffer_sizes[i - 1] < caps.buffer_sizes[i]), "Sorted supported buffer sizes");
    SIAudioStatus status{};
    require(si_engine_get_audio_status(engine.get(), &status) && !status.is_running, "Capability query started audio");
}

class IsolatedPluginData
{
public:
    explicit IsolatedPluginData(bool useFileAsDataPath = false)
    {
        previous = juce::SystemStats::getEnvironmentVariable("STAGEINSERT_DATA_DIR", {});
        require(directory.createDirectory().wasOk(), "Create test plugin data directory");
        const auto dataPath = useFileAsDataPath ? directory.getChildFile("regular-file") : directory;
        if ((useFileAsDataPath && dataPath.create().failed())
            || !setDataPath(dataPath.getFullPathName()))
        {
            directory.deleteRecursively();
            throw std::runtime_error("Set test plugin data directory");
        }
    }

    ~IsolatedPluginData()
    {
        setDataPath(previous);
        directory.deleteRecursively();
    }

    const juce::File directory = juce::File::createTempFile("stageinsert-plugin-data");

private:
    static bool setDataPath(const juce::String& path)
    {
#if defined(_WIN32)
        return SetEnvironmentVariableW(L"STAGEINSERT_DATA_DIR", path.isEmpty() ? nullptr : path.toWideCharPointer()) != 0;
#else
        if (path.isEmpty()) return unsetenv("STAGEINSERT_DATA_DIR") == 0;
        return setenv("STAGEINSERT_DATA_DIR", path.toRawUTF8(), 1) == 0;
#endif
    }

    juce::String previous;
};

void scannerCacheSaveFailure()
{
    const IsolatedPluginData data(true);
    si::PluginHost host;
    require(host.scan(false, false) == -1, "A no-format scan must report cache save failure");
}

void scannerManifestAndBlacklist()
{
    const IsolatedPluginData data;
    const auto path = data.directory.getChildFile("scan.tsv");
    const auto filename = path.getFullPathName();
    const auto manifest = [&](SIEngine* engine, bool includeCached)
    {
        const auto count = si_engine_write_scan_manifest(engine, true, true, includeCached, filename.toRawUTF8());
        auto lines = juce::StringArray::fromLines(path.loadFileAsString());
        lines.removeEmptyStrings();
        require(count >= 0 && count == lines.size(), "Manifest entry count");
        for (const auto& line : lines)
        {
            const auto tab = line.indexOfChar('\t');
            const auto format = line.substring(0, tab);
            require(tab > 0 && tab < line.length() - 1 && (format == "AudioUnit" || format == "VST3"),
                    "Manifest format and identifier");
        }
        return lines;
    };

    using Engine = std::unique_ptr<SIEngine, decltype(&si_engine_destroy)>;
    Engine engine(si_engine_create(), si_engine_destroy);
    require(engine != nullptr && si_engine_get_blacklist_count(engine.get()) == 0, "Empty test blacklist");
    require(si_engine_write_scan_manifest(engine.get(), true, true, true, nullptr) == -1
            && si_engine_scan_single_plugin(engine.get(), "unknown", "test") == -1
            && si_engine_scan_single_plugin(engine.get(), "AudioUnit", nullptr) == -1, "Invalid scanner arguments");
    const auto initial = manifest(engine.get(), false);
#if JUCE_PLUGINHOST_AU
    const auto installedAU = std::find_if(initial.begin(), initial.end(), [](const auto& entry) {
        return entry.startsWith("AudioUnit\t");
    });
    require(installedAU != initial.end(), "Expected an installed Apple Audio Unit");
    const auto line = *installedAU;
#else
    const auto line = initial.isEmpty()
        ? juce::String("VST3\t") + data.directory.getChildFile("Example.vst3").getFullPathName()
        : initial[0];
#endif
    const auto format = line.upToFirstOccurrenceOf("\t", false, false);
    const auto candidate = line.fromFirstOccurrenceOf("\t", false, false);
    for (int i = 0; i < 2; ++i)
        require(si_engine_blacklist_plugin(engine.get(), format.toRawUTF8(), candidate.toRawUTF8()), "Blacklist add");
    require(si_engine_get_blacklist_count(engine.get()) == 1, "Deduplicated blacklist");
    const auto persisted = data.directory.getChildFile("plugin_blacklist.txt").loadFileAsString();
    require(persisted == line + "\n", "UTF-8 blacklist entry");

    engine.reset(si_engine_create());
    require(engine != nullptr && si_engine_get_blacklist_count(engine.get()) == 1, "Persisted blacklist count");
    auto filtered = initial;
    filtered.removeString(line);
    require(manifest(engine.get(), true) == filtered && manifest(engine.get(), false) == filtered,
            "Manifest skips blacklisted candidate");
    require(si_engine_clear_plugin_blacklist(engine.get()) && si_engine_get_blacklist_count(engine.get()) == 0
            && manifest(engine.get(), true) == initial, "Cleared blacklist");

    juce::KnownPluginList cache;
    juce::PluginDescription description;
    description.name = "StageInsert test";
    description.pluginFormatName = format;
    description.fileOrIdentifier = candidate;
    cache.addType(description);
    const auto cacheFile = data.directory.getChildFile("known_plugins.xml");
#if JUCE_PLUGINHOST_AU
    const juce::String deletedAU = "AudioUnit:Effects/aufx,dead,beef";
    description.fileOrIdentifier = deletedAU;
    cache.addType(description);
    const auto deletedVST3 = data.directory.getChildFile("Deleted.vst3").getFullPathName();
    description.pluginFormatName = "VST3";
    description.fileOrIdentifier = deletedVST3;
    cache.addType(description);
    require(cache.createXml()->writeTo(cacheFile), "Write isolated plugin cache");
    require(si_engine_write_scan_manifest(engine.get(), true, false, false, filename.toRawUTF8()) >= 0,
            "Write AU-only Scan New manifest");
    const auto prunedXml = juce::XmlDocument::parse(cacheFile);
    require(prunedXml && prunedXml->hasTagName("KNOWNPLUGINS"), "Parse pruned plugin cache");
    juce::KnownPluginList pruned;
    pruned.recreateFromXml(*prunedXml);
    require(pruned.getNumTypes() == 2 && pruned.getTypeForFile(candidate) != nullptr
            && pruned.getTypeForFile(deletedVST3) != nullptr && pruned.getTypeForFile(deletedAU) == nullptr,
            "Scan New retains installed AU and inactive VST3 entries and removes the missing AU");
    require(si_engine_get_plugin_count(engine.get()) == 0 && manifest(engine.get(), false) == filtered
            && manifest(engine.get(), true) == initial, "Manifest filters persisted cache only when requested");
    require(si_engine_load_cached_plugins(engine.get()) == 1, "Load isolated plugin cache");
    constexpr int cachedCount = 2;
#else
    const auto prunedXml = cache.createXml();
    constexpr int cachedCount = 1;
    require(prunedXml->writeTo(cacheFile) && si_engine_load_cached_plugins(engine.get()) == cachedCount,
            "Load isolated plugin cache");
#endif
    require(si_engine_write_scan_manifest(engine.get(), false, false, false, filename.toRawUTF8()) == 0
            && path.existsAsFile() && path.getSize() == 0, "Valid empty manifest");
    require(cacheFile.deleteFile() && si_engine_load_cached_plugins(engine.get()) == 0,
            "Missing cache file clears previously loaded plugins");
    require(prunedXml->writeTo(cacheFile) && si_engine_load_cached_plugins(engine.get()) == cachedCount,
            "Restore nonempty cache before clearing");
    require(si_engine_clear_plugin_cache(engine.get()) && si_engine_get_plugin_count(engine.get()) == 0,
            "Clear the plugin cache in memory");
    const auto emptyXml = juce::XmlDocument::parse(cacheFile);
    require(emptyXml && emptyXml->hasTagName("KNOWNPLUGINS") && emptyXml->getNumChildElements() == 0,
            "Clear writes a valid empty cache file");
    engine.reset(si_engine_create());
    require(engine != nullptr && si_engine_load_cached_plugins(engine.get()) == 0,
            "New engine loads the empty plugin cache");
}

}

int main()
{
    juce::ScopedJuceInitialiser_GUI gui;
    int failures = 0;
    const auto test = [&](const char* name, auto run)
    {
        try
        {
            run();
            std::cout << "PASS " << name << '\n';
        }
        catch (const std::exception& error)
        {
            ++failures;
            std::cerr << "FAIL " << name << ": " << error.what() << '\n';
        }
    };

    test("High latency active power on", [] { highLatencyPowerOn(false); });
    test("High latency bypassed power on", [] { highLatencyPowerOn(true); });
    test("80,000-sample PDC wet", [] { checkLongPdcImpulse(80'000, 80'000, 1.0f, false, false); });
    test("80,000-sample PDC half wet", [] { checkLongPdcImpulse(80'000, 80'000, 0.5f, false, false); });
    test("80,000-sample PDC slot bypass", [] { checkLongPdcImpulse(80'000, 80'000, 1.0f, true, false); });
    test("80,000-sample PDC chain bypass", [] { checkLongPdcImpulse(80'000, 80'000, 1.0f, false, true); });
    test("Over-limit PDC slot bypass", [] { checkLongPdcImpulse(300'000, 262'143, 1.0f, true, false); });
    test("Over-limit PDC chain bypass", [] { checkLongPdcImpulse(300'000, 262'143, 1.0f, false, true); });
    test("Chain partial mix power fade", [] { chainDelayPowerFade(false); });
    test("Chain bypass power fade", [] { chainDelayPowerFade(true); });
    test("PDC alignment", pdcAlignment);
    test("Slot power off", slotPowerOff);
    test("Slot state round trip", slotStateRoundTrip);
    test("Peak hold", peakHold);
    test("Slot identity and transactional copies", copyOperations);
    test("Editor geometry", editorGeometry);
    test("Multi-bus buffers", multiBus);
    test("Move slots", moveSlots);
    test("Trim and polarity", trimAndPolarity);
    test("Slot true bypass", [] { trueBypass(false); });
    test("Chain true bypass", [] { trueBypass(true); });
    test("Output safety", sanitize);
    test("Routing and summing", routing);
    test("Unassigned mono insert routing", [] { unassignedInsertRouting(false); });
    test("Unassigned stereo insert routing", [] { unassignedInsertRouting(true); });
    test("Unassigned mono bus routing", [] { unassignedBusRouting(false); });
    test("Unassigned stereo bus routing", [] { unassignedBusRouting(true); });
    test("Unassigned routing validation", unassignedRoutingValidation);
    test("Summing bus routing", summingBusRouting);
    test("Summing bus controls", summingBusControls);
    test("Master metering", masterMetering);
    test("PFL routing", pflRouting);
    test("PFL fades and trim", pflFadesAndTrim);
#if JUCE_PLUGINHOST_AU
    test("Summing bus Apple Audio Unit", summingBusAppleAU);
    test("Apple Audio Unit", appleAU);
    test("Async Apple Audio Unit", asyncAppleAU);
#endif
    test("C ABI", bridge);
    test("Linked plugin parameters", linkedParameters);
    test("Independent channel link groups", independentLinkGroups);
    test("Device capabilities", deviceCapabilities);
    test("Offline Prep device", offlinePrepDevice);
    test("Scanner manifest and blacklist", scannerManifestAndBlacklist);
    test("Scanner cache save failure", scannerCacheSaveFailure);
    return failures == 0 ? 0 : 1;
}
