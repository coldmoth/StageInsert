using StageInsert.Core.Session;
using StageInsert.Interop;

namespace StageInsert.Core.ViewModels;

public sealed class SlotViewModel : ObservableObject
{
    private readonly IEngineClient engine;
    private readonly int chainId;
    private readonly Action changed;
    private readonly Action<string> warn;
    private SlotInfo? info;
    private SessionSlot? saved;
    private bool retainSavedState;

    internal SlotViewModel(IEngineClient engine, int chainId, int index, Action changed, Action<string> warn)
    {
        this.engine = engine;
        this.chainId = chainId;
        this.changed = changed;
        this.warn = warn;
        Index = index;
    }

    public int Index { get; }
    public int Number => Index + 1;
    public SlotInfo? Info => info;
    public SessionSlot? MissingSlot => info is null ? saved : null;
    public bool IsOccupied => info is not null;
    public string? Name => info?.Name ?? saved?.PluginName;
    public bool HasEditor => info is { HasEditor: true, Deactivated: false };
    public ulong InstanceId => IsOccupied ? engine.GetSlotInstanceId(chainId, Index) : 0;

    public bool Bypassed
    {
        get => info?.Bypassed ?? saved?.Bypassed ?? false;
        set
        {
            if (info is null || value == Bypassed)
                return;
            if (engine.SetSlotBypass(chainId, Index, value))
            {
                Refresh();
                changed();
            }
            else
                warn($"Slot {Index + 1}: could not change bypass.");
        }
    }

    public bool Deactivated
    {
        get => info?.Deactivated ?? saved?.Deactivated ?? false;
        set
        {
            if (info is null || value == Deactivated)
                return;
            if (engine.SetSlotDeactivated(chainId, Index, value))
            {
                Refresh();
                changed();
            }
            else
                warn($"Slot {Index + 1}: could not change activation.");
        }
    }

    public bool Load(PluginInfo plugin)
    {
        if (IsOccupied || !PluginPickerViewModel.IsVst3(plugin.Format))
            return false;
        if (saved is { } previous && previous.PluginIdentifier == plugin.Identifier)
        {
            Restore(previous, warn);
            if (!IsOccupied)
                return false;
        }
        else
        {
            if (engine.LoadPlugin(chainId, Index, plugin.Identifier) is { } error)
            {
                warn($"Slot {Index + 1}: {error}");
                return false;
            }
            saved = new SessionSlot
            {
                Index = Index, PluginIdentifier = plugin.Identifier, PluginName = plugin.Name, Format = plugin.Format
            };
            retainSavedState = false;
            Refresh();
        }
        changed();
        return IsOccupied;
    }

    public bool Unload()
    {
        if (info is null && saved is null)
            return false;
        if (info is not null && !engine.UnloadPlugin(chainId, Index))
        {
            warn($"Slot {Index + 1}: could not unload the plug-in.");
            return false;
        }
        saved = null;
        retainSavedState = false;
        Refresh();
        changed();
        return true;
    }

    public (int Width, int Height)? OpenEditor(nint parentWindow) =>
        HasEditor ? engine.OpenSlotEditor(chainId, Index, parentWindow) : null;

    internal void Restore(SessionSlot slot, Action<string> warning)
    {
        saved = slot;
        var label = $"Slot {Index + 1} ({slot.PluginName})";
        if (!PluginPickerViewModel.IsVst3(slot.Format))
        {
            warning($"{label}: format {slot.Format} is unavailable on Windows.");
            Refresh();
            return;
        }
        if (engine.LoadPlugin(chainId, Index, slot.PluginIdentifier) is { } error)
        {
            warning($"{label}: {error}");
            Refresh();
            return;
        }
        if (slot.StateBase64 is { Length: > 0 } state)
        {
            try
            {
                if (engine.SetSlotState(chainId, Index, Convert.FromBase64String(state)) is { } detail)
                {
                    retainSavedState = true;
                    warning($"{label}: {detail}");
                }
            }
            catch (FormatException)
            {
                retainSavedState = true;
                warning($"{label}: invalid saved state encoding.");
            }
        }
        if (slot.Deactivated == true && !engine.SetSlotDeactivated(chainId, Index, true))
            warning($"{label}: could not restore deactivation.");
        if (slot.Bypassed && !engine.SetSlotBypass(chainId, Index, true))
            warning($"{label}: could not restore bypass.");
        Refresh();
    }

    internal void Refresh()
    {
        var latest = engine.GetSlotInfo(chainId, Index);
        if (latest == info && latest is not null)
            return;
        info = latest;
        Notify(nameof(Info));
        Notify(nameof(MissingSlot));
        Notify(nameof(IsOccupied));
        Notify(nameof(Bypassed));
        Notify(nameof(Deactivated));
        Notify(nameof(HasEditor));
        Notify(nameof(InstanceId));
        Notify(nameof(Name));
    }

    internal SessionSlot? Capture(Action<string> warning)
    {
        var live = engine.GetSlotInfo(chainId, Index);
        if (live is null)
            return saved;
        var state = retainSavedState ? null : engine.GetSlotState(chainId, Index);
        if (state is null)
            warning($"Slot {Index + 1} ({live.Name}): kept the previous plug-in state where available.");
        return (saved ?? new SessionSlot()) with
        {
            Index = Index,
            PluginIdentifier = live.Identifier,
            PluginName = live.Name,
            Format = live.Format,
            Bypassed = live.Bypassed,
            Deactivated = live.Deactivated,
            StateBase64 = state switch
            {
                null => saved?.StateBase64,
                { Length: 0 } => null,
                _ => Convert.ToBase64String(state)
            }
        };
    }

    internal void CommitSaved(SessionSlot? slot) => saved = slot;
}
