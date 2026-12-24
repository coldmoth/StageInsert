#pragma once

#include "AudioGraph.h"
#include "CoreAudioMonitor.h"
#include <array>
#include <chrono>
#include <condition_variable>
#include <deque>
#include <map>
#include <mutex>
#include <thread>
#include <utility>
#include "PluginHost.h"
#include "PluginLoadDiagnostics.h"
#include <juce_audio_devices/juce_audio_devices.h>

namespace si
{
class EngineCore final : private juce::AudioIODeviceCallback
{
public:
    EngineCore();
    ~EngineCore() override;

    juce::StringArray deviceNames();
    bool moveSlot(int32_t fromId, int fromIndex, int32_t toId, int toIndex);
    bool deviceInfo(int index, SIAudioDeviceInfo&);
    bool deviceCapabilities(const char* input, const char* output, SIAudioDeviceCapabilities&);
    bool selectDevice(const char* input, const char* output, double rate, int blockSize);
    void audioStatus(SIAudioStatus&) const;
    void resetDropouts() { dropouts.store(0, std::memory_order_relaxed); }
    void resetPeakCpu() { peakCpuResetRequested.store(true, std::memory_order_relaxed); peakCpuLoad.store(0.0f, std::memory_order_relaxed); }
    void resetSafetyClamps() { graph.safetyClampCount.store(0, std::memory_order_relaxed); }
    void setMulticoreEnabled(bool enabled) { multicoreEnabled.store(enabled, std::memory_order_relaxed); }
    bool getMulticoreEnabled() const { return multicoreEnabled.load(std::memory_order_relaxed); }

    int32_t addChain(const char* name, bool stereo, int input, int output);
    int32_t addBus(const char* name, bool stereo, int output);
    bool setChainOutputBus(int32_t chainId, int32_t busId);
    bool setPflBus(int32_t outputChannel, float trimDb);
    bool setChainPfl(int32_t chainId, bool enabled);
    void clearAllPfl();
    bool removeChain(int32_t id);
    bool setLinkGroup(int32_t groupIndex, const int32_t* chainIds, int32_t count, bool syncPluginParams);
    bool setLinkedChains(const int32_t* chainIds, int32_t count);
    void pumpLinkEvents();
    bool routeChain(int32_t id, bool stereo, int input, int output);
    bool nameChain(int32_t id, const char* name);
    const Chain* findChain(int32_t id) const;
    Slot* findSlot(int32_t id, int index) const;
    bool setSlotDeactivated(int32_t id, int32_t index, bool value);
    bool getSlotState(int32_t, int32_t, juce::MemoryBlock&, juce::String&);
    bool setSlotState(int32_t, int32_t, const void*, size_t, juce::String&);
    bool unloadPlugin(int32_t id, int index);
    bool loadPlugin(int32_t id, int index, const char* identifier, juce::String& error);
    using LoadPluginCallback = std::function<void(int32_t, int32_t, int32_t, const juce::String&)>;
    bool loadPluginAsync(int32_t id, int index, const char* identifier, LoadPluginCallback callback);
    bool cancelPluginLoad(int32_t id, int index);
    bool openSlotEditor(int32_t id, int index, void* parent, int32_t& width, int32_t& height);
    PluginLoadDiagnostics loadDiagnostics;
    bool injectPlugin(int32_t id, int index, std::unique_ptr<juce::AudioProcessor>,
                      juce::String& error, juce::String format = {}, juce::String identifier = {});
    // Offline tests supply separate input and output buffers with no running device.
    void processOfflineBlock(const float* const*, int inputCount, float* const*, int outputCount, int samples);
    float toMilliseconds(int samples) const;

    bool reorderSlot(int32_t id, int from, int to);
    Slot* findInstance(uint64_t id) const;
    int copySlot(int src, int from, int dst, int to, bool overwrite);
    int copyChainSlots(int src, int dst, bool replace);
    int duplicateChain(int src, const char* name, int input, int output);
    std::function<std::unique_ptr<juce::AudioProcessor>(const Slot&)> cloneFactory;

    // C ABI operations hold this across pointer lookup and use. Core mutations
    // also lock directly for offline clients and nested operations such as load.
    mutable std::recursive_mutex controlMutex;
    EditorCallback editorCallback;
    AudioWorkgroupPool workgroupPool;
    AudioGraph graph;
    PluginHost plugins;

private:
    int32_t addChainImpl(const char* name, bool stereo, int input, int output, bool isBus);
    void publishGraph(std::unique_ptr<AudioSnapshot>);
    bool anyParamLinkActive() const;
    void resetParamLinks();
    struct LoadOutcome
    {
        std::shared_ptr<Slot> slot;
        juce::String error;
        SILoadPhase phase = SI_LOAD_PHASE_FAILED;
    };

    struct AsyncLoad
    {
        PluginLoadDiagnostics::Handle request;
        std::optional<juce::PluginDescription> description;
        juce::String identifier;
        LoadPluginCallback callback;
        int32_t chain;
        int index;
        uint64_t expectedInstanceId;
        double rate;
        int size;
        int width;
    };

    void runPluginLoader();
    LoadOutcome createLoadSlot(const PluginLoadDiagnostics::Handle&, const std::optional<juce::PluginDescription>&,
                               const juce::String& identifier, int width, double rate, int size);
    void completeAsyncLoad(const AsyncLoad&, LoadOutcome, bool createOnMessageThread);
    void postAsyncLoad(std::shared_ptr<AsyncLoad>, LoadOutcome);
    bool validateAsyncSlot(const AsyncLoad&, juce::String& error) const;
    void publishSlot(int32_t id, int index, std::shared_ptr<Slot> slot);
    int cloneSlot(const Slot&, std::shared_ptr<Slot>&);
    int cloneSlots(const Chain&, Chain&);
    void audioDeviceIOCallbackWithContext(const float* const*, int, float* const*, int, int,
                                          const juce::AudioIODeviceCallbackContext&) override;
    void audioDeviceAboutToStart(juce::AudioIODevice*) override;
    void audioDeviceStopped() override;
    void audioDeviceError(const juce::String&) override;
    bool handleDeviceChange(bool reconnect);
    void closeDevice();
    bool resolveDeviceNames(const char* input, const char* output, juce::String& in, juce::String& out);
    bool openDevice(const juce::String& input, const juce::String& output, double rate, int blockSize);

    std::unique_ptr<juce::AudioIODeviceType> deviceType;
    std::unique_ptr<juce::AudioIODevice> device;
    std::unique_ptr<CoreAudioMonitor> deviceMonitor;
    juce::String inputName, outputName;
    double sampleRate = 48000.0;
    int blockSize = maxBlockSize;
    std::atomic<bool> playing{false};
    std::atomic<float> cpuLoad{0.0f};
    std::atomic<float> peakCpuLoad{0.0f};
    std::atomic<bool> peakCpuResetRequested{false};
    std::atomic<bool> multicoreEnabled{true};
    std::atomic<int> inputLatencySamples{0}, outputLatencySamples{0};
    float heldPeak = 0.0f;
    int64_t peakHoldSamples = 0;
    std::atomic<uint64_t> dropouts{0};
    int64_t nextId = 1;
    struct EchoRecord
    {
        float value = 0.0f;
        std::chrono::steady_clock::time_point expires;
    };

    struct LinkGroup
    {
        std::vector<int32_t> chains;
        bool syncPluginParams = true;
    };

    const std::shared_ptr<ParamChangeQueue> paramQueue = std::make_shared<ParamChangeQueue>();
    std::array<LinkGroup, SI_MAX_LINK_GROUPS> linkGroups;
    std::map<std::pair<uint64_t, int32_t>, EchoRecord> recentMirrors;
    std::shared_ptr<std::atomic<bool>> alive = std::make_shared<std::atomic<bool>>(true);
    std::mutex loaderMutex;
    std::condition_variable loaderReady;
    std::deque<std::shared_ptr<AsyncLoad>> loaderJobs;
    bool stopping = false;
    juce::WaitableEvent loaderExited;
    std::thread loader;
};

template <size_t Size>
void copyString(char (&destination)[Size], const juce::String& value)
{
    value.copyToUTF8(destination, Size);
}
}

struct SIEngine
{
    juce::ScopedJuceInitialiser_GUI gui;
    si::EngineCore core;
};
