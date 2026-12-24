import CStageInsertEngine
import CoreGraphics
import Foundation

extension EngineController {
    func linkedCopyOverwriteTargets(from: SlotAddress, to: SlotAddress) -> [(chainName: String, pluginName: String)] {
        guard let chain = chains.first(where: { $0.id == to.chain }) else { return [] }
        let index = Int(to.index)
        let destinations = from.chain == to.chain ? [chain] + linkedPeers(of: chain, when: \.inserts) : [chain]
        return destinations.compactMap { destination in
            guard destination.slots.indices.contains(index) else { return nil }
            if let slot = destination.slots[index] { return (destination.name, slot.name) }
            if let missing = destination.missingSlots[index] {
                return (destination.name, "\(missing.pluginName) (missing)")
            }
            return nil
        }
    }

    func swapMissingSlots(from source: Chain, fromIndex: Int, to destination: Chain, toIndex: Int) {
        let sourceSlot = source.missingSlots[fromIndex]
        let destinationSlot = destination.missingSlots[toIndex]
        if sourceSlot == nil && destinationSlot == nil { return }
        source.missingSlots[fromIndex] = destinationSlot?.atIndex(fromIndex)
        destination.missingSlots[toIndex] = sourceSlot?.atIndex(toIndex)
    }

    func reorderMissingSlots(in chain: Chain, from: Int, to: Int) {
        guard from != to else { return }
        let range = min(from, to)...max(from, to)
        let affected = chain.missingSlots.filter { range.contains($0.key) }
        guard !affected.isEmpty else { return }
        var reordered = chain.missingSlots.filter { !range.contains($0.key) }
        let shift = from < to ? -1 : 1
        for (index, slot) in affected {
            let newIndex = index == from ? to : index + shift
            reordered[newIndex] = slot.atIndex(newIndex)
        }
        chain.missingSlots = reordered
    }

    func linkedOrderBlockedPeers(from: SlotAddress, to: SlotAddress, chain: Chain, reorder: Bool) -> [String] {
        let range = min(from.index, to.index)...max(from.index, to.index)
        return linkedPeers(of: chain, when: \.inserts).filter { peer in
            loadingSlots.keys.contains { address in
                guard address.chain == peer.id else { return false }
                return reorder ? range.contains(address.index) : address.index == from.index || address.index == to.index
            }
        }.map(\.name)
    }

    private enum SlotOrderResult {
        case unchanged, applied, failed, rollbackFailed
    }

    private func applySlotOrder(_ chain: Chain, from: Int32, to: Int32, reorder: Bool) -> SlotOrderResult {
        let result = applyLiveSlotOrder(chain, from: from, to: to, reorder: reorder)
        guard from != to, result == .applied || result == .unchanged else { return result }
        let fromIndex = Int(from)
        let toIndex = Int(to)
        if reorder {
            let range = min(fromIndex, toIndex)...max(fromIndex, toIndex)
            guard result == .applied || chain.missingSlots.keys.contains(where: range.contains) else {
                return .unchanged
            }
            reorderMissingSlots(in: chain, from: fromIndex, to: toIndex)
        } else {
            guard result == .applied || chain.missingSlots[fromIndex] != nil || chain.missingSlots[toIndex] != nil else {
                return .unchanged
            }
            swapMissingSlots(from: chain, fromIndex: fromIndex, to: chain, toIndex: toIndex)
        }
        return .applied
    }

    private func applyLiveSlotOrder(_ chain: Chain, from: Int32, to: Int32, reorder: Bool) -> SlotOrderResult {
        guard let handle, chain.slots.indices.contains(Int(from)), chain.slots.indices.contains(Int(to)) else {
            return .failed
        }
        guard from != to else { return .unchanged }

        if chain.slots[Int(from)] != nil {
            let applied = reorder
                ? si_engine_reorder_slot(handle, chain.id, from, to)
                : si_engine_move_slot(handle, chain.id, from, chain.id, to)
            return applied ? .applied : .failed
        }
        if !reorder {
            guard chain.slots[Int(to)] != nil else { return .unchanged }
            return si_engine_move_slot(handle, chain.id, to, chain.id, from) ? .applied : .failed
        }

        let range = min(Int(from), Int(to))...max(Int(from), Int(to))
        var occupied = chain.slots.map { $0 != nil }
        guard occupied[range].contains(true) else { return .unchanged }

        // The empty slot travels to the destination by swapping with each neighbor.
        func swapWithGap(_ gap: Int32, neighbor: Int32) -> Bool {
            guard occupied[Int(neighbor)] else { return true }
            guard si_engine_move_slot(handle, chain.id, neighbor, chain.id, gap) else { return false }
            occupied.swapAt(Int(gap), Int(neighbor))
            return true
        }

        let step: Int32 = from < to ? 1 : -1
        var gap = from
        while gap != to {
            let neighbor = gap + step
            guard swapWithGap(gap, neighbor: neighbor) else {
                while gap != from {
                    let previous = gap - step
                    guard swapWithGap(gap, neighbor: previous) else { return .rollbackFailed }
                    gap = previous
                }
                return .failed
            }
            gap = neighbor
        }
        return .applied
    }

    func syncLinkedSlotOrder(from: SlotAddress, to: SlotAddress, chain: Chain, reorder: Bool) -> Bool {
        guard from != to else { return true }
        var appliedPeers: [Chain] = []
        for peer in linkedPeers(of: chain, when: \.inserts) {
            let result = applySlotOrder(peer, from: from.index, to: to.index, reorder: reorder)
            switch result {
            case .unchanged:
                continue
            case .applied:
                appliedPeers.append(peer)
                refreshSlots(peer)
            case .failed, .rollbackFailed:
                var rollbackFailures = result == .rollbackFailed ? [peer.name] : []
                refreshSlots(peer)
                for touched in Array(appliedPeers.reversed()) + [chain] {
                    let rollback = applySlotOrder(touched, from: to.index, to: from.index, reorder: reorder)
                    if rollback == .failed || rollback == .rollbackFailed {
                        rollbackFailures.append(touched.name)
                    }
                    refreshSlots(touched)
                }
                var message = "Could not sync plugin order on \(peer.name)."
                if !rollbackFailures.isEmpty {
                    markDirty()
                    message += " Could not restore plugin order on \(rollbackFailures.joined(separator: ", "))."
                }
                error = message
                return false
            }
        }
        return true
    }

    func recordSlotOrderUndo(source: Chain, destination: Chain, from: Int32, to: Int32, reorder: Bool) {
        guard rackUndo.isRecording(on: self) else { return }
        let sourceID = source.persistentID
        let destinationID = destination.persistentID
        let peers = source === destination ? linkedPeers(of: source, when: \.inserts).map(\.persistentID) : []

        func apply(_ engine: EngineController, reversing: Bool) -> Bool {
            let start = reversing ? to : from
            let end = reversing ? from : to
            if sourceID != destinationID {
                guard let startChain = engine.chain(forPersistentID: reversing ? destinationID : sourceID),
                      let endChain = engine.chain(forPersistentID: reversing ? sourceID : destinationID) else { return false }
                return engine.moveSlot(from: SlotAddress(chain: startChain.id, index: start),
                                       to: SlotAddress(chain: endChain.id, index: end))
            }
            let ids = [sourceID] + peers
            let targets = ids.compactMap { engine.chain(forPersistentID: $0) }
            guard targets.count == ids.count else { return false }
            var applied: [Chain] = []
            defer { engine.windows.reconcile() }
            for target in targets {
                let result = engine.applySlotOrder(target, from: start, to: end, reorder: reorder)
                switch result {
                case .unchanged: continue
                case .applied:
                    applied.append(target)
                    engine.refreshSlots(target)
                case .failed, .rollbackFailed:
                    engine.refreshSlots(target)
                    var rollbackFailed = result == .rollbackFailed
                    for changed in applied.reversed() {
                        let rolledBack = engine.applySlotOrder(changed, from: end, to: start, reorder: reorder)
                        if rolledBack == .failed || rolledBack == .rollbackFailed { rollbackFailed = true }
                        engine.refreshSlots(changed)
                    }
                    if rollbackFailed {
                        engine.markDirty()
                        engine.statusMessage = "Some plugin moves could not be rolled back."
                    }
                    return false
                }
            }
            return true
        }

        rackUndo.push(UndoEntry(title: reorder ? "Reorder Plugins" : "Move Plugin", isStructural: true,
                                undo: { apply($0, reversing: true) }, redo: { apply($0, reversing: false) }))
    }

    func slotControlSnapshot(_ chain: Chain, index: Int32, linked: Bool, power: Bool) -> [PersistentSlotAddress: Bool] {
        guard rackUndo.isRecording(on: self), let plugin = chain.slots[Int(index)] else { return [:] }
        let peers = linked ? linkedPeers(of: chain, when: \.inserts) : []
        return Dictionary(uniqueKeysWithValues: ([chain] + peers).compactMap { target in
            guard let slot = target.slots[Int(index)], slot.pluginIdentifier == plugin.pluginIdentifier else { return nil }
            return (PersistentSlotAddress(target, index), power ? slot.deactivated : slot.bypassed)
        })
    }

    func recordSlotControlUndo(before: [PersistentSlotAddress: Bool], power: Bool) {
        let after = before.keys.reduce(into: [PersistentSlotAddress: Bool]()) { result, address in
            guard let slot = chain(forPersistentID: address.chain)?.slots[Int(address.index)] else { return }
            result[address] = power ? slot.deactivated : slot.bypassed
        }
        rackUndo.recordChanges(power ? "Plugin Power" : "Plugin Bypass", structural: power, before: before, after: after) {
            engine, target, value in
            guard let chain = engine.chain(forPersistentID: target.chain) else { return false }
            let address = SlotAddress(chain: chain.id, index: target.index)
            if power {
                engine.setSlotDeactivated(address, chain: chain, deactivated: value, propagateLink: false)
                return chain.slots[Int(target.index)]?.deactivated == value
            }
            engine.setSlotBypass(address, chain: chain, bypassed: value, propagateLink: false)
            return chain.slots[Int(target.index)]?.bypassed == value
        }
    }

    func syncLinkedSlotCopies(from: SlotAddress, to: SlotAddress, chain: Chain, preview: CGImage?) {
        guard let handle else { return }
        let index = Int(to.index)
        var failed: [String] = []
        for peer in linkedPeers(of: chain, when: \.inserts) {
            let destination = SlotAddress(chain: peer.id, index: to.index)
            guard loadingSlots[destination] == nil else {
                failed.append("\(peer.name) (plugin loading)")
                continue
            }
            let replaced = peer.slots[index]
            if replaced != nil { windows.close(destination) }
            var message = [CChar](repeating: 0, count: 512)
            guard si_engine_copy_slot(handle, from.chain, from.index, peer.id, to.index, true,
                                      &message, Int32(message.count)) == 0 else {
                let detail = String(cString: message)
                failed.append(detail.isEmpty ? peer.name : "\(peer.name) (\(detail))")
                continue
            }
            if let replaced { previews.invalidate(replaced.instanceID) }
            refreshSlots(peer)
            if let preview, let clone = peer.slots[index] {
                previews.storeShared(preview, for: clone.instanceID, pluginIdentifier: clone.pluginIdentifier)
            }
        }
        if !failed.isEmpty {
            error = "Could not sync plugin copies on \(failed.joined(separator: ", "))."
        }
    }
}

private extension SessionSlot {
    func atIndex(_ index: Int) -> SessionSlot {
        SessionSlot(index: Int32(index), pluginIdentifier: pluginIdentifier, pluginName: pluginName,
                    format: format, bypassed: bypassed, deactivated: deactivated, stateBase64: stateBase64)
    }
}
