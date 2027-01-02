using System.ComponentModel;
using System.Windows;
using System.Windows.Media;
using System.Windows.Threading;
using StageInsert.Core.ViewModels;
using StageInsert.Interop;

namespace StageInsert.App.Windows;

public partial class PluginEditorHostWindow : Window
{
    private readonly IEngineClient engine;
    private readonly SlotViewModel slot;
    private readonly Action<string> warn;
    private bool open;
    private bool applyingBounds;
    private bool resizeQueued;
    private SIEditorGeometry geometry;
    private (int Width, int Height) editorSize;

    internal PluginEditorHostWindow(MainWindow owner, IEngineClient engine, ChainViewModel chain, SlotViewModel slot,
        ulong instanceId, Action<string> warn)
    {
        this.engine = engine;
        this.slot = slot;
        this.warn = warn;
        Chain = chain;
        InstanceId = instanceId;
        Owner = owner;
        InitializeComponent();
        DarkTitleBar.Attach(this);
        DataContext = slot;
        Loaded += OpenEditor;
        NativeHost.Destroying += CloseNative;
        Chain.PropertyChanged += ChainChanged;
        UpdateTitle();
    }

    internal ChainViewModel Chain { get; }
    internal ulong InstanceId { get; }
    internal nint ChildHandle => NativeHost.Handle;

    private void ChainChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(ChainViewModel.Name))
            UpdateTitle();
    }

    private void UpdateTitle() => Title = EditorName.Text = $"{Chain.Name} : {slot.Name}";

    private void OpenEditor(object sender, RoutedEventArgs e)
    {
        Loaded -= OpenEditor;
        if (NativeHost.Handle == 0 || slot.InstanceId != InstanceId
            || engine.OpenSlotEditor(Chain.Id, slot.Index, NativeHost.Handle) is not { } dimensions)
        {
            warn($"Could not open the editor for {slot.Name}.");
            Close();
            return;
        }

        open = true;
        geometry = engine.GetEditorGeometry(InstanceId) ?? new SIEditorGeometry
        {
            width = dimensions.Width, height = dimensions.Height
        };
        ApplyBounds((geometry.width, geometry.height));
        RefreshTelemetry();
    }

    internal void RefreshTelemetry()
    {
        if (!open || engine.GetSlotInfo(Chain.Id, slot.Index) is not { } info)
            return;
        Latency.Text = $"{info.LatencyMs:0.00} ms";
        Latency.ToolTip = $"{info.LatencySamples} samples";
    }

    internal void EditorBoundsChanged(int width, int height)
    {
        if (!open || engine.GetEditorGeometry(InstanceId) is not { } current)
            return;
        geometry = current;
        // A later native resize can supersede an already-queued notification.
        ApplyBounds(current.width > 0 && current.height > 0 ? (current.width, current.height) : (width, height));
    }

    private (double X, double Y) EditorToWpfScale()
    {
        var wpf = VisualTreeHelper.GetDpi(NativeHost);
        var native = NativeHost.NativeScale;
        // JUCE exposes logical editor bounds. Both the native peer and WPF scale their own units.
        return (native / wpf.DpiScaleX, native / wpf.DpiScaleY);
    }

    private void ApplyBounds((int Width, int Height) size)
    {
        if (size.Width <= 0 || size.Height <= 0)
            return;
        applyingBounds = true;
        try
        {
            editorSize = size;
            var scale = EditorToWpfScale();
            var width = size.Width * scale.X;
            var height = size.Height * scale.Y;
            if (geometry.resizable == 0)
            {
                ResizeMode = ResizeMode.NoResize;
                NativeHost.Width = width;
                NativeHost.Height = height;
                return;
            }

            var chromeWidth = Math.Max(0, ActualWidth - NativeHost.ActualWidth);
            var chromeHeight = Math.Max(0, ActualHeight - NativeHost.ActualHeight);
            MaxWidth = MaxHeight = double.PositiveInfinity;
            MinWidth = chromeWidth + Math.Max(1, geometry.min_width) * scale.X;
            MinHeight = chromeHeight + Math.Max(1, geometry.min_height) * scale.Y;
            if (geometry.max_width > 0)
                MaxWidth = Math.Max(MinWidth, chromeWidth + geometry.max_width * scale.X);
            if (geometry.max_height > 0)
                MaxHeight = Math.Max(MinHeight, chromeHeight + geometry.max_height * scale.Y);
            SizeToContent = SizeToContent.Manual;
            Width = chromeWidth + width;
            Height = chromeHeight + height;
            NativeHost.Width = NativeHost.Height = double.NaN;
        }
        finally
        {
            Dispatcher.InvokeAsync(() => applyingBounds = false, DispatcherPriority.Loaded);
        }
    }

    private void HostSizeChanged(object sender, SizeChangedEventArgs e)
    {
        if (!open || applyingBounds || resizeQueued || geometry.resizable == 0)
            return;
        resizeQueued = true;
        Dispatcher.InvokeAsync(ResizeEditorToHost, DispatcherPriority.Background);
    }

    private void ResizeEditorToHost()
    {
        resizeQueued = false;
        if (!open || applyingBounds || WindowState != WindowState.Normal)
            return;
        var scale = EditorToWpfScale();
        var requested = ((int)Math.Round(NativeHost.ActualWidth / scale.X),
            (int)Math.Round(NativeHost.ActualHeight / scale.Y));
        if ((Math.Abs(requested.Item1 - editorSize.Width) <= 1 && Math.Abs(requested.Item2 - editorSize.Height) <= 1)
            || requested.Item1 <= 0 || requested.Item2 <= 0)
            return;

        applyingBounds = true;
        (int Width, int Height)? actual;
        try { actual = engine.SetEditorSize(InstanceId, requested.Item1, requested.Item2); }
        finally { applyingBounds = false; }
        if (actual is not { } size)
            return;
        if (size == requested)
            editorSize = size;
        else
            ApplyBounds(size);
    }

    protected override void OnDpiChanged(DpiScale oldDpi, DpiScale newDpi)
    {
        base.OnDpiChanged(oldDpi, newDpi);
        Dispatcher.InvokeAsync(() =>
        {
            if (open)
                ApplyBounds(editorSize);
        }, DispatcherPriority.Loaded);
    }

    protected override void OnClosing(CancelEventArgs e)
    {
        base.OnClosing(e);
        if (!e.Cancel)
            CloseNative();
    }

    protected override void OnClosed(EventArgs e)
    {
        Chain.PropertyChanged -= ChainChanged;
        CloseNative();
        NativeHost.Dispose();
        base.OnClosed(e);
    }

    private void CloseNative()
    {
        if (!open)
            return;
        open = false;
        engine.CloseEditorByInstance(InstanceId);
    }
}
