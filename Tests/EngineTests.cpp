#include "EngineCore.h"
#include <cmath>
#include <cstdlib>
#include <optional>
#include <string>
#include <iostream>
#include <limits>
#include <stdexcept>

namespace
{
constexpr int block = 256;
constexpr double rate = 48000.0;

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

class GainProcessor final : public juce::AudioProcessor
{
public:
    GainProcessor()
        : AudioProcessor(BusesProperties().withInput("Input", juce::AudioChannelSet::stereo(), true)
                                           .withOutput("Output", juce::AudioChannelSet::stereo(), true))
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
    near(out[2], 4.0f, "Positive clamp");
    near(out[3], -4.0f, "Negative clamp");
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

void bridge()
{
    const std::unique_ptr<SIEngine, decltype(&si_engine_destroy)> engine(si_engine_create(), si_engine_destroy);
    require(engine != nullptr, "C ABI could not create engine");
    SIAudioStatus status{};
    require(si_engine_get_audio_status(engine.get(), &status) && !status.is_running, "Engine opened hardware on creation");
    const auto id = si_engine_add_chain(engine.get(), "ABI", true, 0, 0);
    SISlotInfo slot{};
    require(id > 0 && si_engine_get_slot_info(engine.get(), id, 0, &slot) && !slot.occupied, "Empty C ABI slot");
    char error[8]{};
    require(si_engine_load_plugin(engine.get(), id, 0, "unknown", error, sizeof(error)) != 0
            && error[0] != '\0' && error[sizeof(error) - 1] == '\0', "C ABI plugin error");
    require(si_engine_remove_chain(engine.get(), id) && !si_engine_remove_chain(engine.get(), id), "C ABI chain removal");
}
void deviceCapabilities()
{
    const std::unique_ptr<SIEngine, decltype(&si_engine_destroy)> engine(si_engine_create(), si_engine_destroy);
    require(engine != nullptr, "Device capability engine");
    SIAudioDeviceCapabilities caps{};
    require(!si_engine_get_device_capabilities(nullptr, nullptr, nullptr, &caps)
            && !si_engine_get_device_capabilities(engine.get(), nullptr, nullptr, nullptr)
            && !si_engine_get_device_capabilities(engine.get(), "", "", &caps)
            && !si_engine_get_device_capabilities(engine.get(), "invalid StageInsert input", nullptr, &caps)
            && !si_engine_get_device_capabilities(engine.get(), nullptr, "invalid StageInsert output", &caps),
            "Invalid capability arguments");
    require(si_engine_get_device_capabilities(engine.get(), nullptr, nullptr, &caps), "Default device capabilities");
    require(caps.sample_rate_count > 0 && caps.sample_rate_count <= 16, "Sample rate count");
    require(caps.buffer_size_count > 0 && caps.buffer_size_count <= 16, "Buffer size count");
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
    IsolatedPluginData()
    {
        if (const char* value = std::getenv("STAGEINSERT_DATA_DIR"))
            previous = value;
        require(directory.createDirectory().wasOk(), "Create test plugin data directory");
        if (setenv("STAGEINSERT_DATA_DIR", directory.getFullPathName().toRawUTF8(), 1) != 0)
        {
            directory.deleteRecursively();
            throw std::runtime_error("Set test plugin data directory");
        }
    }

    ~IsolatedPluginData()
    {
        if (previous)
            setenv("STAGEINSERT_DATA_DIR", previous->c_str(), 1);
        else
            unsetenv("STAGEINSERT_DATA_DIR");
        directory.deleteRecursively();
    }

    const juce::File directory = juce::File::createTempFile("stageinsert-plugin-data");

private:
    std::optional<std::string> previous;
};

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
    require(!initial.isEmpty(), "Expected an installed Apple Audio Unit");
    const auto line = initial[0];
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
    require(cache.createXml()->writeTo(data.directory.getChildFile("known_plugins.xml")), "Write isolated plugin cache");
    require(si_engine_get_plugin_count(engine.get()) == 0 && manifest(engine.get(), false) == filtered
            && manifest(engine.get(), true) == initial, "Manifest filters persisted cache only when requested");
    require(si_engine_load_cached_plugins(engine.get()) == 1, "Load isolated plugin cache");
    require(si_engine_write_scan_manifest(engine.get(), false, false, false, filename.toRawUTF8()) == 0
            && path.existsAsFile() && path.getSize() == 0, "Valid empty manifest");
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

    test("Trim and polarity", trimAndPolarity);
    test("Slot true bypass", [] { trueBypass(false); });
    test("Chain true bypass", [] { trueBypass(true); });
    test("Output safety", sanitize);
    test("Routing and summing", routing);
    test("Apple Audio Unit", appleAU);
    test("C ABI", bridge);
    test("Device capabilities", deviceCapabilities);
    test("Scanner manifest and blacklist", scannerManifestAndBlacklist);
    return failures == 0 ? 0 : 1;
}
