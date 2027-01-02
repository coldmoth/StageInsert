using Microsoft.Win32.SafeHandles;

namespace StageInsert.Interop;

public sealed class EngineHandle : SafeHandleZeroOrMinusOneIsInvalid
{
    internal EngineHandle(nint engine) : base(ownsHandle: true) => SetHandle(engine);

    internal SIEditorBoundsCallback? EditorBoundsCallback { get; set; }

    protected override bool ReleaseHandle()
    {
        NativeMethods.si_engine_destroy(handle);
        GC.KeepAlive(EditorBoundsCallback);
        return true;
    }
}
