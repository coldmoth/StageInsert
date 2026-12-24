import CStageInsertEngine
import SwiftUI

struct LinkScope: Codable, Equatable {
    var trim = true
    var mix = true
    var polarity = true
    var bypass = true
    var mute = true
    var inserts = true
    var pluginParams = true
}

struct ChannelLinkGroup: Equatable, Identifiable {
    let index: Int
    var id: Int { index }
    var memberIDs: Set<Int32> = []
    var scope = LinkScope()
    var label: String { "L\(index + 1)" }
    var isActive: Bool { memberIDs.count >= 2 }
    var hasMembers: Bool { !memberIDs.isEmpty }

    var color: Color {
        switch index {
        case 0: Desk.amber
        case 1: Desk.blue
        case 2: Desk.green
        default: Desk.color(0xE07A5F)
        }
    }
}

extension EngineController {
    var anyActiveLinkGroup: Bool { linkGroups.contains(where: \.isActive) }
    var anyParamLinkActive: Bool { linkGroups.contains { $0.isActive && $0.scope.pluginParams } }

    func linkGroup(for chainID: Int32) -> ChannelLinkGroup? {
        linkGroups.first { $0.memberIDs.contains(chainID) }
    }

    @discardableResult
    func setLinkGroup(_ groupIndex: Int, members: Set<Int32>, scope: LinkScope? = nil,
                      markSessionDirty: Bool = true, allowInShowMode: Bool = false) -> Bool {
        guard !showMode || isLoadingSession || allowInShowMode else { return false }
        guard let handle, linkGroups.indices.contains(groupIndex) else { return false }
        if markSessionDirty { lastUsedLinkGroupIndex = groupIndex }
        let previous = linkGroups
        let chainIDs = chains.map(\.id)
        var updated = previous
        let valid = members.intersection(chainIDs)
        updated[groupIndex].memberIDs = valid
        if let scope { updated[groupIndex].scope = scope }
        for index in updated.indices where index != groupIndex {
            updated[index].memberIDs.subtract(valid)
        }
        guard updated != previous else { return true }
        let undoBefore = markSessionDirty && rackUndo.isRecording(on: self) ? rackLinkSnapshot() : nil
        defer { recordLinkUndo("Change Channel Links", before: undoBefore) }

        func push(_ group: ChannelLinkGroup) -> Bool {
            let ordered = group.isActive ? chainIDs.filter { group.memberIDs.contains($0) } : []
            return ordered.withUnsafeBufferPointer {
                si_engine_set_link_group(handle, Int32(group.index), $0.baseAddress, Int32($0.count),
                                         group.scope.pluginParams)
            }
        }

        // Sync the groups losing channels first, then assign the new membership.
        let order = updated.indices.filter { $0 != groupIndex } + [groupIndex]
        var pushed: [Int] = []
        for index in order where updated[index].memberIDs != previous[index].memberIDs
            || updated[index].scope.pluginParams != previous[index].scope.pluginParams {
            guard push(updated[index]) else {
                var surviving = previous
                var rollbackFailures: [String] = []
                for appliedIndex in pushed.reversed() {
                    if !push(previous[appliedIndex]) {
                        surviving[appliedIndex] = updated[appliedIndex]
                        rollbackFailures.append(previous[appliedIndex].label)
                    }
                }
                if !rollbackFailures.isEmpty {
                    linkGroups = surviving
                    markDirty()
                    error = "Could not change channel links. Could not restore \(rollbackFailures.joined(separator: ", "))."
                } else if !allowInShowMode {
                    error = "Could not change channel links."
                }
                return false
            }
            pushed.append(index)
        }
        linkGroups = updated
        if markSessionDirty { markDirty() }
        return true
    }

    func updateLinkGroupScope(_ groupIndex: Int, _ mutate: (inout LinkScope) -> Void) {
        guard !showMode || isLoadingSession else { return }
        guard linkGroups.indices.contains(groupIndex) else { return }
        var group = linkGroups[groupIndex]
        mutate(&group.scope)
        setLinkGroup(groupIndex, members: group.memberIDs, scope: group.scope)
    }

    func clearAllLinkGroups(markSessionDirty: Bool = true) {
        guard !showMode || isLoadingSession else { return }
        guard linkGroups.contains(where: \.hasMembers) else { return }
        let before = markSessionDirty && rackUndo.isRecording(on: self) ? rackLinkSnapshot() : nil
        defer { recordLinkUndo("Clear Channel Links", before: before) }
        for group in linkGroups where group.hasMembers {
            setLinkGroup(group.index, members: [], markSessionDirty: false)
        }
        if markSessionDirty { markDirty() }
    }

    func quickLinkSelection(preferredGroup: Int? = nil) {
        guard !showMode || isLoadingSession else { return }
        if selectedChainIDs.count >= 2 {
            if let group = linkGroups.first(where: { $0.memberIDs == selectedChainIDs }) {
                setLinkGroup(group.index, members: [])
                return
            }
            let anchor = selectionAnchorID.flatMap { selectedChainIDs.contains($0) ? $0 : nil }
                ?? selectedChainsOrdered.first?.id
            let preferred = preferredGroup.flatMap { linkGroups.indices.contains($0) ? $0 : nil }
            let index = preferred ?? linkGroups.first(where: { !$0.hasMembers })?.index
                ?? anchor.flatMap { linkGroup(for: $0)?.index } ?? 0
            setLinkGroup(index, members: selectedChainIDs)
        } else if let id = selectedChainIDs.first, let group = linkGroup(for: id) {
            setLinkGroup(group.index, members: group.memberIDs.subtracting([id]))
        }
    }

    func toggleChannelLink(for chain: Chain) {
        guard !showMode || isLoadingSession else { return }
        if selectedChainIDs.count >= 2 && selectedChainIDs.contains(chain.id) {
            quickLinkSelection(preferredGroup: lastUsedLinkGroupIndex)
        } else if let group = linkGroup(for: chain.id) {
            setLinkGroup(group.index, members: group.memberIDs.subtracting([chain.id]))
        } else if linkGroups.indices.contains(lastUsedLinkGroupIndex) {
            let group = linkGroups[lastUsedLinkGroupIndex]
            setLinkGroup(group.index, members: group.memberIDs.union([chain.id]))
        }
    }

    func selectLinkGroup(_ groupIndex: Int) {
        guard linkGroups.indices.contains(groupIndex), linkGroups[groupIndex].hasMembers else { return }
        lastUsedLinkGroupIndex = groupIndex
        selectChains(linkGroups[groupIndex].memberIDs)
    }

    func linkedPeers(of chain: Chain, when check: (LinkScope) -> Bool) -> [Chain] {
        guard let group = linkGroup(for: chain.id), group.isActive, check(group.scope) else { return [] }
        return chains.filter { $0.id != chain.id && group.memberIDs.contains($0.id) }
    }

    func propagateCapturedPreview(instanceID: UInt64, image: CGImage) {
        for chain in chains {
            guard let index = chain.slots.firstIndex(where: { $0?.instanceID == instanceID }),
                  let slot = chain.slots[index] else { continue }
            previews.remember(image, pluginIdentifier: slot.pluginIdentifier)
            for peer in linkedPeers(of: chain, when: { _ in true }) {
                guard let peerSlot = peer.slots[index], peerSlot.pluginIdentifier == slot.pluginIdentifier else { continue }
                previews.storeShared(image, for: peerSlot.instanceID, pluginIdentifier: slot.pluginIdentifier)
            }
            return
        }
    }
}

extension Chain {
    func visibleSlotCount(loadingSlots: [SlotAddress: String]) -> Int {
        let highest = slots.indices.last {
            slots[$0] != nil || loadingSlots[SlotAddress(chain: id, index: Int32($0))] != nil
        } ?? -1
        return min(Int(SI_MAX_SLOTS_PER_CHAIN), max(8, max(highest, missingSlots.keys.max() ?? -1) + 2))
    }
}
