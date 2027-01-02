using System.Reflection;
using System.Runtime.InteropServices;
using System.Windows;
using StageInsert.Interop;

namespace StageInsert.App;

public partial class App : Application
{
    private static readonly Lazy<nint> NativeEngine = new(() =>
    {
        var candidates = new[]
        {
            System.IO.Path.GetDirectoryName(Environment.ProcessPath),
            AppContext.BaseDirectory
        };
        foreach (var dir in candidates)
        {
            if (string.IsNullOrEmpty(dir))
                continue;
            var dllPath = System.IO.Path.Combine(dir, "StageInsertEngine.dll");
            if (NativeLibrary.TryLoad(dllPath, out var handle))
                return handle;
        }
        return 0;
    });
    private IEngineClient? engine;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        try
        {
            // Single-file deployments keep the native engine beside the executable.
            NativeLibrary.SetDllImportResolver(typeof(EngineClient).Assembly, ResolveEngine);
            engine = new EngineClient();
            MainWindow = new MainWindow(engine);
            MainWindow.Show();
        }
        catch (Exception error) when (error is DllNotFoundException or BadImageFormatException
            or EntryPointNotFoundException or InvalidOperationException)
        {
            MessageBox.Show($"StageInsert could not start.\n\n{error.Message}", "StageInsert",
                MessageBoxButton.OK, MessageBoxImage.Error);
            Shutdown(1);
        }
    }

    private static nint ResolveEngine(string name, Assembly assembly, DllImportSearchPath? searchPath) =>
        name == "StageInsertEngine" ? NativeEngine.Value : 0;

    protected override void OnExit(ExitEventArgs e)
    {
        engine?.Dispose();
        base.OnExit(e);
    }
}
