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
            engine.toggleChannelLink(for: chain)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "link")
                if let linkGroup { Text(linkGroup.label) }
            }
            .font(Desk.label.monospacedDigit())
            .foregroundStyle(tint)
            .padding(.horizontal, 4)
            .frame(minWidth: 24, minHeight: 24)
            .background(hovered ? Desk.active : Desk.control, in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(linkGroup?.color ?? Desk.border, lineWidth: Desk.hairline))
            .contentShape(RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .disabled(engine.showMode)
        .onHover { hovered = $0 }
        .accessibilityLabel(linkGroup.map { "Link group \($0.label)" } ?? "Channel Link")
        .help(linkGroup.map { "Linked to \($0.label)" } ?? "Channel Link")
        .contextMenu {
            ForEach(engine.linkGroups) { group in
                if readyToLink {
                    Button("Link Selected to \(group.label)") {
                        engine.setLinkGroup(group.index, members: engine.selectedChainIDs)
                    }
                    .disabled(engine.showMode)
                } else if linkGroup?.index == group.index {
                    Button("Linked to \(group.label)", systemImage: "checkmark") {}
                        .disabled(true)
                } else {
                    Button("Link This Channel to \(group.label)") {
                        let members = engine.linkGroups[group.index].memberIDs
                        engine.setLinkGroup(group.index, members: members.union([chain.id]))
                    }
                    .disabled(engine.showMode)
                }
            }
            if let group = linkGroup {
                Divider()
                Button("Select Group \(group.label)") { engine.selectLinkGroup(group.index) }
                Button("Unlink This Channel") {
                    if let current = engine.linkGroup(for: chain.id) {
                        engine.setLinkGroup(current.index, members: current.memberIDs.subtracting([chain.id]))
                    }
                }
                .disabled(engine.showMode)
                Button("Clear Group \(group.label)") { engine.setLinkGroup(group.index, members: []) }
                    .disabled(engine.showMode)
            }
            Divider()
            Button("Link Settings…", action: openSettings)
        }
        .popover(isPresented: $showSettings, arrowEdge: .bottom) {
            LinkSettingsPopover(engine: engine, selectedTab: $tab)
        }
    }

    private func openSettings() {
        tab = engine.linkGroup(for: chain.id)?.index ?? engine.lastUsedLinkGroupIndex
        engine.lastUsedLinkGroupIndex = tab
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
            if engine.showMode {
                Text("Show Mode — Read Only")
                    .font(Desk.label)
                    .foregroundStyle(Desk.amber)
            }
            HStack(spacing: 4) {
                ForEach(engine.linkGroups) { candidate in
                    Button {
                        selectedTab = candidate.index
                        engine.lastUsedLinkGroupIndex = candidate.index
                    } label: {
                        HStack(spacing: 4) {
                            Text(candidate.label).foregroundStyle(candidate.color)
                            if candidate.hasMembers {
                                Text("\(candidate.memberIDs.count)")
                                    .padding(.horizontal, 3)
                                    .background(Desk.canvas, in: RoundedRectangle(cornerRadius: 4))
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(DeskButton(signal: candidate.index == selectedTab ? candidate.color : nil))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .accessibilityAddTraits(candidate.index == selectedTab ? .isSelected : [])
                }
            }

            HStack(spacing: 4) {
                Button("Link Selected (\(selectedCount))") {
                    engine.setLinkGroup(selectedTab, members: engine.selectedChainIDs)
                }
                .disabled(engine.showMode || selectedCount < 2)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                Spacer(minLength: 0)
                Button("Select") { engine.selectLinkGroup(selectedTab) }
                    .disabled(!group.hasMembers)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                Button("Clear") { engine.setLinkGroup(selectedTab, members: []) }
                    .disabled(engine.showMode || !group.hasMembers)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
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
            .disabled(engine.showMode)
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
