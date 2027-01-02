using System.Text;

namespace StageInsert.Interop;

public static unsafe class Utf8Fixed
{
    public static string Read(byte* ptr, int maxLen)
    {
        ArgumentOutOfRangeException.ThrowIfNegative(maxLen);
        if (ptr == null || maxLen == 0)
            return string.Empty;
        var bytes = new ReadOnlySpan<byte>(ptr, maxLen);
        var end = bytes.IndexOf((byte)0);
        return Encoding.UTF8.GetString(end < 0 ? bytes : bytes[..end]);
    }
}
