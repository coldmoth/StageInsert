#pragma once

#include <juce_audio_devices/juce_audio_devices.h>
#include <atomic>
#include <functional>
#include <mutex>

namespace si
{
struct DesiredAudioSnapshot
{
    bool hasDesired = false;
    juce::String inputName, outputName;
    double sampleRate = 0.0;
    int blockSize = 0;
    bool disconnected = false;
};

using DesiredAudioConfig = DesiredAudioSnapshot;

class CoreAudioMonitor final : private juce::AudioIODeviceType::Listener, private juce::Timer
{
public:
    using Handler = std::function<bool(bool)>;
    CoreAudioMonitor(juce::AudioIODeviceType&, Handler, std::function<bool()> isAlive);
    ~CoreAudioMonitor() override;
    void stopMonitoring();
    void setDesired(const juce::String&, const juce::String&, double, int);
    void clearDesired();
    void clearError() noexcept { error.store(false, std::memory_order_relaxed); }
    void notifyError() noexcept { error.store(true, std::memory_order_relaxed); }
    static bool available(const DesiredAudioSnapshot&, const juce::StringArray&, const juce::StringArray&);
    DesiredAudioSnapshot desiredSnapshot() const;
    bool isDisconnected() const;
    static bool stepReconnectBackoff(int& retries, int& cooldownTicks) noexcept;

private:
    void audioDeviceListChanged() override { changed.store(true, std::memory_order_relaxed); }
    void timerCallback() override;
    mutable std::mutex desiredMutex;
    DesiredAudioSnapshot desired;
    juce::AudioIODeviceType& type;
    Handler handler;
    std::function<bool()> isAlive;
    std::atomic<bool> changed{true}, error{false};
    bool previouslyAvailable = false;
    int retries = 0, cooldownTicks = 0;
    bool listening = true;
};
}
