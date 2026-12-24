import AppKit
import Combine
import CStageInsertEngine
import Foundation

struct UndoEntry {
    let title: String
    let isStructural: Bool
    let undo: @MainActor (EngineController) -> Bool
    let redo: @MainActor (EngineController) -> Bool
}

@MainActor
final class RackUndoManager: ObservableObject {
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var undoActionName: String?
    @Published private(set) var redoActionName: String?
    @Published private(set) var isPerformingUndoRedo = false
    private let maxSteps = 40
    private var undoStack: [UndoEntry] = []
    private var redoStack: [UndoEntry] = []
    private var suppressionDepth = 0
    private var mixerEdit: (title: String, before: [UUID: ChainMixerSnapshot])?

    func isRecording(on engine: EngineController) -> Bool {
        !isPerformingUndoRedo && suppressionDepth == 0 && !engine.isSessionLoading
    }

    func withoutRecording<T>(_ body: () -> T) -> T {
        suppressionDepth += 1
        defer { suppressionDepth -= 1 }
        return body()
    }

    func push(_ entry: UndoEntry) {
        guard !isPerformingUndoRedo, suppressionDepth == 0 else { return }
        undoStack.append(entry)
        if undoStack.count > maxSteps { undoStack.removeFirst() }
        redoStack.removeAll()
        publish()
    }

    func discardRedo() {
        guard !redoStack.isEmpty else { return }
        redoStack.removeAll()
        publish()
    }

    func clear() {
        undoStack.removeAll()
        redoStack.removeAll()
        mixerEdit = nil
        publish()
    }

    @discardableResult
    func undo(on engine: EngineController) -> Bool { perform(on: engine, undoing: true) }

    @discardableResult
    func redo(on engine: EngineController) -> Bool { perform(on: engine, undoing: false) }

    private func perform(on engine: EngineController, undoing: Bool) -> Bool {
        guard !isPerformingUndoRedo else { return false }
        guard !engine.isSessionLoading, engine.activeSlotLoads.isEmpty, engine.loadingSlots.isEmpty else {
            engine.statusMessage = "Wait for plugin load to finish before undoing."
            return false
        }
        endCoalescedMixerEdit(engine: engine)
        guard let entry = undoing ? undoStack.last : redoStack.last else { return false }
        guard !engine.showMode || !entry.isStructural else {
            engine.statusMessage = "Structural Undo is locked in Show Mode."
            return false
        }
        engine.statusMessage = nil
        isPerformingUndoRedo = true
        defer { isPerformingUndoRedo = false }
        guard (undoing ? entry.undo : entry.redo)(engine) else {
            let action = undoing ? "undo" : "redo"
            let detail = engine.statusMessage.map { " \($0)" } ?? ""
            engine.statusMessage = "Could not \(action) “\(entry.title)”.\(detail)"
            return false
        }
        if undoing { redoStack.append(undoStack.removeLast()) }
        else { undoStack.append(redoStack.removeLast()) }
        engine.markDirty()
        publish()
        return true
    }

    private func publish() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        undoActionName = undoStack.last?.title
        redoActionName = redoStack.last?.title
    }

    func beginCoalescedMixerEdit(title: String, chain: Chain, engine: EngineController) {
        beginMixerEdit(title: title, chains: [chain], engine: engine)
    }

    func beginMixerEdit(title: String, chains: [Chain], engine: EngineController) {
        guard isRecording(on: engine), mixerEdit == nil else { return }
        mixerEdit = (title, [:])
        for chain in chains {
            includeMixerTargets([chain] + engine.linkedPeers(of: chain, when: { _ in true }))
        }
    }

    func endCoalescedMixerEdit(engine: EngineController) {
        guard let edit = mixerEdit else { return }
        mixerEdit = nil
        let changes = mixerChanges(before: edit.before, after: engine.mixerSnapshots(for: edit.before.keys))
        guard !changes.isEmpty else { return }
        push(UndoEntry(title: edit.title, isStructural: false,
                       undo: { $0.applyMixerDeltas(changes.mapValues { $0.undo }) },
                       redo: { $0.applyMixerDeltas(changes.mapValues { $0.redo }) }))
    }

    func captureMixerEdit(title: String, targets: [Chain], engine: EngineController) -> Bool {
        guard isRecording(on: engine) else { return false }
        let ownsEdit = mixerEdit == nil
        if ownsEdit { mixerEdit = (title, [:]) }
        includeMixerTargets(targets)
        return ownsEdit
    }

    private func includeMixerTargets(_ targets: [Chain]) {
        for chain in targets where mixerEdit?.before[chain.persistentID] == nil {
            mixerEdit?.before[chain.persistentID] = ChainMixerSnapshot(chain)
        }
    }

    func recordChanges<Key: Hashable, Value: Equatable>(
        _ title: String, structural: Bool, before: [Key: Value], after: [Key: Value],
        apply: @escaping @MainActor (EngineController, Key, Value) -> Bool
    ) {
        let changes = before.compactMap { key, old -> (Key, Value, Value)? in
            guard let new = after[key], old != new else { return nil }
            return (key, old, new)
        }
        guard !changes.isEmpty else { return }
        func run(_ engine: EngineController, reversing: Bool) -> Bool {
            for (index, change) in changes.enumerated() {
                guard apply(engine, change.0, reversing ? change.1 : change.2) else {
                    var recovered = true
                    for previous in changes.prefix(index + 1).reversed() {
                        if !apply(engine, previous.0, reversing ? previous.2 : previous.1) { recovered = false }
                    }
                    if !recovered {
                        engine.markDirty()
                        engine.statusMessage = "Some changes could not be rolled back."
                    }
                    return false
                }
            }
            return true
        }
        push(UndoEntry(title: title, isStructural: structural,
                       undo: { run($0, reversing: true) }, redo: { run($0, reversing: false) }))
    }
}

struct ChainMixerSnapshot: Equatable {
    let trim: Float
    let mix: Float
    let inverted: Bool
    let bypassed: Bool
    let muted: Bool

    @MainActor init(_ chain: Chain) {
        trim = chain.trim
        mix = chain.mix
        inverted = chain.inverted
        bypassed = chain.bypassed
        muted = chain.muted
    }
}

struct ChainMixerDelta: Equatable {
    var trim: Float?
    var mix: Float?
    var inverted: Bool?
    var bypassed: Bool?
    var muted: Bool?

    var isEmpty: Bool {
        trim == nil && mix == nil && inverted == nil && bypassed == nil && muted == nil
    }

    init(_ values: ChainMixerSnapshot, comparedTo other: ChainMixerSnapshot) {
        trim = values.trim == other.trim ? nil : values.trim
        mix = values.mix == other.mix ? nil : values.mix
        inverted = values.inverted == other.inverted ? nil : values.inverted
        bypassed = values.bypassed == other.bypassed ? nil : values.bypassed
        muted = values.muted == other.muted ? nil : values.muted
    }

    func values(in snapshot: ChainMixerSnapshot) -> Self {
        var result = self
        result.trim = trim.map { _ in snapshot.trim }
        result.mix = mix.map { _ in snapshot.mix }
        result.inverted = inverted.map { _ in snapshot.inverted }
        result.bypassed = bypassed.map { _ in snapshot.bypassed }
        result.muted = muted.map { _ in snapshot.muted }
        return result
    }
}

private func mixerChanges(before: [UUID: ChainMixerSnapshot], after: [UUID: ChainMixerSnapshot])
    -> [UUID: (undo: ChainMixerDelta, redo: ChainMixerDelta)] {
    var changes: [UUID: (undo: ChainMixerDelta, redo: ChainMixerDelta)] = [:]
    for (id, old) in before {
        guard let new = after[id] else { continue }
        let undo = ChainMixerDelta(old, comparedTo: new)
        if !undo.isEmpty { changes[id] = (undo, ChainMixerDelta(new, comparedTo: old)) }
    }
    return changes
}

struct ChainRoutingState: Equatable {
    let stereo: Bool
    let input: Int32
    let output: Int32
    let outputBusPersistentID: UUID?
}

struct LinkGroupUUIDSnapshot: Equatable {
    let groupIndex: Int
    let memberPersistentIDs: Set<UUID>
    let scope: LinkScope
}

struct PersistentSlotAddress: Hashable {
    let chain: UUID
    let index: Int32

    @MainActor init(_ chain: Chain, _ index: Int32) {
        self.chain = chain.persistentID
        self.index = index
    }
}

struct RackSlotSnapshot: Equatable {
    let slot: SessionSlot?
    let wasMissing: Bool
    var stateReadFailed = false
    var instanceID: UInt64?
}

@MainActor
final class RackLoadUndo {
    typealias Change = (address: PersistentSlotAddress, before: RackSlotSnapshot, after: RackSlotSnapshot?)
    private var changes: [Change]
    private let mixer: [UUID: (undo: ChainMixerDelta, redo: ChainMixerDelta)]

    init(changes: [Change] = [], mixer: [UUID: (undo: ChainMixerDelta, redo: ChainMixerDelta)] = [:]) {
        self.changes = changes
        self.mixer = mixer
    }

    func append(_ change: Change, title: String, engine: EngineController) {
        changes.append(change)
        if changes.count == 1 { record(title, engine: engine) }
    }

    func record(_ title: String, engine: EngineController) {
        engine.rackUndo.push(UndoEntry(title: title, isStructural: true,
                                       undo: { self.apply(on: $0, undoing: true) },
                                       redo: { self.apply(on: $0, undoing: false) }))
    }

    private func apply(on engine: EngineController, undoing: Bool) -> Bool {
        let deltas = mixer.mapValues { undoing ? $0.undo : $0.redo }
        guard let live = engine.applySlotChanges(changes, undoing: undoing, mixer: deltas) else { return false }
        // The live side becomes the restore target on the next traversal of this entry.
        for (index, snapshot) in live.enumerated() {
            if undoing { changes[index].after = snapshot }
            else { changes[index].before = snapshot }
        }
        return true
    }
}

struct RemovedChainSnapshot {
    let chain: SessionChain
    let index: Int
    let slots: [RackSlotSnapshot]
    let outputBusPersistentID: UUID?
    let group: LinkGroupUUIDSnapshot?
    let feeders: [Feeder]

    struct Feeder {
        let id: UUID
        let routing: ChainRoutingState
        let muted: Bool
    }
}

extension EngineController {
    var isSessionLoading: Bool { isLoadingSession }

    func chain(forPersistentID id: UUID) -> Chain? { chains.first { $0.persistentID == id } }

    func mixerSnapshots(for ids: some Sequence<UUID>) -> [UUID: ChainMixerSnapshot] {
        var snapshots: [UUID: ChainMixerSnapshot] = [:]
        for id in ids {
            if let chain = chain(forPersistentID: id) { snapshots[id] = ChainMixerSnapshot(chain) }
        }
        return snapshots
    }

    func applyMixerDelta(_ delta: ChainMixerDelta, to id: UUID) -> Bool {
        guard let chain = chain(forPersistentID: id) else { return false }
        setParams(chain, trim: delta.trim, mix: delta.mix, inverted: delta.inverted,
                  bypassed: delta.bypassed, muted: delta.muted, propagateLink: false)
        return delta.values(in: ChainMixerSnapshot(chain)) == delta
    }

    fileprivate func applyMixerDeltas(_ deltas: [UUID: ChainMixerDelta]) -> Bool {
        let live = mixerSnapshots(for: deltas.keys)
        guard live.count == deltas.count else {
            statusMessage = "A channel for this mixer edit no longer exists."
            return false
        }
        var touched: [(UUID, ChainMixerDelta)] = []
        for (id, delta) in deltas {
            guard let snapshot = live[id] else { continue }
            touched.append((id, delta.values(in: snapshot)))
            guard applyMixerDelta(delta, to: id) else {
                statusMessage = "Could not restore channel mixer settings."
                for (id, rollback) in touched.reversed() where !applyMixerDelta(rollback, to: id) {
                    reportRackWarnings(["Could not roll back mixer settings for “\(chain(forPersistentID: id)?.name ?? id.uuidString)”."])
                }
                return false
            }
        }
        return true
    }

    func routingState(_ chain: Chain) -> ChainRoutingState {
        ChainRoutingState(stereo: chain.stereo, input: chain.input, output: chain.output,
                          outputBusPersistentID: busChains.first { $0.id == chain.outputBusID }?.persistentID)
    }

    func applyRackRouting(_ snapshot: ChainRoutingState, to id: UUID) -> Bool {
        guard let chain = chain(forPersistentID: id) else { return false }
        var busID: Int32 = 0
        if let bus = snapshot.outputBusPersistentID {
            guard let destination = self.chain(forPersistentID: bus), destination.isBus else { return false }
            busID = destination.id
        }
        if chain.stereo != snapshot.stereo || chain.input != snapshot.input || chain.output != snapshot.output {
            guard applyRouting(chain, stereo: snapshot.stereo, input: snapshot.input, output: snapshot.output) else {
                return false
            }
        }
        return chain.isBus || setOutputBus(chain, busID: busID, markSessionDirty: false)
    }

    func routingUndoSnapshot() -> [UUID: ChainRoutingState]? {
        guard rackUndo.isRecording(on: self) else { return nil }
        return Dictionary(uniqueKeysWithValues: chains.map { ($0.persistentID, routingState($0)) })
    }

    func recordRoutingUndo(_ title: String, before: [UUID: ChainRoutingState]?) {
        guard let before, let after = routingUndoSnapshot() else { return }
        rackUndo.recordChanges(title, structural: true, before: before, after: after) {
            $0.applyRackRouting($2, to: $1)
        }
    }

    func rackLinkSnapshot() -> [LinkGroupUUIDSnapshot] {
        linkGroups.map { group in
            LinkGroupUUIDSnapshot(groupIndex: group.index,
                                  memberPersistentIDs: Set(chains.filter { group.memberIDs.contains($0.id) }.map(\.persistentID)),
                                  scope: group.scope)
        }
    }

    private func applyRackLinkSnapshot(_ snapshot: [LinkGroupUUIDSnapshot]) -> Bool {
        for group in snapshot {
            let ids = Set(group.memberPersistentIDs.compactMap { chain(forPersistentID: $0)?.id })
            guard ids.count == group.memberPersistentIDs.count,
                  setLinkGroup(group.groupIndex, members: ids, scope: group.scope,
                               markSessionDirty: true, allowInShowMode: false) else { return false }
        }
        return true
    }

    func recordLinkUndo(_ title: String, before: [LinkGroupUUIDSnapshot]?) {
        guard let before else { return }
        rackUndo.recordChanges(title, structural: true, before: [0: before], after: [0: rackLinkSnapshot()]) {
            $0.applyRackLinkSnapshot($2)
        }
    }

    func captureRackSlot(_ chain: Chain, index: Int32) -> RackSlotSnapshot {
        guard let slot = chain.slots[Int(index)] else {
            let missing = chain.missingSlots[Int(index)]
            return RackSlotSnapshot(slot: missing, wasMissing: missing != nil)
        }
        let state = try? readSlotStateResult(chainId: chain.id, slotIndex: index).get()
        let saved = SessionSlot(index: index, pluginIdentifier: slot.pluginIdentifier, pluginName: slot.name,
                                format: slot.format, bypassed: slot.bypassed, deactivated: slot.deactivated,
                                stateBase64: state?.base64EncodedString())
        return RackSlotSnapshot(slot: saved, wasMissing: false, stateReadFailed: state == nil,
                                instanceID: slot.instanceID)
    }

    func slotUndoSnapshot(_ targets: [Chain], index: Int32? = nil) -> [PersistentSlotAddress: RackSlotSnapshot]? {
        guard rackUndo.isRecording(on: self) else { return nil }
        var result: [PersistentSlotAddress: RackSlotSnapshot] = [:]
        for chain in targets {
            for slotIndex in chain.slots.indices where index == nil || index == Int32(slotIndex) {
                result[PersistentSlotAddress(chain, Int32(slotIndex))] = captureRackSlot(chain, index: Int32(slotIndex))
            }
        }
        return result
    }

    func allowRackDestruction(_ snapshots: some Sequence<RackSlotSnapshot>, actionDescription: String) -> Bool {
        let failedPlugins = snapshots.filter(\.stateReadFailed).compactMap { $0.slot?.pluginName }
        return failedPlugins.isEmpty || confirmProceedWithoutUndo(failedPlugins: failedPlugins,
                                                                 actionDescription: actionDescription)
    }

    private func confirmProceedWithoutUndo(failedPlugins: [String], actionDescription: String) -> Bool {
        let names = Set(failedPlugins).sorted().joined(separator: ", ")
        let failure = "Could not read state from \(names)."
        guard NSApp != nil else {
            statusMessage = "\(actionDescription) cancelled. \(failure)"
            return false
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(failure) Continue without Undo support?"
        alert.informativeText = actionDescription
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else {
            statusMessage = "\(actionDescription) cancelled. \(failure)"
            return false
        }
        statusMessage = "Undo unavailable for \(actionDescription). \(failure)"
        return true
    }

    func recordSlotUndo(_ title: String, before: [PersistentSlotAddress: RackSlotSnapshot]?,
                        mixer: [UUID: ChainMixerSnapshot] = [:]) {
        guard let before else { return }
        let changes: [RackLoadUndo.Change] = before.compactMap { address, old in
            guard let chain = chain(forPersistentID: address.chain) else { return nil }
            let index = Int(address.index)
            guard old.instanceID != chain.slots[index]?.instanceID
                || (old.instanceID == nil && old.slot != chain.missingSlots[index]) else { return nil }
            return (address, old, nil)
        }.sorted { ($0.address.chain.uuidString, $0.address.index) < ($1.address.chain.uuidString, $1.address.index) }
        let deltas = mixerChanges(before: mixer, after: mixerSnapshots(for: mixer.keys))
        guard !changes.isEmpty || !deltas.isEmpty else { return }
        guard !before.values.contains(where: \.stateReadFailed) else {
            rackUndo.discardRedo()
            return
        }
        RackLoadUndo(changes: changes, mixer: deltas).record(title, engine: self)
    }

    fileprivate func applySlotChanges(_ changes: [RackLoadUndo.Change], undoing: Bool,
                                      mixer: [UUID: ChainMixerDelta]) -> [RackSlotSnapshot]? {
        let action = undoing ? "Undo" : "Redo"
        var targets: [RackSlotSnapshot] = []
        var live: [RackSlotSnapshot] = []
        for change in changes {
            guard let target = undoing ? change.before : change.after else {
                statusMessage = "The saved plugin state for this edit is unavailable."
                return nil
            }
            guard let chain = chain(forPersistentID: change.address.chain),
                  chain.slots.indices.contains(Int(change.address.index)) else {
                statusMessage = "A plugin slot for this edit no longer exists."
                return nil
            }
            let snapshot = captureRackSlot(chain, index: change.address.index)
            guard !snapshot.stateReadFailed else {
                statusMessage = "\(action) cancelled: failed to read current state for \(snapshot.slot?.pluginName ?? chain.name)."
                return nil
            }
            guard validateRackSlotTarget(target, chain: chain, index: Int(change.address.index)) else {
                return nil
            }
            targets.append(target)
            live.append(snapshot)
        }

        func rollback(through index: Int) -> Bool {
            var allRolledBack = true
            for offset in changes.indices.prefix(index + 1).reversed() {
                let address = changes[offset].address
                guard let chain = chain(forPersistentID: address.chain) else {
                    allRolledBack = false
                    continue
                }
                let index = Int(address.index)
                let previous = live[offset]
                guard chain.slots[index]?.instanceID != previous.instanceID
                    || (previous.instanceID == nil && chain.missingSlots[index] != previous.slot) else { continue }
                var failures: [String] = []
                if !restoreRackSlot(previous, at: address, warnings: &failures) {
                    allRolledBack = false
                    reportRackWarnings(["Could not roll back \(chain.name) [Slot \(address.index + 1)]. Undo history cleared."])
                    reportRackWarnings(failures)
                }
            }
            if !allRolledBack { rackUndo.clear() }
            return allRolledBack
        }

        var warnings: [String] = []
        for (index, change) in changes.enumerated() {
            guard restoreRackSlot(targets[index], at: change.address, warnings: &warnings) else {
                reportRackWarnings(warnings)
                _ = rollback(through: index)
                return nil
            }
        }
        reportRackWarnings(warnings)
        guard applyMixerDeltas(mixer) else {
            _ = rollback(through: changes.count - 1)
            return nil
        }
        return live
    }

    private func validateRackSlotTarget(_ snapshot: RackSlotSnapshot, chain: Chain, index: Int) -> Bool {
        guard let slot = snapshot.slot, !snapshot.wasMissing else { return true }
        let label = "\(chain.name) [Slot \(index + 1)]"
        guard !snapshot.stateReadFailed else {
            statusMessage = "\(label): could not read saved state for “\(slot.pluginName)”."
            return false
        }
        guard plugins.contains(where: { $0.id == slot.pluginIdentifier }) else {
            statusMessage = "\(label): “\(slot.pluginName)” is missing from the plugin catalog."
            return false
        }
        if let encoded = slot.stateBase64, Data(base64Encoded: encoded) == nil {
            statusMessage = "\(label): invalid saved state for “\(slot.pluginName)”."
            return false
        }
        return true
    }

    func restoreRackSlot(_ snapshot: RackSlotSnapshot, at target: PersistentSlotAddress,
                         warnings: inout [String]) -> Bool {
        guard let chain = chain(forPersistentID: target.chain), let handle,
              chain.slots.indices.contains(Int(target.index)) else {
            warnings.append("A plugin slot for this edit no longer exists.")
            return false
        }
        let index = Int(target.index)
        let address = SlotAddress(chain: chain.id, index: target.index)
        let label = "\(chain.name) [Slot \(index + 1)]"
        guard let slot = snapshot.slot, !snapshot.wasMissing else {
            if chain.slots[index] != nil {
                unload(address, chain: chain, propagateLink: false)
                guard chain.slots[index] == nil else {
                    warnings.append("\(label): could not unload the plugin.")
                    return false
                }
            }
            if snapshot.wasMissing { chain.missingSlots[index] = snapshot.slot }
            else { chain.missingSlots.removeValue(forKey: index) }
            return true
        }
        guard !snapshot.stateReadFailed else {
            warnings.append("\(label): could not read saved state for “\(slot.pluginName)”.")
            return false
        }
        guard let plugin = plugins.first(where: { $0.id == slot.pluginIdentifier }) else {
            warnings.append("\(label): “\(slot.pluginName)” is missing from the plugin catalog.")
            return false
        }
        var state: Data?
        if let encoded = slot.stateBase64 {
            guard let decoded = Data(base64Encoded: encoded) else {
                warnings.append("\(label): invalid saved state for “\(slot.pluginName)”.")
                return false
            }
            state = decoded
        }
        guard let resumeLink = pauseRackPluginLink(for: chain) else {
            warnings.append("\(label): could not pause plugin parameter linking.")
            return false
        }
        func finishWithFailure(_ message: String) -> Bool {
            warnings.append(message)
            if !resumeLink() {
                warnings.append("\(label): could not resume plugin parameter linking.")
            }
            return false
        }
        guard load(plugin, into: address, reportError: false) else {
            refreshSlots(chain)
            return finishWithFailure("\(label): could not load “\(slot.pluginName)”.")
        }
        if let state, !state.isEmpty,
           let detail = restoreSlotState(state, chainId: chain.id, slotIndex: target.index) {
            return finishWithFailure("\(label): could not restore state for “\(slot.pluginName)”. \(detail)")
        }
        if slot.bypassed && !si_engine_set_slot_bypass(handle, chain.id, target.index, true) {
            return finishWithFailure("\(label): could not restore plugin bypass.")
        }
        if slot.deactivated && !si_engine_set_slot_deactivated(handle, chain.id, target.index, true) {
            return finishWithFailure("\(label): could not restore plugin power.")
        }
        guard resumeLink() else {
            refreshSlots(chain)
            warnings.append("\(label): could not resume plugin parameter linking.")
            return false
        }
        refreshSlots(chain)
        return true
    }

    private func pauseRackPluginLink(for chain: Chain) -> (() -> Bool)? {
        guard let handle, let group = linkGroup(for: chain.id), group.isActive, group.scope.pluginParams else {
            return { true }
        }

        // Plugin preparation and state setters can enqueue native Link parameter events.
        let ids = chains.filter { group.memberIDs.contains($0.id) }.map(\.id)
        func setParamLink(_ enabled: Bool) -> Bool {
            ids.withUnsafeBufferPointer {
                si_engine_set_link_group(handle, Int32(group.index), $0.baseAddress, Int32($0.count), enabled)
            }
        }
        si_engine_pump_link_events(handle)
        guard setParamLink(false) else { return nil }
        return { setParamLink(true) }
    }

    func reportRackWarnings(_ warnings: [String]) {
        guard !warnings.isEmpty else { return }
        statusMessage = ([statusMessage].compactMap { $0 } + warnings).joined(separator: "\n")
    }

    func captureRemovedChain(_ chain: Chain) -> RemovedChainSnapshot? {
        guard let index = chains.firstIndex(where: { $0 === chain }) else { return nil }
        let slots = chain.slots.indices.map { captureRackSlot(chain, index: Int32($0)) }
        let routing = routingState(chain)
        let saved = SessionChain(name: chain.name, stereo: chain.stereo, input: chain.input, output: chain.output,
                                 trim: chain.trim, mix: chain.mix, inverted: chain.inverted, bypassed: chain.bypassed,
                                 muted: chain.muted, colorIndex: chain.colorIndex, slots: slots.compactMap(\.slot),
                                 isBus: chain.isBus, outputBusIndex: nil, pfl: chain.pfl, persistentID: chain.persistentID)
        return RemovedChainSnapshot(chain: saved, index: index, slots: slots,
                                    outputBusPersistentID: routing.outputBusPersistentID,
                                    group: rackLinkSnapshot().first { $0.memberPersistentIDs.contains(chain.persistentID) },
                                    feeders: feeders(forBus: chain.id).map {
                                        RemovedChainSnapshot.Feeder(id: $0.persistentID, routing: routingState($0), muted: $0.muted)
                                    })
    }

    func recordAddedChain(_ chain: Chain, title: String) {
        guard rackUndo.isRecording(on: self) else { return }
        recordChainLifecycle(title, id: chain.persistentID, removed: nil)
    }

    func recordChainLifecycle(_ title: String, id: UUID, removed: RemovedChainSnapshot?) {
        let added = removed == nil
        var restoreSnapshot = removed
        let remove: @MainActor (EngineController) -> Bool = { engine in
            guard let chain = engine.chain(forPersistentID: id),
                  let live = engine.captureRemovedChain(chain) else {
                engine.statusMessage = "The channel for this edit no longer exists."
                return false
            }
            if let failed = live.slots.first(where: \.stateReadFailed) {
                let action = added ? "Undo" : "Redo"
                engine.statusMessage = "\(action) cancelled: failed to read current state for \(failed.slot?.pluginName ?? chain.name)."
                return false
            }
            engine.remove(chain)
            guard engine.chain(forPersistentID: id) == nil else {
                engine.statusMessage = "Could not delete the channel."
                return false
            }
            restoreSnapshot = live
            return true
        }
        let restore: @MainActor (EngineController) -> Bool = { engine in
            guard let snapshot = restoreSnapshot else { return false }
            return engine.restoreRemovedChain(snapshot, id: id)
        }
        rackUndo.push(UndoEntry(title: title, isStructural: true,
                               undo: added ? remove : restore, redo: added ? restore : remove))
    }

    private func restoreRemovedChain(_ snapshot: RemovedChainSnapshot, id: UUID) -> Bool {
        let saved = snapshot.chain
        guard chain(forPersistentID: id) == nil, let handle,
              snapshot.feeders.allSatisfy({ chain(forPersistentID: $0.id) != nil }),
              snapshot.outputBusPersistentID.map({ chain(forPersistentID: $0)?.isBus == true }) ?? true else { return false }
        let restored = saved.isBus == true
            ? addBus(name: saved.name, stereo: saved.stereo, output: saved.output, persistentID: id)
            : addChain(named: saved.name, stereo: saved.stereo, routing: (saved.input, saved.output), persistentID: id)
        guard let chain = restored else { return false }
        var committed = false
        defer {
            if !committed {
                remove(chain)
                if self.chain(forPersistentID: id) != nil {
                    reportRackWarnings(["Could not remove the partially restored channel."])
                }
            }
        }

        placeRestoredChain(chain, at: snapshot.index)
        chain.colorIndex = saved.colorIndex
        setParams(chain, trim: saved.trim, mix: saved.mix, inverted: saved.inverted,
                  bypassed: saved.bypassed, muted: true, propagateLink: false)
        guard chain.muted else { return false }
        var warnings: [String] = []
        for slot in snapshot.slots {
            guard let index = slot.slot?.index else { continue }
            guard restoreRackSlot(slot, at: PersistentSlotAddress(chain, index), warnings: &warnings) else {
                reportRackWarnings(warnings)
                return false
            }
        }
        if let bus = snapshot.outputBusPersistentID, let outputBus = self.chain(forPersistentID: bus) {
            guard setOutputBus(chain, busID: outputBus.id, markSessionDirty: false) else { return false }
        }
        setParams(chain, muted: saved.muted, propagateLink: false)
        if chain.muted != saved.muted { warnings.append("Could not restore channel mute.") }
        if saved.pfl == true {
            if si_engine_set_chain_pfl(handle, chain.id, true) { chain.pfl = true }
            else { warnings.append("Could not restore PFL.") }
        }
        if let group = snapshot.group {
            guard linkGroups.indices.contains(group.groupIndex),
                  setLinkGroup(group.groupIndex, members: linkGroups[group.groupIndex].memberIDs.union([chain.id]),
                               scope: group.scope, markSessionDirty: true, allowInShowMode: false) else { return false }
        }
        for feeder in snapshot.feeders {
            guard let target = self.chain(forPersistentID: feeder.id),
                  applyRackRouting(feeder.routing, to: feeder.id) else {
                warnings.append("Could not restore a feeder route. The feeder remains muted.")
                continue
            }
            setParams(target, muted: feeder.muted, propagateLink: false)
            if target.muted != feeder.muted { warnings.append("Could not restore mute on “\(target.name)”.") }
        }
        reportRackWarnings(warnings)
        committed = true
        return true
    }
}
