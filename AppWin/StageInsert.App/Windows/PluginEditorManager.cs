using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Threading;
using StageInsert.Core.ViewModels;
using StageInsert.Interop;

namespace StageInsert.App.Windows;

internal sealed class PluginEditorManager : IDisposable
{
    private readonly MainWindow owner;
    private readonly IEngineClient engine;
    private readonly Action<string> warn;
    private readonly Dictionary<ulong, PluginEditorHostWindow> windows = [];
    private readonly List<ulong> activationOrder = [];

    internal PluginEditorManager(MainWindow owner, IEngineClient engine, Action<string> warn)
    {
        this.owner = owner;
        this.engine = engine;
        this.warn = warn;
        engine.SetEditorBoundsCallback((id, width, height) =>
        {
            owner.Dispatcher.InvokeAsync(() =>
            {
                if (windows.TryGetValue(id, out var window))
                    window.EditorBoundsChanged(width, height);
            }, DispatcherPriority.Normal);
        });
        ComponentDispatcher.ThreadFilterMessage += FilterEditorKey;
    }

    internal void Open(ChainViewModel chain, SlotViewModel slot)
    {
        var instance = slot.InstanceId;
        if (instance == 0 || !slot.HasEditor)
        {
            warn($"{slot.Name} has no available plug-in editor.");
            return;
        }
        if (windows.TryGetValue(instance, out var existing))
        {
            if (existing.WindowState == WindowState.Minimized)
                existing.WindowState = WindowState.Normal;
            existing.Activate();
            return;
        }
        var window = new PluginEditorHostWindow(owner, engine, chain, slot, instance, warn);
        windows.Add(instance, window);
        activationOrder.Add(instance);
        window.Activated += (_, _) =>
        {
            activationOrder.Remove(instance);
            activationOrder.Add(instance);
        };
        window.Closed += (_, _) =>
        {
            windows.Remove(instance);
            activationOrder.Remove(instance);
        };
        try { window.Show(); }
        catch (Win32Exception error)
        {
            window.Close();
            warn(error.Message);
        }
    }

    internal void Close(ulong id)
    {
        if (windows.TryGetValue(id, out var window))
            window.Close();
    }

    internal bool CloseFrontmost()
    {
        if (activationOrder.Count == 0)
            return false;
        Close(activationOrder[^1]);
        return true;
    }

    internal void CloseChain(ChainViewModel chain)
    {
        foreach (var window in windows.Values.Where(window => window.Chain == chain).ToArray())
            window.Close();
    }

    internal void CloseRemovedChains(IEnumerable<ChainViewModel> live)
    {
        foreach (var window in windows.Values.Where(window => !live.Contains(window.Chain)).ToArray())
            window.Close();
    }

    internal void CloseAll()
    {
        foreach (var window in windows.Values.ToArray())
            window.Close();
    }

    internal void RefreshTelemetry()
    {
        foreach (var window in windows.Values)
            window.RefreshTelemetry();
    }

    private void FilterEditorKey(ref MSG message, ref bool handled)
    {
        const int keyDown = 0x0100;
        const int escape = 0x1B;
        if (handled || message.message != keyDown || message.wParam != escape)
            return;

        foreach (var window in windows.Values)
        {
            var hwnd = new WindowInteropHelper(window).Handle;
            if (hwnd == 0 || (message.hwnd != hwnd && !IsChild(hwnd, message.hwnd)))
                continue;
            handled = true;
            if ((message.lParam.ToInt64() & (1L << 30)) == 0)
                owner.Dispatcher.InvokeAsync(() => Close(window.InstanceId), DispatcherPriority.Input);
            return;
        }
    }

    public void Dispose()
    {
        ComponentDispatcher.ThreadFilterMessage -= FilterEditorKey;
        engine.SetEditorBoundsCallback(null);
        CloseAll();
    }

    [DllImport("user32.dll", ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool IsChild(nint parent, nint child);
}
