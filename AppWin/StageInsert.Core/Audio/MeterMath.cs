using System.Globalization;

namespace StageInsert.Core.Audio;

public static class MeterMath
{
    public static IReadOnlyList<string> ChannelColors { get; } = Array.AsReadOnly(new[]
    {
        "#3B82F6", "#06B6D4", "#10B981", "#84CC16", "#F59E0B",
        "#F97316", "#EF4444", "#EC4899", "#8B5CF6", "#64748B"
    });

    public static float LinearToDb(float amplitude) =>
        float.IsFinite(amplitude) && amplitude > 0 ? 20 * MathF.Log10(amplitude) : float.NegativeInfinity;

    public static string FormatDb(float db) => float.IsFinite(db)
        ? db.ToString("+0.0;-0.0;0.0", CultureInfo.InvariantCulture) + " dB"
        : "−∞ dB";

    public static float DbToNormalized(float db) =>
        float.IsNaN(db) ? 0 : (Math.Clamp(db, -60, 6) + 60) / 66;
}
