import CStageInsertEngine
import SwiftUI

struct SnapshotSlotState: Codable, Equatable, Identifiable {
    var id: Int32 { index }
    let index: Int32
    let pluginIdentifier: String
    let pluginName: String
    let bypassed: Bool
    var deactivated: Bool = false
    let stateBase64: String?

    enum CodingKeys: String, CodingKey { case index, pluginIdentifier, pluginName, bypassed, deactivated, stateBase64 }
    init(index: Int32, pluginIdentifier: String, pluginName: String, bypassed: Bool, deactivated: Bool, stateBase64: String?) {
        self.index = index
        self.pluginIdentifier = pluginIdentifier
        self.pluginName = pluginName
        self.bypassed = bypassed
        self.deactivated = deactivated
        self.stateBase64 = stateBase64
    }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        index = try container.decode(Int32.self, forKey: .index)
        pluginIdentifier = try container.decode(String.self, forKey: .pluginIdentifier)
        pluginName = try container.decode(String.self, forKey: .pluginName)
        bypassed = try container.decode(Bool.self, forKey: .bypassed)
        deactivated = try container.decodeIfPresent(Bool.self, forKey: .deactivated) ?? false
        stateBase64 = try container.decodeIfPresent(String.self, forKey: .stateBase64)
    }
}

struct SnapshotChainState: Codable, Equatable, Identifiable {
    var id: Int { chainIndex }
    let chainIndex: Int
    let chainName: String
    let isBus: Bool
    let trim: Float
    let mix: Float
    let inverted: Bool
    let bypassed: Bool
    let muted: Bool
    let slots: [SnapshotSlotState]
}

struct GlobalSnapshot: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    var notes: String
    let globalBypass: Bool
    let chains: [SnapshotChainState]
}

struct SnapshotRecallScope: Codable, Equatable {
    var chainParams = true
    var slotBypass = true
    var pluginStates = true
    var globalBypass = true
}

extension EngineController {
    @discardableResult
    func captureSnapshot(name: String? = nil) -> GlobalSnapshot {
        let title = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let snapshot = snapshotOfCurrentState(id: UUID(),
                                              name: title.isEmpty ? "Snapshot \(snapshots.count + 1)" : title,
                                              notes: "")
        snapshots.append(snapshot)
        activeSnapshotID = snapshot.id
        markDirty()
        return snapshot
    }

    func updateSnapshot(_ id: UUID) {
        guard let index = snapshots.firstIndex(where: { $0.id == id }) else { return }
        let current = snapshots[index]
        snapshots[index] = snapshotOfCurrentState(id: id, name: current.name, notes: current.notes)
        markDirty()
    }

    private func snapshotOfCurrentState(id: UUID, name: String, notes: String) -> GlobalSnapshot {
        var unreadableSlots: [String] = []
        let captured = chains.enumerated().map { chainIndex, chain in
            let slots = chain.slots.enumerated().compactMap { index, slot -> SnapshotSlotState? in
                guard let slot else { return nil }
                let address = SlotAddress(chain: chain.id, index: Int32(index))
                let state = loadingSlots[address] == nil
                    ? readSlotState(chainId: address.chain, slotIndex: address.index)
                    : nil
                if state == nil { unreadableSlots.append("\(chain.name) / \(slot.name)") }
                return SnapshotSlotState(index: Int32(index), pluginIdentifier: slot.pluginIdentifier,
                                         pluginName: slot.name, bypassed: slot.bypassed, deactivated: slot.deactivated,
                                         stateBase64: state?.base64EncodedString())
            }
            return SnapshotChainState(chainIndex: chainIndex, chainName: chain.name, isBus: chain.isBus,
                                      trim: chain.trim, mix: chain.mix, inverted: chain.inverted,
                                      bypassed: chain.bypassed, muted: chain.muted, slots: slots)
        }
        if let first = unreadableSlots.first {
            error = "Could not capture plugin state for \(first)"
                + (unreadableSlots.count == 1 ? "." : " and \(unreadableSlots.count - 1) more.")
        }
        return GlobalSnapshot(id: id, name: name, notes: notes, globalBypass: bypassed, chains: captured)
    }

    func recallSnapshot(_ id: UUID) {
        guard let handle, let snapshot = snapshots.first(where: { $0.id == id }) else { return }
        let scope = snapshotRecallScope
        let matches = matchSnapshotChains(snapshot.chains)

        // Plugin state setters can generate linked parameter events during recall.
        let restoringPluginStates = Set(matches.compactMap { saved, chain in
            saved.slots.contains { $0.stateBase64 != nil } ? chain.id : nil
        })
        let pausedLinks = scope.pluginStates ? linkGroups.filter {
            $0.isActive && $0.scope.pluginParams && !$0.memberIDs.isDisjoint(with: restoringPluginStates)
        } : []
        for group in pausedLinks {
            var pausedScope = group.scope
            pausedScope.pluginParams = false
            setLinkGroup(group.index, members: group.memberIDs, scope: pausedScope, markSessionDirty: false)
        }
        defer {
            for group in pausedLinks {
                setLinkGroup(group.index, members: group.memberIDs, scope: group.scope, markSessionDirty: false)
            }
        }

        if scope.globalBypass { setGlobalBypass(snapshot.globalBypass) }
        var failedSlots: [String] = []
        for (saved, chain) in matches {
            if scope.chainParams {
                setParams(chain, trim: saved.trim, mix: saved.mix, inverted: saved.inverted,
                          bypassed: saved.bypassed, muted: saved.muted, propagateLink: false)
            }
            var refresh = false
            for slot in saved.slots {
                let index = Int(slot.index)
                let address = SlotAddress(chain: chain.id, index: slot.index)
                guard chain.slots.indices.contains(index), loadingSlots[address] == nil,
                      let liveSlot = chain.slots[index], liveSlot.pluginIdentifier == slot.pluginIdentifier else { continue }
                if scope.slotBypass, liveSlot.bypassed != slot.bypassed {
                    if si_engine_set_slot_bypass(handle, chain.id, slot.index, slot.bypassed) {
                        refresh = true
                    } else {
                        failedSlots.append("\(chain.name) / \(slot.pluginName) bypass")
                    }
                }
                if scope.slotBypass, !showMode, liveSlot.deactivated != slot.deactivated {
                    if si_engine_set_slot_deactivated(handle, chain.id, slot.index, slot.deactivated) {
                        refresh = true
                    } else {
                        failedSlots.append("\(chain.name) / \(slot.pluginName) power")
                    }
                }
                if scope.pluginStates, let encoded = slot.stateBase64 {
                    if let state = Data(base64Encoded: encoded),
                       restoreSlotState(state, chainId: chain.id, slotIndex: slot.index) == nil {
                        refresh = true
                    } else {
                        failedSlots.append("\(chain.name) / \(slot.pluginName) state")
                    }
                }
            }
            if refresh { refreshSlots(chain) }
        }
        if let first = failedSlots.first {
            error = "Could not recall \(first)" + (failedSlots.count == 1 ? "." : " and \(failedSlots.count - 1) more.")
        }
        activeSnapshotID = id
        markDirty()
    }

    private func matchSnapshotChains(_ savedChains: [SnapshotChainState]) -> [(SnapshotChainState, Chain)] {
        var matches: [Int: Chain] = [:]
        var used = Set<Int32>()

        // Resolve exact (index + name) first, then (type + name); never fall back to position-only
        // so deleting a channel never causes a snapshot to overwrite a different channel.
        for priority in 0..<2 {
            for (position, saved) in savedChains.enumerated() where matches[position] == nil {
                let indexed = chains.indices.contains(saved.chainIndex) ? chains[saved.chainIndex] : nil
                let candidate: Chain?
                if priority == 0 {
                    candidate = indexed.flatMap { $0.name == saved.chainName ? $0 : nil }
                } else {
                    candidate = chains.first {
                        $0.isBus == saved.isBus && $0.name == saved.chainName && !used.contains($0.id)
                    }
                }
                guard let candidate, candidate.isBus == saved.isBus, used.insert(candidate.id).inserted else { continue }
                matches[position] = candidate
            }
        }
        return savedChains.enumerated().compactMap { position, saved in
            matches[position].map { (saved, $0) }
        }
    }

    var activeSnapshotIndex: Int? {
        snapshots.firstIndex { $0.id == activeSnapshotID }
    }

    private func adjacentSnapshotIndex(delta: Int) -> Int? {
        guard !snapshots.isEmpty, delta != 0 else { return nil }
        guard let current = activeSnapshotIndex else {
            return delta < 0 ? snapshots.count - 1 : 0
        }
        let (target, overflow) = current.addingReportingOverflow(delta)
        return !overflow && snapshots.indices.contains(target) ? target : nil
    }

    func canRecallAdjacentSnapshot(delta: Int) -> Bool {
        handle != nil && adjacentSnapshotIndex(delta: delta) != nil
    }

    func recallAdjacentSnapshot(delta: Int) {
        if let index = adjacentSnapshotIndex(delta: delta) {
            recallSnapshot(snapshots[index].id)
        }
    }

    func renameSnapshot(_ id: UUID, name: String) {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let index = snapshots.firstIndex(where: { $0.id == id }),
              snapshots[index].name != title else { return }
        snapshots[index].name = title
        markDirty()
    }

    func duplicateSnapshot(_ id: UUID) {
        guard let index = snapshots.firstIndex(where: { $0.id == id }) else { return }
        let source = snapshots[index]
        snapshots.insert(GlobalSnapshot(id: UUID(), name: "\(source.name) Copy", notes: source.notes,
                                        globalBypass: source.globalBypass, chains: source.chains), at: index + 1)
        markDirty()
    }

    func deleteSnapshot(_ id: UUID) {
        guard let index = snapshots.firstIndex(where: { $0.id == id }) else { return }
        snapshots.remove(at: index)
        if activeSnapshotID == id { activeSnapshotID = nil }
        markDirty()
    }

    func moveSnapshot(_ id: UUID, delta: Int) {
        guard delta != 0, let index = snapshots.firstIndex(where: { $0.id == id }) else { return }
        let (destination, overflow) = index.addingReportingOverflow(delta)
        guard !overflow, snapshots.indices.contains(destination) else { return }
        let snapshot = snapshots.remove(at: index)
        snapshots.insert(snapshot, at: destination)
        markDirty()
    }
}

struct SnapshotsTopBarControl: View {
    @ObservedObject var engine: EngineController
    let compact: Bool
    @State private var showSnapshots = false

    var body: some View {
        let active = engine.activeSnapshotIndex
        let title = active.map { "S\($0 + 1) \(engine.snapshots[$0].name)" } ?? "SNAP"
        HStack(spacing: 3) {
            if !compact && engine.snapshots.count >= 2 { navigationButton("<", delta: -1) }
            Button { showSnapshots.toggle() } label: {
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: compact ? 76 : 96)
            }
            .fixedSize(horizontal: true, vertical: false)
            .buttonStyle(DeskButton(signal: active == nil ? nil : Desk.blue))
            .help(active == nil ? "Global Snapshots" : title)
            .popover(isPresented: $showSnapshots, arrowEdge: .bottom) {
                SnapshotsPopover(engine: engine)
            }
            if !compact && engine.snapshots.count >= 2 { navigationButton(">", delta: 1) }
        }
        .fixedSize()
    }

    private func navigationButton(_ label: String, delta: Int) -> some View {
        let title = delta < 0 ? "Previous Snapshot" : "Next Snapshot"
        return Button(label) { engine.recallAdjacentSnapshot(delta: delta) }
            .buttonStyle(DeskButton())
            .disabled(!engine.canRecallAdjacentSnapshot(delta: delta))
            .accessibilityLabel(title)
            .help(title)
    }
}

private struct SnapshotsPopover: View {
    @ObservedObject var engine: EngineController
    @FocusState private var focusedRename: UUID?
    @State private var renamedID: UUID?
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Global Snapshots").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("+ Capture") { engine.captureSnapshot() }
                    .buttonStyle(DeskButton(signal: Desk.blue))
                    .disabled(engine.handle == nil)
            }
            HStack(spacing: 4) {
                scopeButton("Params", binding: $engine.snapshotRecallScope.chainParams)
                scopeButton("Slot Byp", binding: $engine.snapshotRecallScope.slotBypass)
                scopeButton("Plugin State", binding: $engine.snapshotRecallScope.pluginStates)
                scopeButton("Global Byp", binding: $engine.snapshotRecallScope.globalBypass)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Recall Scope")
            DeskDivider()
            if engine.snapshots.isEmpty {
                Text("No snapshots").foregroundStyle(Desk.secondary)
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(Array(engine.snapshots.enumerated()), id: \.element.id) { index, snapshot in
                            row(snapshot, index: index)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .foregroundStyle(Desk.text)
        .padding(12)
        .frame(width: 380, height: 420)
        .background(Desk.surface)
    }

    private func scopeButton(_ label: String, binding: Binding<Bool>) -> some View {
        Button(label) { binding.wrappedValue.toggle() }
            .buttonStyle(DeskButton(signal: binding.wrappedValue ? Desk.blue : nil))
            .accessibilityValue(binding.wrappedValue ? "On" : "Off")
            .help("Recall Scope: \(label)")
    }

    private func row(_ snapshot: GlobalSnapshot, index: Int) -> some View {
        let active = engine.activeSnapshotID == snapshot.id
        return HStack(spacing: 3) {
            Text("\(index + 1)")
                .font(Desk.number.monospacedDigit())
                .foregroundStyle(active ? Desk.blue : Desk.secondary)
                .frame(width: 24)
            if renamedID == snapshot.id {
                TextField("Snapshot name", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedRename, equals: snapshot.id)
                    .onAppear { focusedRename = snapshot.id }
                    .onSubmit { finishRename(snapshot.id) }
                    .onExitCommand { renamedID = nil }
                action("✓", help: "Save snapshot name") { finishRename(snapshot.id) }
            } else {
                Button {
                    engine.recallSnapshot(snapshot.id)
                } label: {
                    Text(snapshot.name)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(active ? Desk.blue : Desk.text)
                .accessibilityLabel("Recall \(snapshot.name)")
                .help(snapshot.notes.isEmpty ? snapshot.name : "\(snapshot.name)\n\(snapshot.notes)")
                action("Name", help: "Rename snapshot") {
                    draft = snapshot.name
                    renamedID = snapshot.id
                }
            }
            action("Upd", help: "Update from current rack") { engine.updateSnapshot(snapshot.id) }
            action("↑", help: "Move snapshot up") { engine.moveSnapshot(snapshot.id, delta: -1) }
                .disabled(index == 0)
            action("↓", help: "Move snapshot down") { engine.moveSnapshot(snapshot.id, delta: 1) }
                .disabled(index == engine.snapshots.count - 1)
            action("Dup", help: "Duplicate snapshot") { engine.duplicateSnapshot(snapshot.id) }
            action("×", help: "Delete snapshot") {
                if renamedID == snapshot.id { renamedID = nil }
                engine.deleteSnapshot(snapshot.id)
            }
        }
        .padding(3)
        .background(active ? Desk.blue.opacity(0.10) : Desk.canvas)
        .overlay {
            Rectangle().strokeBorder(active ? Desk.blue : Desk.border, lineWidth: Desk.hairline)
                .allowsHitTesting(false)
        }
    }

    private func action(_ label: String, help: String, perform: @escaping () -> Void) -> some View {
        Button(label, action: perform)
            .buttonStyle(DeskButton())
            .fixedSize()
            .accessibilityLabel(help)
            .help(help)
    }

    private func finishRename(_ id: UUID) {
        engine.renameSnapshot(id, name: draft)
        renamedID = nil
    }
}
