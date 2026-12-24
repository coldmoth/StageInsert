import SwiftUI

struct ShortcutsReferenceView: View {
    let onClose: () -> Void

    private struct Entry {
        let keys: [String]
        let action: String

        init(_ keys: String..., action: String) {
            self.keys = keys
            self.action = action
        }
    }

    private static let session: [Entry] = [
        .init("⌘N", action: "New Session"),
        .init("⌘O", action: "Open Session"),
        .init("⌘S", action: "Save"),
        .init("⇧⌘S", action: "Save As"),
        .init("⌘Z", action: "Undo"),
        .init("⇧⌘Z", action: "Redo"),
        .init("⌘F", action: "Find Channel / Plugin"),
        .init("⌘G", "⇧⌘G", action: "Next / Previous Match"),
        .init("⌘,", action: "Settings"),
        .init("⌘/", action: "Shortcuts Reference"),
    ]

    private static let viewAndWindows: [Entry] = [
        .init("⌘M", action: "I/O Matrix"),
        .init("⌥⌘K", action: "Cue Sidebar"),
        .init("⌥⌘M", action: "Master Meters Sidebar"),
        .init("⌥⌘W", action: "Close All Plugin Windows"),
        .init("⌘=", "⌘-", "⌘0", action: "Strip Size / Reset"),
        .init("⇧⌘P", action: "Toggle Plugin Previews"),
        .init("⇧⌘R", action: "Reset All Peak Holds"),
    ]

    private static let channels: [Entry] = [
        .init("⇧⌘B", action: "New Summing Bus"),
        .init("⌘L", action: "Link / Unlink Selected"),
        .init("M", action: "Toggle Mute"),
        .init("B", action: "Toggle Chain Bypass"),
        .init("D", action: "Duplicate Selected"),
        .init("⌫", action: "Delete Selected"),
        .init("Esc", action: "Clear Selection / Close Overlay"),
        .init("Click", "⌘+Click", "⇧+Click", action: "Select / Multi / Range"),
        .init("Double-Click Canvas", action: "Add Chain"),
        .init("Double-Click Name", action: "Inline Rename"),
        .init("Drag Header", action: "Reorder Channel"),
    ]

    private static let mixAndSafety: [Entry] = [
        .init("⇧+Drag", action: "Fine Trim / Mix (1:10)"),
        .init("⌥+Click", action: "Reset Trim / Mix · Exclusive PFL · Slot Power Off · Reset All Peaks"),
        .init("Double-Click Value", action: "Inline Numeric Trim / Mix"),
        .init("⌥+Drag", action: "Copy Slot (with state)"),
        .init("⇧⌘L", action: "Toggle Show Mode"),
        .init("⇧⌘K", action: "Capture Snapshot"),
        .init("⌥⌘[", "⌥⌘]", action: "Previous / Next Snapshot"),
        .init("⌥⌘P", action: "Clear All PFL"),
    ]

    var body: some View {
        let card = RoundedRectangle(cornerRadius: Desk.Radius.card)
        VStack(spacing: 0) {
            header
            DeskDivider()
            ScrollView {
                HStack(alignment: .top, spacing: 16) {
                    VStack(spacing: 16) {
                        section("Session & Edit", entries: Self.session)
                        section("View & Windows", entries: Self.viewAndWindows)
                    }
                    VStack(spacing: 16) {
                        section("Channels & Selection", entries: Self.channels)
                        section("Mix, Slots & Live Safety", entries: Self.mixAndSafety)
                    }
                }
                .padding(12)
            }
        }
        .frame(width: 580, height: 500)
        .background(Desk.surface, in: card)
        .clipShape(card)
        .overlay {
            card.strokeBorder(Desk.border, lineWidth: Desk.hairline)
                .allowsHitTesting(false)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("KEYBOARD SHORTCUTS & GESTURES")
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.7)
                .foregroundStyle(Desk.secondary)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Text("Esc")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Desk.secondary)
            DeskRemoveButton(size: 28, title: "Close Shortcuts Reference", action: onClose)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
    }

    private func section(_ title: String, entries: [Entry]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Desk.secondary)
                .accessibilityAddTraits(.isHeader)
            DeskDivider()
            ForEach(entries, id: \.action) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    HStack(spacing: 3) {
                        ForEach(entry.keys, id: \.self) { key in
                            keycap(key)
                        }
                    }
                    .fixedSize()
                    Text(entry.action)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Desk.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(minHeight: 20)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func keycap(_ key: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 3)
        return Text(key)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(Desk.text)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(Desk.control, in: shape)
            .overlay {
                shape.strokeBorder(Desk.border, lineWidth: Desk.hairline)
            }
    }
}
