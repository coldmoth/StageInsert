#include "CoreAudioMonitor.h"

namespace si
{
CoreAudioMonitor::CoreAudioMonitor(juce::AudioIODeviceType& deviceType, Handler callback, std::function<bool()> alive)
    : type(deviceType), handler(std::move(callback)), isAlive(std::move(alive))
{
    type.addListener(this);
    startTimer(500);
}

CoreAudioMonitor::~CoreAudioMonitor()
{
    stopMonitoring();
}

void CoreAudioMonitor::stopMonitoring()
{
    stopTimer();
    if (listening)
    {
        type.removeListener(this);
        listening = false;
    }
}

void CoreAudioMonitor::setDesired(const juce::String& input, const juce::String& output, double rate, int size)
{
    std::lock_guard lock(desiredMutex);
    desired.inputName = input;
    desired.outputName = output;
    desired.sampleRate = rate;
    desired.blockSize = size;
    desired.hasDesired = true;
    desired.disconnected = false;
    error.store(false, std::memory_order_relaxed);
    previouslyAvailable = true;
    retries = cooldownTicks = 0;
}

void CoreAudioMonitor::clearDesired()
{
    std::lock_guard lock(desiredMutex);
    desired = {};
    clearError();
    previouslyAvailable = false;
    retries = cooldownTicks = 0;
}

DesiredAudioSnapshot CoreAudioMonitor::desiredSnapshot() const
{
    std::lock_guard lock(desiredMutex);
    return desired;
}

bool CoreAudioMonitor::isDisconnected() const
{
    std::lock_guard lock(desiredMutex);
    return desired.disconnected;
}

bool CoreAudioMonitor::available(const DesiredAudioSnapshot& config, const juce::StringArray& inputs,
                                 const juce::StringArray& outputs)
{
    return config.hasDesired && (config.inputName.isEmpty() || inputs.contains(config.inputName))
        && (config.outputName.isEmpty() || outputs.contains(config.outputName));
}

bool CoreAudioMonitor::stepReconnectBackoff(int& retries, int& cooldownTicks) noexcept
{
    if (retries >= 6 && cooldownTicks > 0) { --cooldownTicks; return false; }
    if (retries < 6) ++retries;
    if (retries >= 6) cooldownTicks = 5;
    return true;
}

void CoreAudioMonitor::timerCallback()
{
    const auto snapshot = desiredSnapshot();
    if (!snapshot.hasDesired) return;
    const bool listChanged = changed.exchange(false, std::memory_order_relaxed);
    const bool failed = error.exchange(false, std::memory_order_relaxed);
    const bool present = available(snapshot, type.getDeviceNames(true), type.getDeviceNames(false));
    const bool lost = !present || failed || (!snapshot.disconnected && !isAlive());
    bool notifyLost = false, retry = false;
    {
        std::lock_guard lock(desiredMutex);
        if (!desired.hasDesired) return;
        if (listChanged || (present && !previouslyAvailable)) retries = cooldownTicks = 0;
        previouslyAvailable = present;
        if (lost) {
            notifyLost = !desired.disconnected;
            desired.disconnected = true;
        }
        if (present && desired.disconnected) {
            retry = stepReconnectBackoff(retries, cooldownTicks);
        }
    }
    if (notifyLost) handler(false);
    if (retry && handler(true)) {
        std::lock_guard lock(desiredMutex);
        desired.disconnected = false;
        error.store(false, std::memory_order_relaxed);
        retries = cooldownTicks = 0;
    }
}
}
