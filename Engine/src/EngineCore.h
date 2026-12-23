#pragma once

#include "AudioGraph.h"
#include "PluginHost.h"
#include <juce_audio_devices/juce_audio_devices.h>

namespace si
{
class EngineCore final : private juce::AudioIODeviceCallback
{
public:
    EngineCore();
    ~EngineCore() override;

    juce::StringArray deviceNames();
    bool deviceInfo(int index, SIAudioDeviceInfo&);
    bool deviceCapabilities(const char* input, const char* output, SIAudioDeviceCapabilities&);
    bool selectDevice(const char* input, const char* output, double rate, int blockSize);
    void audioStatus(SIAudioStatus&) const;
    void resetDropouts() { dropouts.store(0, std::memory_order_relaxed); }

    int32_t addChain(const char* name, bool stereo, int input, int output);
    bool removeChain(int32_t id);
    bool routeChain(int32_t id, bool stereo, int input, int output);
    bool nameChain(int32_t id, const char* name);
    const Chain* findChain(int32_t id) const;
    Slot* findSlot(int32_t id, int index) const;
    bool unloadPlugin(int32_t id, int index);
    bool loadPlugin(int32_t id, int index, const char* identifier, juce::String& error);
    bool injectPlugin(int32_t id, int index, std::unique_ptr<juce::AudioProcessor>,
                      juce::String& error, juce::String format = {});
    // Offline tests supply separate input and output buffers with no running device.
    void processOfflineBlock(const float* const*, int inputCount, float* const*, int outputCount, int samples);
    float toMilliseconds(int samples) const;

    AudioGraph graph;
    PluginHost plugins;

private:
    void audioDeviceIOCallbackWithContext(const float* const*, int, float* const*, int, int,
                                          const juce::AudioIODeviceCallbackContext&) override;
    void audioDeviceAboutToStart(juce::AudioIODevice*) override;
    void audioDeviceStopped() override;
    void closeDevice();
    bool resolveDeviceNames(const char* input, const char* output, juce::String& in, juce::String& out);
    bool openDevice(const juce::String& input, const juce::String& output, double rate, int blockSize);

    std::unique_ptr<juce::AudioIODeviceType> deviceType;
    std::unique_ptr<juce::AudioIODevice> device;
    juce::String inputName, outputName;
    double sampleRate = 48000.0;
    int blockSize = maxBlockSize;
    std::atomic<bool> playing{false};
    std::atomic<float> cpuLoad{0.0f};
    std::atomic<uint64_t> dropouts{0};
    int64_t nextId = 1;
};

template <size_t Size>
void copyString(char (&destination)[Size], const juce::String& value)
{
    value.copyToUTF8(destination, Size);
}
}
