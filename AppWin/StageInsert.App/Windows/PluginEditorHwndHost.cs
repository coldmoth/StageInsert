using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Windows.Interop;

namespace StageInsert.App.Windows;

public sealed class PluginEditorHwndHost : HwndHost
{
    internal event Action? Destroying;

    internal double NativeScale
    {
        get
        {
            var dpi = Handle == 0 ? 0u : GetDpiForWindow(Handle);
            return dpi == 0 ? 1 : dpi / 96d;
        }
    }

    protected override HandleRef BuildWindowCore(HandleRef hwndParent)
    {
        const uint child = 0x40000000;
        const uint visible = 0x10000000;
        const uint clipChildren = 0x02000000;
        var handle = CreateWindowExW(0, "STATIC", null, child | visible | clipChildren,
            0, 0, 0, 0, hwndParent.Handle, 0, 0, 0);
        if (handle == 0)
            throw new Win32Exception(Marshal.GetLastWin32Error(), "Could not create the plug-in editor host.");
        return new HandleRef(this, handle);
    }

    protected override void DestroyWindowCore(HandleRef hwnd)
    {
        try { Destroying?.Invoke(); }
        finally { DestroyWindow(hwnd.Handle); }
    }

    [DllImport("user32.dll", ExactSpelling = true, CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern nint CreateWindowExW(uint exStyle, string className, string? windowName, uint style,
        int x, int y, int width, int height, nint parent, nint menu, nint instance, nint param);

    [DllImport("user32.dll", ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool DestroyWindow(nint hwnd);

    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern uint GetDpiForWindow(nint hwnd);
}
