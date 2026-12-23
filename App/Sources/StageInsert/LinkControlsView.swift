import SwiftUI

struct ChannelLinkButton: View {
    let chain: Chain
    let engine: EngineController
    let linkGroup: ChannelLinkGroup?
    let isSelected: Bool
    let selectedCount: Int

    @State private var hovered = false
    @State private var showSettings = false
    @State private var tab = 0

    private var readyToLink: Bool { isSelected && selectedCount >= 2 }

    private var tint: Color {
        linkGroup?.color ?? (readyToLink ? Desk.blue : (hovered ? Desk.text : Desk.muted))
    }

    var body: some View {
        Button {
            if readyToLink || linkGroup != nil {
                engine.toggleChannelLink(for: chain)
            } else {
                openSettings()
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "link")
                if let linkGroup { Text(linkGroup.label) }
            }
            .font(Desk.label.monospacedDigit())
            .foregroundStyle(tint)
            .padding(.horizontal, 4)
            .frame(minWidth: 24, minHeight: 24)
            .background(hovered ? Desk.active : Desk.control)
            .overlay(Rectangle().strokeBorder(linkGroup?.color ?? Desk.border, lineWidth: Desk.hairline))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(linkGroup.map { "Link group \($0.label)" } ?? "Channel Link")
        .help(linkGroup.map { "Linked to \($0.label)" } ?? "Channel Link")
        .contextMenu {
            if selectedCount >= 2 {
                ForEach(engine.linkGroups) { group in
                    Button("Link Selected to \(group.label)") {
                        engine.setLinkGroup(group.index, members: engine.selectedChainIDs)
                    }
                }
            }
            if let group = linkGroup {
                if selectedCount >= 2 { Divider() }
                Button("Select Group \(group.label)") { engine.selectLinkGroup(group.index) }
                Button("Unlink This Channel") {
                    if let current = engine.linkGroup(for: chain.id) {
                        engine.setLinkGroup(current.index, members: current.memberIDs.subtracting([chain.id]))
                    }
                }
                Button("Clear Group \(group.label)") { engine.setLinkGroup(group.index, members: []) }
            }
            Button("Link Settings…", action: openSettings)
        }
        .popover(isPresented: $showSettings, arrowEdge: .bottom) {
            LinkSettingsPopover(engine: engine, selectedTab: $tab)
        }
    }

    private func openSettings() {
        tab = engine.linkGroup(for: chain.id)?.index ?? 0
        showSettings = true
    }
}

struct LinkSettingsPopover: View {
    @ObservedObject var engine: EngineController
    @Binding var selectedTab: Int

    private var group: ChannelLinkGroup { engine.linkGroups[selectedTab] }
    private var selectedCount: Int { engine.selectedChainIDs.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                ForEach(engine.linkGroups) { candidate in
                    Button { selectedTab = candidate.index } label: {
                        HStack(spacing: 4) {
                            Text(candidate.label).foregroundStyle(candidate.color)
                            if candidate.isActive {
                                Text("\(candidate.memberIDs.count)")
                                    .padding(.horizontal, 3)
                                    .background(Desk.canvas)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(DeskButton(signal: candidate.index == selectedTab ? candidate.color : nil))
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(candidate.color)
                            .opacity(candidate.index == selectedTab || candidate.isActive ? 1 : 0.35)
                            .frame(height: Desk.hairline)
                    }
                    .accessibilityAddTraits(candidate.index == selectedTab ? .isSelected : [])
                }
            }

            HStack(spacing: 4) {
                Button("Link Selected (\(selectedCount))") {
                    engine.setLinkGroup(selectedTab, members: engine.selectedChainIDs)
                }
                .disabled(selectedCount < 2)
                Spacer(minLength: 0)
                Button("Select") { engine.selectLinkGroup(selectedTab) }.disabled(!group.isActive)
                Button("Clear") { engine.setLinkGroup(selectedTab, members: []) }.disabled(!group.isActive)
            }
            .buttonStyle(DeskButton())

            DeskDivider()
            Text("SYNC PARAMETERS").font(Desk.label).foregroundStyle(Desk.secondary)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 6) {
                scopeToggle("Trim", \.trim)
                scopeToggle("Mix", \.mix)
                scopeToggle("Polarity (Ø)", \.polarity)
                scopeToggle("Bypass", \.bypass)
                scopeToggle("Mute", \.mute)
                scopeToggle("Inserts", \.inserts)
                scopeToggle("Plugin Params", \.pluginParams)
            }
            .controlSize(.small)
            .font(.system(size: 11))
            .tint(group.color)
        }
        .padding(10)
        .frame(width: 260)
        .foregroundStyle(Desk.text)
        .background(Desk.surface)
        .preferredColorScheme(.dark)
    }

    private func scopeToggle(_ label: String, _ key: WritableKeyPath<LinkScope, Bool>) -> some View {
        Toggle(label, isOn: Binding(
            get: { group.scope[keyPath: key] },
            set: { value in engine.updateLinkGroupScope(selectedTab) { $0[keyPath: key] = value } }
        ))
        .toggleStyle(.checkbox)
    }
}
