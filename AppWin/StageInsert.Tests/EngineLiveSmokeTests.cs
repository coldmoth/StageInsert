using System.Runtime.InteropServices;
using StageInsert.Interop;
using Xunit;

namespace StageInsert.Tests;

public sealed class EngineLiveSmokeTests
{
    [NativeEngineFact]
    public void CreatesEngineAndManagesChain()
    {
        var dllPath = NativeEngineFactAttribute.FindDll();
        Assert.True(File.Exists(dllPath),
            "StageInsertEngine.dll is required. Put it beside the test assembly or set STAGEINSERT_ENGINE_DLL_DIR.");

        NativeLibrary.SetDllImportResolver(typeof(EngineClient).Assembly, (name, _, _) =>
            name == "StageInsertEngine"
                ? NativeLibrary.Load(dllPath, typeof(EngineClient).Assembly, DllImportSearchPath.UseDllDirectoryForDependencies)
                : 0);

        using var engine = new EngineClient();
        var chain = engine.AddChain("Smoke test", false, -1, -1);
        Assert.True(chain > 0);
        try
        {
            Assert.True(engine.SetChainName(chain, "Smoke test μ"));
            Assert.True(engine.SetChainRouting(chain, true, -1, -1));
            Assert.True(engine.SetChainParams(chain, -3, inverted: true, muted: false, bypassed: false, mix: 0.5f));
            Assert.NotNull(engine.PollChainMeter(chain));
            Assert.NotNull(engine.GetAudioStatus());
        }
        finally
        {
            Assert.True(engine.RemoveChain(chain));
        }
        Assert.Null(engine.PollChainMeter(chain));
    }
}

public sealed class NativeEngineFactAttribute : FactAttribute
{
    public NativeEngineFactAttribute()
    {
        if (Environment.GetEnvironmentVariable("STAGEINSERT_REQUIRE_NATIVE_TESTS") != "1" && !File.Exists(FindDll()))
            Skip = "StageInsertEngine.dll is unavailable.";
    }

    internal static string FindDll()
    {
        const string dllName = "StageInsertEngine.dll";
        var configuredDirectory = Environment.GetEnvironmentVariable("STAGEINSERT_ENGINE_DLL_DIR");
        if (!string.IsNullOrWhiteSpace(configuredDirectory))
        {
            var configuredPath = Path.GetFullPath(Path.Combine(configuredDirectory, dllName));
            if (File.Exists(configuredPath))
                return configuredPath;
        }
        return Path.Combine(AppContext.BaseDirectory, dllName);
    }
}
