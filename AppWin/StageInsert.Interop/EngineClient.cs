using static StageInsert.Interop.NativeMethods;

namespace StageInsert.Interop;

public sealed unsafe class EngineClient : IEngineClient
{
    private const int ErrorBufferSize = 1024;
    private const int MaxStateSize = 64 * 1024 * 1024;
    private readonly EngineHandle handle;

    public EngineClient()
    {
        handle = new EngineHandle(si_engine_create());
        if (handle.IsInvalid)
        {
            handle.Dispose();
            throw new InvalidOperationException("Could not create the StageInsert engine.");
        }
    }

    public void Dispose()
    {
        if (handle.IsClosed)
            return;
        try
        {
            if (handle.EditorBoundsCallback is not null)
                SetEditorBoundsCallback(null);
        }
        finally
        {
            handle.Dispose();
            GC.KeepAlive(handle.EditorBoundsCallback);
        }
    }

    public IReadOnlyList<AudioDevice> GetDevices()
    {
        var devices = new List<AudioDevice>();
        var count = si_engine_get_device_count(handle);
        for (var index = 0; index < count; index++)
        {
            SIAudioDeviceInfo info = default;
            if (si_engine_get_device_info(handle, index, &info))
                devices.Add(new(Utf8Fixed.Read(info.name, 128), info.input_channels, info.output_channels));
        }
        return devices;
    }

    public AudioCapabilities? GetDeviceCapabilities(string? input, string? output)
    {
        SIAudioDeviceCapabilities info = default;
        if (!si_engine_get_device_capabilities(handle, input, output, &info))
            return null;
        return new(new ReadOnlySpan<double>(info.sample_rates, Math.Clamp(info.sample_rate_count, 0, 16)).ToArray(),
            new ReadOnlySpan<int>(info.buffer_sizes, Math.Clamp(info.buffer_size_count, 0, 16)).ToArray());
    }

    public bool StartDefaultDevice() => si_engine_start_default_device(handle);
    public bool SelectDevice(string? input, string? output, double sampleRate, int bufferSize) =>
        si_engine_select_device(handle, input, output, sampleRate, bufferSize);

    public SIAudioStatus? GetAudioStatus()
    {
        SIAudioStatus status = default;
        return si_engine_get_audio_status(handle, &status) ? status : null;
    }

    public void ResetDropouts() => si_engine_reset_dropouts(handle);
    public void ResetPeakCpu() => si_engine_reset_peak_cpu(handle);
    public void ResetSafetyClamps() => si_engine_reset_safety_clamps(handle);

    public bool GlobalBypass
    {
        get => si_engine_get_global_bypass(handle);
        set => si_engine_set_global_bypass(handle, value);
    }

    public int AddChain(string name, bool stereo, int input, int output) =>
        si_engine_add_chain(handle, name, stereo, input, output);
    public int AddBus(string name, bool stereo, int output) => si_engine_add_bus(handle, name, stereo, output);
    public bool RemoveChain(int chainId) => si_engine_remove_chain(handle, chainId);
    public bool SetChainRouting(int chainId, bool stereo, int input, int output) =>
        si_engine_set_chain_routing(handle, chainId, stereo, input, output);
    public bool SetChainOutputBus(int chainId, int busId) => si_engine_set_chain_output_bus(handle, chainId, busId);
    public bool SetChainParams(int chainId, float trimDb, bool inverted, bool muted, bool bypassed, float mix) =>
        si_engine_set_chain_params(handle, chainId, trimDb, inverted, muted, bypassed, mix);
    public bool SetChainName(int chainId, string name) => si_engine_set_chain_name(handle, chainId, name);
    public bool SetPflBus(int output, float trimDb) => si_engine_set_pfl_bus(handle, output, trimDb);
    public bool SetChainPfl(int chainId, bool enabled) => si_engine_set_chain_pfl(handle, chainId, enabled);
    public void ClearAllPfl() => si_engine_clear_all_pfl(handle);
    public bool SetLinkGroup(int index, ReadOnlyMemory<int> chainIds, bool syncPluginParams)
    {
        fixed (int* ids = chainIds.Span)
            return si_engine_set_link_group(handle, index, ids, chainIds.Length, syncPluginParams);
    }
    public void PumpLinkEvents() => si_engine_pump_link_events(handle);

    public string? LoadPlugin(int chainId, int slot, string identifier)
    {
        byte* error = stackalloc byte[ErrorBufferSize];
        error[0] = 0;
        var result = si_engine_load_plugin(handle, chainId, slot, identifier, error, ErrorBufferSize);
        return result == 0 ? null : ReadError(error, $"Could not load plug-in ({result}).");
    }

    public bool UnloadPlugin(int chainId, int slot) => si_engine_unload_plugin(handle, chainId, slot);
    public bool SetSlotBypass(int chainId, int slot, bool bypassed) =>
        si_engine_set_slot_bypass(handle, chainId, slot, bypassed);
    public bool SetSlotDeactivated(int chainId, int slot, bool deactivated) =>
        si_engine_set_slot_deactivated(handle, chainId, slot, deactivated);

    public SlotInfo? GetSlotInfo(int chainId, int slot)
    {
        SISlotInfo info = default;
        if (!si_engine_get_slot_info(handle, chainId, slot, &info) || info.occupied == 0)
            return null;
        return new(Utf8Fixed.Read(info.plugin_name, 128), Utf8Fixed.Read(info.plugin_identifier, 256),
            Utf8Fixed.Read(info.format, 16), info.bypassed != 0, info.deactivated != 0,
            info.latency_samples, info.latency_ms, info.has_editor != 0);
    }

    public byte[]? GetSlotState(int chainId, int slot)
    {
        int size;
        // A size query reports the size through out_size and returns false for a null buffer.
        _ = si_engine_get_slot_state(handle, chainId, slot, null, 0, &size);
        if (size < 0 || size > MaxStateSize)
            return null;
        if (size == 0)
            return [];
        var bytes = new byte[size];
        int written;
        fixed (byte* buffer = bytes)
        {
            if (!si_engine_get_slot_state(handle, chainId, slot, buffer, bytes.Length, &written)
                || written < 0 || written > bytes.Length)
                return null;
        }
        return written == bytes.Length ? bytes : bytes[..written];
    }

    public string? SetSlotState(int chainId, int slot, ReadOnlyMemory<byte> state)
    {
        if (state.Length > MaxStateSize)
            return "Plug-in state exceeds 64 MiB.";
        byte* error = stackalloc byte[ErrorBufferSize];
        error[0] = 0;
        fixed (byte* buffer = state.Span)
        {
            return si_engine_set_slot_state(handle, chainId, slot, buffer, state.Length, error, ErrorBufferSize)
                ? null : ReadError(error, "Could not restore plug-in state.");
        }
    }

    public ulong GetSlotInstanceId(int chainId, int slot) => si_engine_get_slot_instance_id(handle, chainId, slot);

    public (int Width, int Height)? OpenSlotEditor(int chainId, int slot, nint parentWindow)
    {
        int width, height;
        return si_engine_open_slot_editor(handle, chainId, slot, parentWindow, &width, &height)
            ? (width, height) : null;
    }

    public void CloseSlotEditor(int chainId, int slot) => si_engine_close_slot_editor(handle, chainId, slot);
    public void ResizeSlotEditor(int chainId, int slot, int width, int height) =>
        si_engine_resize_slot_editor(handle, chainId, slot, width, height);
    public bool CloseEditorByInstance(ulong instanceId) => si_engine_close_editor_by_instance(handle, instanceId);

    public SIEditorGeometry? GetEditorGeometry(ulong instanceId)
    {
        SIEditorGeometry geometry = default;
        return si_engine_get_editor_geometry(handle, instanceId, &geometry) ? geometry : null;
    }

    public (int Width, int Height)? ConstrainEditorSize(ulong instanceId, int width, int height,
        bool left, bool top, bool right, bool bottom)
    {
        int actualWidth, actualHeight;
        return si_engine_constrain_editor_size(handle, instanceId, width, height, left, top, right, bottom,
            &actualWidth, &actualHeight) ? (actualWidth, actualHeight) : null;
    }

    public (int Width, int Height)? SetEditorSize(ulong instanceId, int width, int height)
    {
        int actualWidth, actualHeight;
        return si_engine_set_editor_size(handle, instanceId, width, height, &actualWidth, &actualHeight)
            ? (actualWidth, actualHeight) : null;
    }

    public void SetEditorBoundsCallback(Action<ulong, int, int>? callback)
    {
        SIEditorBoundsCallback? next = callback is null ? null : (_, id, width, height) =>
        {
            try { callback(id, width, height); }
            catch (Exception error) { System.Diagnostics.Trace.TraceError(error.ToString()); }
        };
        si_engine_set_editor_bounds_callback(handle, next, 0);
        handle.EditorBoundsCallback = next;
    }

    public SIChainMeter? PollChainMeter(int chainId)
    {
        SIChainMeter meter = default;
        return si_engine_poll_chain_meter(handle, chainId, &meter) ? meter : null;
    }

    public SIPeakHold? GetChainPeakHold(int chainId)
    {
        SIPeakHold peak = default;
        return si_engine_get_chain_peak_hold(handle, chainId, &peak) ? peak : null;
    }

    public void ResetChainClips(int chainId) => si_engine_reset_chain_clips(handle, chainId);
    public bool ResetChainPeaks(int chainId, uint mask) => si_engine_reset_chain_peaks(handle, chainId, mask);
    public void ResetAllPeaks() => si_engine_reset_all_peaks(handle);

    public SIMasterMeters? PollMasterMeters()
    {
        SIMasterMeters meters = default;
        return si_engine_poll_master_meters(handle, &meters) ? meters : null;
    }

    public void ResetMasterPeaks() => si_engine_reset_master_peaks(handle);
    public int LoadCachedPlugins() => si_engine_load_cached_plugins(handle);
    public int WriteScanManifest(string path, bool includeAu, bool includeVst3, bool includeCached) =>
        si_engine_write_scan_manifest(handle, includeAu, includeVst3, includeCached, path);
    public bool BlacklistPlugin(string format, string candidateId) =>
        si_engine_blacklist_plugin(handle, format, candidateId);
    public int BlacklistCount => si_engine_get_blacklist_count(handle);
    public bool ClearBlacklist() => si_engine_clear_plugin_blacklist(handle);
    public bool ClearCache() => si_engine_clear_plugin_cache(handle);

    public IReadOnlyList<PluginInfo> GetPlugins()
    {
        var plugins = new List<PluginInfo>();
        var count = si_engine_get_plugin_count(handle);
        for (var index = 0; index < count; index++)
        {
            SIPluginInfo info = default;
            if (si_engine_get_plugin_info(handle, index, &info))
            {
                plugins.Add(new(Utf8Fixed.Read(info.identifier, 256), Utf8Fixed.Read(info.name, 128),
                    Utf8Fixed.Read(info.manufacturer, 128), Utf8Fixed.Read(info.format, 16),
                    Utf8Fixed.Read(info.category, 64), info.is_instrument != 0));
            }
        }
        return plugins;
    }

    private static string ReadError(byte* buffer, string fallback)
    {
        var error = Utf8Fixed.Read(buffer, ErrorBufferSize);
        return error.Length == 0 ? fallback : error;
    }
}
