using StageInsert.Core.Audio;
using StageInsert.Core.Session;
using StageInsert.Interop;

namespace StageInsert.Core.ViewModels;

public sealed class ChainViewModel : ObservableObject
{
    private readonly IEngineClient engine;
    private readonly Action changed;
    private readonly Action<string> warn;
    private SessionChain settings;
    private SIChainMeter? meter;
    private SIPeakHold? peakHold;
    private bool busRouteUnavailable;

    internal ChainViewModel(IEngineClient engine, int id, SessionChain source, Action changed, Action<string> warn)
    {
        this.engine = engine;
        this.changed = changed;
        this.warn = warn;
        Id = id;
        settings = source;
        Slots = Array.AsReadOnly(Enumerable.Range(0, NativeConstants.SI_MAX_SLOTS_PER_CHAIN)
            .Select(index => new SlotViewModel(engine, id, index, () =>
            {
                Notify(nameof(MissingSlots));
                changed();
            }, message => warn($"{Name}: {message}")))
            .ToArray());
    }

    public int Id { get; }
    public bool IsBus => settings.IsBus == true;
    public Guid? PersistentId => settings.PersistentId;
    public IReadOnlyList<SlotViewModel> Slots { get; }
    public IReadOnlyDictionary<int, SessionSlot> MissingSlots => Slots.Where(slot => slot.MissingSlot is not null)
        .ToDictionary(slot => slot.Index, slot => slot.MissingSlot!);

    public string Name
    {
        get => settings.Name;
        set
        {
            if (string.IsNullOrWhiteSpace(value) || value == Name)
                return;
            if (engine.SetChainName(Id, value))
                Apply(settings with { Name = value }, nameof(Name));
            else
                warn($"{Name}: could not rename the channel.");
        }
    }

    public bool Stereo { get => settings.Stereo; set => SetRouting(value, Input, Output); }
    public int Input { get => settings.Input; set => SetRouting(Stereo, value, Output); }
    public int Output { get => settings.Output; set => SetRouting(Stereo, Input, value); }

    public bool SetRouting(bool stereo, int input, int output)
    {
        if (IsBus)
            input = NativeConstants.SI_CHANNEL_UNASSIGNED;
        if ((stereo, input, output) == (Stereo, Input, Output))
            return true;
        if (!engine.SetChainRouting(Id, stereo, input, output))
        {
            warn($"{Name}: could not change routing.");
            return false;
        }
        Apply(settings with { Stereo = stereo, Input = input, Output = output },
            nameof(Stereo), nameof(Input), nameof(Output));
        return true;
    }

    public float TrimDb { get => settings.Trim; set => SetParams(settings with { Trim = ClampTrim(value) }, nameof(TrimDb)); }
    public float Mix { get => settings.Mix; set => SetParams(settings with { Mix = ClampMix(value) }, nameof(Mix)); }
    public bool Inverted { get => settings.Inverted; set => SetParams(settings with { Inverted = value }, nameof(Inverted)); }
    public bool Muted { get => settings.Muted || busRouteUnavailable; set => SetParams(settings with { Muted = value }, nameof(Muted)); }
    public bool Bypassed { get => settings.Bypassed; set => SetParams(settings with { Bypassed = value }, nameof(Bypassed)); }

    public int ColorIndex
    {
        get => settings.ColorIndex;
        set => Apply(settings with { ColorIndex = NormalizeColor(value) }, nameof(ColorIndex), nameof(Color));
    }

    public string Color => MeterMath.ChannelColors[ColorIndex];
    public SIChainMeter? Meter { get => meter; private set => SetProperty(ref meter, value); }
    public SIPeakHold? PeakHold { get => peakHold; private set => SetProperty(ref peakHold, value); }

    public void ResetClips() => engine.ResetChainClips(Id);
    public bool ResetPeaks(uint mask = NativeConstants.SI_PEAK_RESET_BOTH) => engine.ResetChainPeaks(Id, mask);

    internal static float ClampTrim(float value) => float.IsFinite(value) ? Math.Clamp(value, -24, 12) : 0;
    internal static float ClampMix(float value) => float.IsFinite(value) ? Math.Clamp(value, 0, 1) : 1;
    internal static int NormalizeColor(int value)
    {
        var count = MeterMath.ChannelColors.Count;
        return ((value % count) + count) % count;
    }

    private void SetParams(SessionChain next, string property)
    {
        if (property == nameof(Muted) && !next.Muted && busRouteUnavailable)
        {
            warn($"{Name}: the saved bus route must be restored before this channel can be unmuted.");
            return;
        }
        if (next == settings)
            return;
        if (!ApplyEngineParams(next, busRouteUnavailable))
        {
            warn($"{Name}: could not apply channel settings.");
            return;
        }
        Apply(next, property);
    }

    internal bool RestoreParams(bool muteUntilRouted)
    {
        busRouteUnavailable = muteUntilRouted;
        return ApplyEngineParams(settings, muteUntilRouted);
    }

    private bool ApplyEngineParams(SessionChain next, bool forceMute) =>
        engine.SetChainParams(Id, next.Trim, next.Inverted, next.Muted || forceMute, next.Bypassed, next.Mix);

    private void Apply(SessionChain next, params string[] properties)
    {
        if (next == settings)
            return;
        settings = next;
        foreach (var property in properties)
            Notify(property);
        changed();
    }

    internal void UpdateAfterRemoval(int removedIndex)
    {
        var target = settings.OutputBusIndex;
        if (target is null || target < removedIndex)
            return;

        if (target == removedIndex)
        {
            settings = settings with { OutputBusIndex = null, Muted = true };
            busRouteUnavailable = false;
            Notify(nameof(Muted));
        }
        else
            settings = settings with { OutputBusIndex = target - 1 };
    }

    internal void Poll()
    {
        Meter = engine.PollChainMeter(Id);
        PeakHold = engine.GetChainPeakHold(Id);
    }

    internal SessionChain Capture(Action<string> warning)
    {
        // Preserve entries from files with more slots than this engine can address, or duplicate indices.
        var slots = Slots.Select(slot => slot.Capture(message => warning($"{Name}: {message}")))
            .OfType<SessionSlot>().ToList();
        var captured = slots.Select(slot => slot.Index).ToHashSet();
        var seen = new HashSet<int>();
        slots.AddRange(settings.Slots.Where(slot => slot.Index < 0 || slot.Index >= Slots.Count
            || (!seen.Add(slot.Index) && captured.Contains(slot.Index))));
        return settings with { Slots = slots.OrderBy(slot => slot.Index).ToArray() };
    }

    internal void CommitSaved(SessionChain chain)
    {
        settings = chain;
        foreach (var slot in Slots)
            slot.CommitSaved(chain.Slots.FirstOrDefault(saved => saved.Index == slot.Index));
    }
}
