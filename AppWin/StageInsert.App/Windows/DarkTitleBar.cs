using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;

namespace StageInsert.App.Windows;

internal static class DarkTitleBar
{
    internal static void Attach(Window window)
    {
        window.SourceInitialized += (_, _) =>
        {
            var handle = new WindowInteropHelper(window).Handle;
            var enabled = 1;
            const int useImmersiveDarkMode = 20;
            if (DwmSetWindowAttribute(handle, useImmersiveDarkMode, ref enabled, sizeof(int)) != 0)
                DwmSetWindowAttribute(handle, 19, ref enabled, sizeof(int));
        };
    }

    [DllImport("dwmapi.dll", ExactSpelling = true)]
    private static extern int DwmSetWindowAttribute(nint hwnd, int attribute, ref int value, int size);
}
