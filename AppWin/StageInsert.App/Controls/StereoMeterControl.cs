using System.Diagnostics;
using System.Globalization;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using StageInsert.Core.Audio;

namespace StageInsert.App.Controls;

public sealed class StereoMeterControl : FrameworkElement
{
    private static readonly Typeface Digits = new("Consolas");
    private static readonly Typeface Labels = new("Segoe UI");
    private static readonly double AmberStart = MeterMath.DbToNormalized(-12);
    private static readonly double RedStart = MeterMath.DbToNormalized(-1);
    private readonly FallingPeak left = new();
    private readonly FallingPeak right = new();
    private readonly Pen peakLine;
    private readonly Brush green;
    private readonly Brush amber;
    private readonly Brush red;
    private readonly Brush track;
    private readonly Brush secondary;
    private readonly Brush text;
    private long lastFrame;
    private float latchedDb = float.NegativeInfinity;
    private bool stereo;
    private bool clipped;
    private FormattedText? reading;
    private FormattedText? caption;
    private FormattedText? clipText;
    private double textDpi;

    public StereoMeterControl()
    {
        Focusable = true;
        green = (Brush)FindResource("Green");
        amber = (Brush)FindResource("Amber");
        red = (Brush)FindResource("Red");
        track = (Brush)FindResource("Control");
        secondary = (Brush)FindResource("Secondary");
        text = (Brush)FindResource("Text");
        peakLine = new Pen(text, 1);
        peakLine.Freeze();
    }

    public string Label { get; set; } = "";
    public event Action? ResetRequested;

    internal void UpdateLevels(float l, float r, bool isStereo, float latched, bool isClipped)
    {
        var now = Stopwatch.GetTimestamp();
        var elapsed = lastFrame == 0 ? 0 : Stopwatch.GetElapsedTime(lastFrame, now).TotalSeconds;
        lastFrame = now;
        left.Update(l, elapsed);
        right.Update(isStereo ? r : 0, elapsed);
        stereo = isStereo;
        var db = MeterMath.LinearToDb(latched);
        // Keep the text cached at the displayed tenth of a dB.
        db = MathF.Round(db, 1);
        if (db != latchedDb || clipped != isClipped)
        {
            latchedDb = db;
            clipped = isClipped;
            reading = null;
        }
        InvalidateVisual();
    }

    internal void Reset()
    {
        left.Reset();
        right.Reset();
        latchedDb = float.NegativeInfinity;
        clipped = false;
        reading = null;
        InvalidateVisual();
    }

    protected override void OnRender(DrawingContext dc)
    {
        base.OnRender(dc);
        dc.DrawRectangle(Brushes.Transparent, null, new Rect(RenderSize));
        var dpi = VisualTreeHelper.GetDpi(this).PixelsPerDip;
        if (dpi != textDpi)
        {
            textDpi = dpi;
            caption = null;
            reading = null;
            clipText = null;
        }
        caption ??= Format(Label, Labels, 10, secondary);
        reading ??= Format(MeterMath.FormatDb(latchedDb).Replace(" dB", " dBFS"), Digits, 10,
            clipped ? red : latchedDb >= -3 ? amber : text);
        clipText ??= Format("CLIP", Labels, 9, red);
        var visibleClip = clipped ? clipText : null;

        var width = Math.Max(0, ActualWidth - 29 - 86);
        var center = ActualHeight / 2;
        DrawBar(dc, left, 29, center - (stereo ? 6 : 2), width);
        if (stereo)
            DrawBar(dc, right, 29, center + 2, width);

        dc.DrawText(caption, new Point(2, center - caption.Height / 2));
        dc.DrawText(reading, new Point(ActualWidth - reading.Width - 2,
            clipped ? center - reading.Height : center - reading.Height / 2));
        if (visibleClip is not null)
            dc.DrawText(visibleClip, new Point(ActualWidth - visibleClip.Width - 2, center));

        if (IsKeyboardFocused)
            dc.DrawRectangle(null, peakLine, new Rect(0.5, 0.5, Math.Max(0, ActualWidth - 1), Math.Max(0, ActualHeight - 1)));
    }

    private FormattedText Format(string value, Typeface typeface, double size, Brush brush) =>
        new(value, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, typeface, size, brush, textDpi);

    private void DrawBar(DrawingContext dc, FallingPeak peak, double x, double y, double width)
    {
        const double height = 4;
        dc.DrawRectangle(track, null, new Rect(x, y, width, height));
        var active = MeterMath.DbToNormalized(peak.Level);
        DrawZone(green, 0, AmberStart);
        DrawZone(amber, AmberStart, RedStart);
        DrawZone(red, RedStart, 1);
        var held = MeterMath.DbToNormalized(peak.Held);
        if (held > 0)
        {
            var position = x + held * width;
            dc.DrawLine(peakLine, new Point(position, y), new Point(position, y + height));
        }

        void DrawZone(Brush brush, double start, double end)
        {
            var extent = Math.Min(active, end) - start;
            if (extent > 0)
                dc.DrawRectangle(brush, null, new Rect(x + start * width, y, extent * width, height));
        }
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        Focus();
        ResetRequested?.Invoke();
        e.Handled = true;
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        if (e.Key is Key.Enter or Key.Space)
        {
            ResetRequested?.Invoke();
            e.Handled = true;
        }
        base.OnKeyDown(e);
    }

    protected override void OnIsKeyboardFocusedChanged(DependencyPropertyChangedEventArgs e)
    {
        base.OnIsKeyboardFocusedChanged(e);
        InvalidateVisual();
    }

    private sealed class FallingPeak
    {
        public float Level { get; private set; } = -60;
        public float Held { get; private set; } = -60;
        private double remaining;

        public void Update(float amplitude, double elapsed)
        {
            Level = Math.Clamp(MeterMath.LinearToDb(amplitude), -60, 6);
            if (Level >= Held)
            {
                Held = Level;
                remaining = 0.7;
                return;
            }

            var fallingTime = Math.Max(0, elapsed - remaining);
            remaining = Math.Max(0, remaining - elapsed);
            Held = Math.Max(Level, Held - (float)(32 * fallingTime));
        }

        public void Reset()
        {
            Level = Held = -60;
            remaining = 0;
        }
    }
}
