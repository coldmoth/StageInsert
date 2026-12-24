import SwiftUI

enum Desk {
    static let canvas = color(0x0E1013)
    enum Radius {
        static let control: CGFloat = 4
        static let slot: CGFloat = 4
        static let card: CGFloat = 5
    }

    static let bay = color(0x111418)
    static let surface = color(0x16191E)
    static let control = color(0x1F232A)
    static let active = color(0x282D36)
    static let border = color(0x2A2F38)
    static let text = color(0xE6E9EF)
    static let muted = color(0x555D6B)
    static let secondary = color(0x8B93A1)
    static let green = color(0x2FD170)
    static let amber = color(0xF0B429)
    static let red = color(0xF2495C)
    static let blue = color(0x4A9EFF)
    static let label = Font.system(size: 10, weight: .semibold)
    static let number = Font.system(size: 10, design: .monospaced)
    static let hairline = 1 / max(NSScreen.main?.backingScaleFactor ?? 1, 1)

    static func color(_ rgb: UInt32) -> Color {
        Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
              blue: Double(rgb & 255) / 255)
    }

    static func db(_ value: Float) -> String { String(format: "%+.1f dB", value) }
    static func ms(_ value: Float) -> String { String(format: "%.2f ms", value) }
    static func samples(_ value: Int32) -> String { "\(value) smp" }
    static func rate(_ value: Double) -> String {
        let frequency = (value / 1000).formatted(.number.precision(.fractionLength(1...3)).grouping(.never))
        return "\(frequency) kHz"
    }
}

struct DeskButton: ButtonStyle {
    var signal: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        DeskButtonBody(configuration: configuration, signal: signal)
    }
}

private struct DeskButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let signal: Color?
    @State private var hovered = false

    private var background: Color {
        if let signal {
            return configuration.isPressed ? signal.opacity(0.24) : hovered ? signal.opacity(0.16) : Desk.control
        }
        return configuration.isPressed || hovered ? Desk.active : Desk.control
    }

    var body: some View {
        configuration.label
            .font(Desk.label.monospacedDigit())
            .foregroundStyle(signal ?? (hovered ? Desk.text : Desk.secondary))
            .padding(.horizontal, 7)
            .frame(minHeight: 24)
            .background(background, in: RoundedRectangle(cornerRadius: Desk.Radius.control))
            .overlay {
                if let signal {
                    RoundedRectangle(cornerRadius: Desk.Radius.control)
                        .strokeBorder(signal.opacity(0.65), lineWidth: Desk.hairline)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

struct DeskDivider: View {
    var body: some View {
        Rectangle().fill(Desk.border).frame(height: Desk.hairline)
    }
}

struct DeskRemoveButton: View {
    let size: CGFloat
    let title: String
    var backdrop: Color = .clear
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(hovered ? Desk.red : Desk.secondary)
                .frame(width: size, height: size)
                .background {
                    RoundedRectangle(cornerRadius: Desk.Radius.control)
                        .fill(backdrop)
                        .overlay {
                            if hovered {
                                RoundedRectangle(cornerRadius: Desk.Radius.control)
                                    .fill(Desk.red.opacity(0.18))
                            }
                        }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(title)
        .help(title)
    }
}
