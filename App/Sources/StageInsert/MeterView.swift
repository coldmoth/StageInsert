import SwiftUI

@MainActor
final class MeterState: ObservableObject {
    @Published private(set) var peaks = [Float(-60), -60]
    @Published private(set) var holds = [Float(-60), -60]
    @Published private(set) var clipped = false
    @Published private(set) var maximum: Float = 0
    private var holdUntil = [TimeInterval](repeating: 0, count: 2)
    private var lastTime: TimeInterval?

    func update(_ left: Float, _ right: Float, maximum: Float, clipped: Bool, now: TimeInterval) {
        let elapsed = Float(max(0, now - (lastTime ?? now)))
        lastTime = now
        var nextPeaks = peaks
        var nextHolds = holds
        for (index, amplitude) in [left, right].enumerated() {
            let db = amplitude.isFinite && amplitude > 0 ? min(0, max(-60, 20 * log10(amplitude))) : -60
            nextPeaks[index] = max(db, peaks[index] - 48 * elapsed)
            if db >= holds[index] {
                nextHolds[index] = db
                holdUntil[index] = now + 0.7
            } else if now > holdUntil[index] {
                nextHolds[index] = max(db, holds[index] - 22 * elapsed)
            }
        }
        if peaks != nextPeaks { peaks = nextPeaks }
        if holds != nextHolds { holds = nextHolds }
        if self.maximum != maximum { self.maximum = maximum }
        if self.clipped != clipped { self.clipped = clipped }
    }
}

struct MeterView: View {
    @ObservedObject var state: MeterState
    let label: String
    let stereo: Bool
    var horizontal = false
    let reset: () -> Void
    var resetAll: (() -> Void)? = nil
    private let ticks = [-6, -12, -24, -48]

    var body: some View {
        if horizontal {
            HStack(spacing: 4) {
                Text(label).frame(width: 32, alignment: .leading)
                bars.frame(height: 18)
                readout.frame(width: 62)
            }.font(Desk.label)
        } else {
            VStack(spacing: 4) {
                Text(label).font(Desk.label)
                readout.frame(width: 51)
                HStack(spacing: 2) {
                    bars.frame(width: 26, height: 150)
                    GeometryReader { proxy in
                        ForEach(ticks, id: \.self) { db in
                            Text("\(db)")
                                .font(.system(size: 8, design: .monospaced).monospacedDigit())
                                .foregroundStyle(Desk.secondary)
                                .position(x: proxy.size.width / 2, y: -CGFloat(db) / 60 * proxy.size.height)
                        }
                    }
                    .frame(width: 17, height: 150)
                    .accessibilityHidden(true)
                }
            }
        }
    }

    private var readout: some View {
        let db = state.maximum > 0 ? 20 * log10(state.maximum) : -Float.infinity
        let clip = state.clipped || db >= 0
        let value = db.isFinite ? String(format: db > 0 ? "+%.1f" : "%.1f", db) : "−∞"
        return Button {
            if NSEvent.modifierFlags.contains(.option), let resetAll {
                resetAll()
            } else {
                reset()
            }
        } label: {
            VStack(spacing: 0) {
                Text(value).font(.system(size: 12, weight: .medium).monospacedDigit())
                Text("CLIP").font(.system(size: 9, weight: .bold)).opacity(clip ? 1 : 0)
            }
            .foregroundStyle(clip ? Desk.red : db >= -3 ? Desk.amber : Desk.text)
            .frame(maxWidth: .infinity, minHeight: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Reset \(label) peak, \(value) dBFS")
        .help("Click to reset \(label) peak. Option-click to reset all peaks.")
    }

    private var bars: some View {
        Canvas { context, size in
            let count = stereo ? 2 : 1
            let length = horizontal ? size.width : size.height
            let cross = horizontal ? size.height : size.width
            let width = (cross - CGFloat(count - 1) * 2) / CGFloat(count)

            for channel in 0..<count {
                let offset = CGFloat(channel) * (width + 2)
                func rect(_ low: CGFloat, _ high: CGFloat) -> CGRect {
                    horizontal
                        ? CGRect(x: low, y: offset, width: high - low, height: width)
                        : CGRect(x: offset, y: length - high, width: width, height: high - low)
                }
                func position(_ db: Float) -> CGFloat { CGFloat((db + 60) / 60) * length }

                context.fill(Path(rect(0, length)), with: .color(Desk.control))
                for (low, high, color): (Float, Float, Color) in [
                    (-60, -12, Desk.green), (-12, -3, Desk.amber), (-3, 0, Desk.red)
                ] where state.peaks[channel] > low {
                    context.fill(Path(rect(position(low), position(min(high, state.peaks[channel])))), with: .color(color))
                }
                if !horizontal {
                    for db in ticks {
                        let tick = position(Float(db))
                        context.fill(Path(rect(tick, tick + Desk.hairline)), with: .color(Desk.muted.opacity(0.7)))
                    }
                }
                if state.holds[channel] > -60 {
                    let end = max(1, position(state.holds[channel]))
                    context.fill(Path(rect(end - 1, end)), with: .color(Desk.text))
                }
            }
        }
        .accessibilityLabel("\(label) peak")
        .accessibilityValue(Desk.db(state.peaks.prefix(stereo ? 2 : 1).max() ?? -60))
    }
}
