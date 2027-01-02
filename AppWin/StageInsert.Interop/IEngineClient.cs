namespace StageInsert.Interop;

public sealed record AudioDevice(string Name, int InputChannels, int OutputChannels);
public sealed record AudioCapabilities(IReadOnlyList<double> SampleRates, IReadOnlyList<int> BufferSizes);
public sealed record PluginInfo(string Identifier, string Name, string Manufacturer, string Format,
    string Category, bool IsInstrument);
public sealed record SlotInfo(string Name, string Identifier, string Format, bool Bypassed,
    bool Deactivated, int LatencySamples, float LatencyMs, bool HasEditor);

/// <summary>Call engine operations and dispose on the owning UI/message thread.</summary>
public interface IEngineClient : IDisposable
{
    IReadOnlyList<AudioDevice> GetDevices();
    AudioCapabilities? GetDeviceCapabilities(string? input, string? output);
    bool StartDefaultDevice();
    bool SelectDevice(string? input, string? output, double sampleRate, int bufferSize);
    SIAudioStatus? GetAudioStatus();
    void ResetDropouts();
    void ResetPeakCpu();
    void ResetSafetyClamps();
    bool GlobalBypass { get; set; }
    int AddChain(string name, bool stereo, int input, int output);
    int AddBus(string name, bool stereo, int output);
    bool RemoveChain(int chainId);
    bool SetChainRouting(int chainId, bool stereo, int input, int output);
    bool SetChainOutputBus(int chainId, int busId);
    bool SetChainParams(int chainId, float trimDb, bool inverted, bool muted, bool bypassed, float mix);
    bool SetChainName(int chainId, string name);
    bool SetPflBus(int output, float trimDb);
    bool SetChainPfl(int chainId, bool enabled);
    void ClearAllPfl();
    bool SetLinkGroup(int index, ReadOnlyMemory<int> chainIds, bool syncPluginParams);
    void PumpLinkEvents();
    string? LoadPlugin(int chainId, int slot, string identifier);
    bool UnloadPlugin(int chainId, int slot);
    bool SetSlotBypass(int chainId, int slot, bool bypassed);
    bool SetSlotDeactivated(int chainId, int slot, bool deactivated);
    SlotInfo? GetSlotInfo(int chainId, int slot);
    byte[]? GetSlotState(int chainId, int slot);
    string? SetSlotState(int chainId, int slot, ReadOnlyMemory<byte> state);
    ulong GetSlotInstanceId(int chainId, int slot);
    (int Width, int Height)? OpenSlotEditor(int chainId, int slot, nint parentWindow);
    void CloseSlotEditor(int chainId, int slot);
    void ResizeSlotEditor(int chainId, int slot, int width, int height);
    bool CloseEditorByInstance(ulong instanceId);
    SIEditorGeometry? GetEditorGeometry(ulong instanceId);
    (int Width, int Height)? ConstrainEditorSize(ulong instanceId, int width, int height,
        bool left, bool top, bool right, bool bottom);
    (int Width, int Height)? SetEditorSize(ulong instanceId, int width, int height);
    void SetEditorBoundsCallback(Action<ulong, int, int>? callback);
    SIChainMeter? PollChainMeter(int chainId);
    SIPeakHold? GetChainPeakHold(int chainId);
    void ResetChainClips(int chainId);
    bool ResetChainPeaks(int chainId, uint mask);
    void ResetAllPeaks();
    SIMasterMeters? PollMasterMeters();
    void ResetMasterPeaks();
    int LoadCachedPlugins();
    int WriteScanManifest(string path, bool includeAu, bool includeVst3, bool includeCached);
    bool BlacklistPlugin(string format, string candidateId);
    int BlacklistCount { get; }
    bool ClearBlacklist();
    bool ClearCache();
    IReadOnlyList<PluginInfo> GetPlugins();
}
