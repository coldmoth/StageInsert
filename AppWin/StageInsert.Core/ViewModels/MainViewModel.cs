using System.Collections.ObjectModel;
using System.Text.Json;
using StageInsert.Core.Scanner;
using StageInsert.Core.Session;
using StageInsert.Interop;

namespace StageInsert.Core.ViewModels;

public sealed class MainViewModel : ObservableObject
{
    private readonly IEngineClient engine;
    private readonly PluginScannerService scanner;
    private readonly ObservableCollection<ChainViewModel> chains = [];
    // The document order includes channels the native engine could not recreate.
    private readonly List<(SessionChain Original, ChainViewModel? Live)> entries = [];
    private readonly string appVersion;
    private SessionDocument document;
    private IReadOnlyList<AudioDevice> devices = [];
    private IReadOnlyList<string> warnings = [];
    private SIAudioStatus? audioStatus;
    private AudioCapabilities? capabilities;
    private string? inputDevice;
    private string? outputDevice;
    private double sampleRate;
    private int bufferSize;
    private string? sessionPath;
    private bool isDirty;
    private bool isScanning;
    private ScanProgress? scanProgress;

    public MainViewModel(IEngineClient engine, string appVersion = "1", string? scannerPath = null)
    {
        this.engine = engine;
        this.appVersion = appVersion;
        scanner = new(engine, scannerPath);
        document = new SessionDocument { AppVersion = appVersion };
        Chains = new(chains);
        NewCommand = new(_ => New());
        OpenCommand = new(path => Open((string)path!), path => path is string { Length: > 0 });
        SaveCommand = new(_ => Save(), _ => SessionPath is not null);
        SaveAsCommand = new(path => SaveAs((string)path!), path => path is string { Length: > 0 });
        AddChainCommand = new(name => AddChain(name as string));
        RemoveChainCommand = new(chain => RemoveChain((ChainViewModel)chain!), chain => chain is ChainViewModel);
    }

    public ReadOnlyObservableCollection<ChainViewModel> Chains { get; }
    public IReadOnlyList<AudioDevice> Devices { get => devices; private set => SetProperty(ref devices, value); }
    public AudioCapabilities? Capabilities { get => capabilities; private set => SetProperty(ref capabilities, value); }
    public string? InputDevice
    {
        get => inputDevice;
        set { if (SetProperty(ref inputDevice, value)) RefreshCapabilities(); }
    }
    public string? OutputDevice
    {
        get => outputDevice;
        set { if (SetProperty(ref outputDevice, value)) RefreshCapabilities(); }
    }
    public double SampleRate { get => sampleRate; set => SetProperty(ref sampleRate, value); }
    public int BufferSize { get => bufferSize; set => SetProperty(ref bufferSize, value); }

    public SIAudioStatus? AudioStatus
    {
        get => audioStatus;
        private set
        {
            if (!SetProperty(ref audioStatus, value))
                return;
            Notify(nameof(IsAudioRunning));
            Notify(nameof(CpuLoad));
            Notify(nameof(PeakCpuLoad));
            Notify(nameof(Dropouts));
            Notify(nameof(LatencySamples));
            Notify(nameof(LatencyMs));
        }
    }
    public bool IsAudioRunning => AudioStatus is { is_running: not 0 };
    public float CpuLoad => AudioStatus?.cpu_load ?? 0;
    public float PeakCpuLoad => AudioStatus?.peak_cpu_load ?? 0;
    public ulong Dropouts => AudioStatus?.dropout_count ?? 0;
    public long LatencySamples => (long)(AudioStatus?.input_latency_samples ?? 0)
        + (AudioStatus?.output_latency_samples ?? 0) + (AudioStatus?.max_plugin_latency_samples ?? 0);
    public double LatencyMs => AudioStatus is { sample_rate: > 0 } status ? 1000.0 * LatencySamples / status.sample_rate : 0;

    public bool GlobalBypass
    {
        get => engine.GlobalBypass;
        set
        {
            if (value == GlobalBypass)
                return;
            engine.GlobalBypass = value;
            Notify();
            MarkDirty();
        }
    }

    public PluginPickerViewModel PluginPicker { get; } = new();
    public bool IsScanning { get => isScanning; private set => SetProperty(ref isScanning, value); }
    public ScanProgress? ScanProgress { get => scanProgress; private set => SetProperty(ref scanProgress, value); }
    public IReadOnlyList<string> Warnings { get => warnings; private set => SetProperty(ref warnings, value); }
    public string? SessionPath
    {
        get => sessionPath;
        private set { if (SetProperty(ref sessionPath, value)) SaveCommand.RaiseCanExecuteChanged(); }
    }
    public bool IsDirty { get => isDirty; private set => SetProperty(ref isDirty, value); }

    public RelayCommand NewCommand { get; }
    public RelayCommand OpenCommand { get; }
    public RelayCommand SaveCommand { get; }
    public RelayCommand SaveAsCommand { get; }
    public RelayCommand AddChainCommand { get; }
    public RelayCommand RemoveChainCommand { get; }

    public void RefreshDevices()
    {
        Devices = engine.GetDevices();
        RefreshCapabilities();
    }

    public void RefreshCapabilities() => Capabilities = engine.GetDeviceCapabilities(InputDevice, OutputDevice);

    public bool SelectDevice()
    {
        if (!engine.SelectDevice(InputDevice, OutputDevice, SampleRate, BufferSize))
        {
            Warn("Audio device selection failed.");
            RefreshAudioStatus();
            return false;
        }
        RefreshAudioStatus();
        if (AudioStatus is { } status)
        {
            var names = DeviceNames(status);
            InputDevice = names.Input;
            OutputDevice = names.Output;
            SampleRate = status.sample_rate;
            BufferSize = status.buffer_size;
        }
        document = document with
        {
            Audio = new SessionAudio(InputDevice ?? "", OutputDevice ?? "", SampleRate, BufferSize)
            {
                Extra = document.Audio?.Extra
            }
        };
        MarkDirty();
        return true;
    }

    private static unsafe (string Input, string Output) DeviceNames(SIAudioStatus status)
    {
        return (Utf8Fixed.Read(status.input_device, 128), Utf8Fixed.Read(status.output_device, 128));
    }

    public void RefreshAudioStatus() => AudioStatus = engine.GetAudioStatus();
    public void ResetDropouts() { engine.ResetDropouts(); RefreshAudioStatus(); }
    public void ResetPeakCpu() { engine.ResetPeakCpu(); RefreshAudioStatus(); }
    public void ResetSafetyClamps() { engine.ResetSafetyClamps(); RefreshAudioStatus(); }

    // Call at the UI's meter refresh cadence on the engine's owning thread.
    public void Poll()
    {
        engine.PumpLinkEvents();
        RefreshAudioStatus();
        foreach (var chain in chains)
            chain.Poll();
    }

    public ChainViewModel? AddChain(string? name = null, bool stereo = false, int input = -1, int output = -1)
    {
        var source = new SessionChain
        {
            Name = string.IsNullOrWhiteSpace(name) ? $"Insert {chains.Count + 1}" : name,
            Stereo = stereo, Input = input, Output = output,
            ColorIndex = ChainViewModel.NormalizeColor(entries.Count), PersistentId = Guid.NewGuid()
        };
        var chain = CreateChain(source);
        if (chain is null)
        {
            Warn($"Could not create channel '{source.Name}'.");
            return null;
        }
        entries.Add((source, chain));
        chains.Add(chain);
        MarkDirty();
        return chain;
    }

    public bool RemoveChain(ChainViewModel chain)
    {
        var index = entries.FindIndex(entry => entry.Live == chain);
        if (index < 0 || !engine.RemoveChain(chain.Id))
        {
            Warn($"Could not remove channel '{chain.Name}'.");
            return false;
        }
        entries.RemoveAt(index);
        chains.Remove(chain);
        for (var i = 0; i < entries.Count; i++)
        {
            var (original, live) = entries[i];
            live?.UpdateAfterRemoval(index);
            var target = original.OutputBusIndex;
            if (target >= index)
                entries[i] = (original with { OutputBusIndex = target == index ? null : target - 1 }, live);
        }
        document = document with
        {
            LinkedChainIndices = RemapIndices(document.LinkedChainIndices, index),
            LinkGroups = document.LinkGroups?.Select(group =>
                group with { ChainIndices = RemapIndices(group.ChainIndices, index)! }).ToArray()
        };
        MarkDirty();
        return true;
    }

    private static IReadOnlyList<int>? RemapIndices(IReadOnlyList<int>? indices, int removed) =>
        indices?.Where(index => index != removed).Select(index => index > removed ? index - 1 : index).ToArray();

    public void LoadCachedPlugins()
    {
        if (engine.LoadCachedPlugins() < 0)
            Warn("The plug-in cache could not be loaded.");
        PluginPicker.Refresh(engine.GetPlugins());
    }

    public async Task ScanPluginsAsync(IProgress<ScanProgress>? progress = null, CancellationToken cancellationToken = default)
    {
        if (IsScanning)
            return;
        IsScanning = true;
        ScanProgress = null;
        try
        {
            var reporter = new Progress<ScanProgress>(value =>
            {
                ScanProgress = value;
                progress?.Report(value);
            });
            await scanner.ScanAsync(reporter, cancellationToken);
        }
        catch (Exception error) when (error is IOException or System.ComponentModel.Win32Exception
            or InvalidOperationException or FormatException)
        {
            Warn(error.Message);
        }
        finally
        {
            try { PluginPicker.Refresh(engine.GetPlugins()); }
            finally { IsScanning = false; }
        }
    }

    public bool New(bool includeDefaultChains = true)
    {
        var source = new SessionDocument
        {
            AppVersion = appVersion,
            Chains = includeDefaultChains
                ? [new SessionChain { Name = "Insert 1" }, new SessionChain { Name = "Insert 2", ColorIndex = 1 }]
                : []
        };
        return ApplyDocument(source, null, applyAudioDevice: false);
    }

    public bool Open(string path, bool applyAudioDevice = true)
    {
        try
        {
            var fullPath = Path.GetFullPath(path);
            return ApplyDocument(SessionStore.Read(fullPath), fullPath, applyAudioDevice);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException or NotSupportedException or ArgumentException)
        {
            Warnings = [$"Could not open session: {error.Message}"];
            return false;
        }
    }

    public bool Save()
    {
        if (SessionPath is { } path)
            return SaveAs(path);
        Warn("Choose a destination to save this session.");
        return false;
    }

    public bool SaveAs(string path)
    {
        var messages = new List<string>();
        var capture = document with
        {
            AppVersion = appVersion,
            GlobalBypass = GlobalBypass,
            Chains = entries.Select(entry => entry.Live?.Capture(messages.Add) ?? entry.Original).ToArray()
        };
        try
        {
            var fullPath = Path.GetFullPath(path);
            SessionStore.Write(fullPath, capture);
            for (var i = 0; i < entries.Count; i++)
            {
                var chain = entries[i].Live;
                chain?.CommitSaved(capture.Chains[i]);
                entries[i] = (capture.Chains[i], chain);
            }
            document = capture;
            SessionPath = fullPath;
            IsDirty = false;
            Warnings = messages.ToArray();
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException or NotSupportedException or ArgumentException)
        {
            Warnings = [$"Could not save session: {error.Message}"];
            return false;
        }
    }

    private bool ApplyDocument(SessionDocument source, string? path, bool applyAudioDevice)
    {
        // Remove in reverse order so a partial native failure leaves the remaining entries mapped correctly.
        foreach (var chain in chains.Reverse().ToArray())
        {
            if (!RemoveChain(chain))
                return false;
        }
        entries.Clear();
        engine.ClearAllPfl();
        document = path is null ? source with { Audio = document.Audio } : source;
        var messages = new List<string>();
        if (applyAudioDevice && source.Audio is { } audio)
            RestoreAudio(audio, messages);
        engine.GlobalBypass = source.GlobalBypass;
        Notify(nameof(GlobalBypass));
        if (!engine.SetPflBus(source.PflOutputChannel ?? -1, source.PflTrimDb ?? 0))
        {
            engine.SetPflBus(-1, 0);
            messages.Add("Could not restore the Listen output settings.");
        }

        if (source.Chains.Any(chain => chain.Slots.Any(slot => PluginPickerViewModel.IsVst3(slot.Format))))
        {
            if (engine.LoadCachedPlugins() < 0)
                messages.Add("The plug-in cache could not be loaded.");
            PluginPicker.Refresh(engine.GetPlugins());
        }

        // If the caller keeps the running device, keep only the routes it can address.
        var retainedDevice = applyAudioDevice ? null : engine.GetAudioStatus();
        var persistentIds = new HashSet<Guid>();
        foreach (var saved in source.Chains)
        {
            var persistentId = saved.PersistentId ?? Guid.NewGuid();
            while (!persistentIds.Add(persistentId))
                persistentId = Guid.NewGuid();
            var width = saved.Stereo ? 2 : 1;
            var input = Math.Max(-1, saved.Input);
            var output = Math.Max(-1, saved.Output);
            if (retainedDevice is { is_running: not 0 } current)
            {
                if (input > current.input_channels - width)
                    input = -1;
                if (output > current.output_channels - width)
                    output = -1;
            }
            var normalized = saved with
            {
                Name = string.IsNullOrWhiteSpace(saved.Name) ? saved.IsBus == true ? "Bus" : "Insert" : saved.Name,
                PersistentId = persistentId,
                ColorIndex = ChainViewModel.NormalizeColor(saved.ColorIndex),
                Trim = ChainViewModel.ClampTrim(saved.Trim),
                Mix = ChainViewModel.ClampMix(saved.Mix),
                Input = saved.IsBus == true ? -1 : input,
                Output = output
            };
            var chain = CreateChain(normalized);
            entries.Add((saved, chain));
            if (chain is null)
            {
                messages.Add($"Could not recreate channel '{normalized.Name}'.");
                continue;
            }

            var hasBusRoute = !chain.IsBus && saved.OutputBusIndex is not null;
            if (!chain.RestoreParams(hasBusRoute))
                messages.Add($"Could not restore settings for '{chain.Name}'.");
            var restoredSlots = new HashSet<int>();
            foreach (var slot in saved.Slots)
            {
                if (slot.Index < 0 || slot.Index >= chain.Slots.Count || !restoredSlots.Add(slot.Index))
                {
                    messages.Add($"{chain.Name}: skipped invalid or duplicate slot index {slot.Index}.");
                    continue;
                }
                chain.Slots[slot.Index].Restore(slot, message => messages.Add($"{chain.Name}: {message}"));
            }
            chains.Add(chain);
        }

        RestoreRouting(messages);
        RestoreLinkGroups(source, messages);
        SessionPath = path;
        IsDirty = false;
        Warnings = messages.ToArray();
        RefreshAudioStatus();
        return true;
    }

    private void RestoreAudio(SessionAudio audio, List<string> messages)
    {
        RefreshDevices();
        var hasDevice = audio.InputDevice.Length != 0 || audio.OutputDevice.Length != 0;
        var offline = !hasDevice && audio.SampleRate > 0 && audio.BufferSize > 0;
        if (!hasDevice && !offline)
            return;
        var inputAvailable = audio.InputDevice.Length == 0 ||
            Devices.Any(device => device.Name == audio.InputDevice && device.InputChannels > 0);
        var outputAvailable = audio.OutputDevice.Length == 0 ||
            Devices.Any(device => device.Name == audio.OutputDevice && device.OutputChannels > 0);
        if (!inputAvailable || !outputAvailable)
        {
            messages.Add("Saved audio device is unavailable. Kept the current device.");
            return;
        }
        var active = engine.GetAudioStatus();
        if (active is { } status && DeviceNames(status) == (audio.InputDevice, audio.OutputDevice)
            && (offline ? status.is_running == 0 : status.is_running != 0)
            && (audio.SampleRate <= 0 || Math.Abs(status.sample_rate - audio.SampleRate) < 1)
            && (audio.BufferSize <= 0 || status.buffer_size == audio.BufferSize))
        {
            SetAudioSelection(audio.InputDevice, audio.OutputDevice, status.sample_rate, status.buffer_size);
            return;
        }
        if (!engine.SelectDevice(audio.InputDevice, audio.OutputDevice,
            Math.Max(0, audio.SampleRate), Math.Max(0, audio.BufferSize)))
        {
            messages.Add("Saved audio device settings could not be applied.");
            return;
        }
        active = engine.GetAudioStatus();
        SetAudioSelection(audio.InputDevice, audio.OutputDevice,
            active?.sample_rate ?? audio.SampleRate, active?.buffer_size ?? audio.BufferSize);
    }

    private void SetAudioSelection(string input, string output, double rate, int buffer)
    {
        SetProperty(ref inputDevice, input, nameof(InputDevice));
        SetProperty(ref outputDevice, output, nameof(OutputDevice));
        SampleRate = rate;
        BufferSize = buffer;
        RefreshCapabilities();
    }

    private void RestoreRouting(List<string> messages)
    {
        foreach (var (original, chain) in entries)
        {
            if (chain is null)
                continue;
            if (!chain.IsBus && original.OutputBusIndex is { } index)
            {
                if (index >= 0 && index < entries.Count && entries[index].Live is { IsBus: true } bus
                    && engine.SetChainOutputBus(chain.Id, bus.Id))
                {
                    if (!chain.RestoreParams(muteUntilRouted: false))
                        messages.Add($"Could not restore mute settings for '{chain.Name}'.");
                }
                else
                    messages.Add($"Could not restore the bus route for '{chain.Name}'. Channel muted.");
            }
            if (original.Pfl == true && !engine.SetChainPfl(chain.Id, true))
                messages.Add($"Could not restore PFL for '{chain.Name}'.");
        }
    }

    private void RestoreLinkGroups(SessionDocument source, List<string> messages)
    {
        if (source.LinkGroups is { } groups)
        {
            foreach (var group in groups)
            {
                var sync = group.Scope.ValueKind != JsonValueKind.Object
                    || !group.Scope.TryGetProperty("pluginParams", out var value) || value.ValueKind != JsonValueKind.False;
                RestoreLinkGroup(group.Index, group.ChainIndices, sync, messages);
            }
        }
        else if (source.LinkedChainIndices is { } legacy)
            RestoreLinkGroup(0, legacy, true, messages);
    }

    private void RestoreLinkGroup(int index, IReadOnlyList<int> members, bool sync, List<string> messages)
    {
        if (index < 0 || index >= NativeConstants.SI_MAX_LINK_GROUPS)
            return;
        var ids = members.Where(member => member >= 0 && member < entries.Count)
            .Select(member => entries[member].Live?.Id).OfType<int>().Distinct().ToArray();
        if (!engine.SetLinkGroup(index, ids, sync))
            messages.Add($"Could not restore link group {index + 1}.");
    }

    private ChainViewModel? CreateChain(SessionChain source)
    {
        var id = source.IsBus == true ? engine.AddBus(source.Name, source.Stereo, source.Output)
            : engine.AddChain(source.Name, source.Stereo, source.Input, source.Output);
        return id > 0 ? new ChainViewModel(engine, id, source, MarkDirty, Warn) : null;
    }

    private void MarkDirty() => IsDirty = true;
    private void Warn(string message) => Warnings = [..Warnings, message];
}
