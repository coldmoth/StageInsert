#pragma once

#include <StageInsertEngine.h>
#include <juce_audio_processors/juce_audio_processors.h>
#include <array>
#include <atomic>
#include <memory>

namespace si
{
constexpr int maxBlockSize = 4096;
using Scratch = std::array<std::array<float, maxBlockSize>, 2>;

struct Slot
{
    Slot(std::unique_ptr<juce::AudioProcessor>, juce::String format, int channels, double rate, int blockSize);
    ~Slot();
    void prepare(double rate, int blockSize);
    void process(Scratch&, int channels, int samples);
    int currentLatency() const noexcept;
    void closeEditor();

    std::unique_ptr<juce::AudioProcessor> processor;
    std::unique_ptr<juce::AudioProcessorEditor> editor;
    const juce::String name, format;
    const int width;
    const bool hasEditor;
    int latency = 0;
    std::atomic<bool> bypassed{false};

private:
    Scratch wet{};
    std::array<float*, 2> wetChannels{wet[0].data(), wet[1].data()};
    juce::AudioBuffer<float> buffer;
    juce::MidiBuffer midi;
    juce::SmoothedValue<float> mix{1.0f};
    bool prepared = false;
};

struct ChainState
{
    explicit ChainState(double rate);
    void prepare(double rate);

    std::atomic<float> trim{1.0f}, polarity{1.0f}, wetDry{1.0f};
    std::atomic<bool> muted{false}, bypassed{false};
    std::array<std::atomic<float>, 2> inPeak{}, outPeak{};
    std::atomic<bool> inClip{false}, outClip{false};

    Scratch dry{}, wet{};
    juce::SmoothedValue<float> trimRamp{1.0f}, polarityRamp{1.0f}, muteRamp{1.0f};
    juce::SmoothedValue<float> wetDryRamp{1.0f}, bypassRamp{1.0f};
};

struct Chain
{
    int32_t id;
    int input, output, width;
    juce::String name;
    std::shared_ptr<ChainState> state;
    std::array<std::shared_ptr<Slot>, SI_MAX_SLOTS_PER_CHAIN> slots{};

    int latency() const;
    void process(const float* const*, int, float* const*, int, int offset, int samples, bool globalBypass) const;
};

float sanitize(float sample) noexcept;
}
