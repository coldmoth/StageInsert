import CStageInsertEngine
import Foundation

enum RoutingDirection {
    case input, output
}

extension EngineController {
    var selectedChainsOrdered: [Chain] {
        chains.filter { selectedChainIDs.contains($0.id) }
    }

    func toggleMuteSelected() {
        let targets = selectedChainsOrdered
        guard !targets.isEmpty else { return }
        rackUndo.endCoalescedMixerEdit(engine: self)
        rackUndo.beginMixerEdit(title: "Mute Selection", chains: targets, engine: self)
        defer { rackUndo.endCoalescedMixerEdit(engine: self) }
        let muted = targets.contains { !$0.muted }
        for chain in selectionControlTargets(targets.filter { $0.muted != muted }, when: \.mute) {
            setParams(chain, muted: muted)
        }
    }

    func toggleBypassSelected() {
        let targets = selectedChainsOrdered
        guard !targets.isEmpty else { return }
        rackUndo.endCoalescedMixerEdit(engine: self)
        rackUndo.beginMixerEdit(title: "Bypass Selection", chains: targets, engine: self)
        defer { rackUndo.endCoalescedMixerEdit(engine: self) }
        let bypassed = targets.contains { !$0.bypassed }
        for chain in selectionControlTargets(targets.filter { $0.bypassed != bypassed }, when: \.bypass) {
            setParams(chain, bypassed: bypassed)
        }
    }

    func duplicateSelectedChains() {
        for chain in selectedChainsOrdered {
            _ = duplicateChain(chain)
        }
    }

    private func selectionControlTargets(_ targets: [Chain], when syncs: (LinkScope) -> Bool) -> [Chain] {
        var handledGroups = Set<Int>()
        return targets.filter {
            guard let group = linkGroup(for: $0.id), group.isActive, syncs(group.scope) else { return true }
            return handledGroups.insert(group.index).inserted
        }
    }

    func routeSelectedAscending(direction: RoutingDirection, startChannel: Int32) {
        let targets = selectedChainsOrdered
        let totalWidth = targets.reduce(Int32(0)) { $0 + routingWidth($1) }
        guard !targets.isEmpty,
              startChannel == -1 || (startChannel >= 0 && startChannel <= routingChannelCount(direction) - totalWidth)
        else { return }
        var cursor = startChannel
        let assignments = targets.map { chain in
            defer { if cursor >= 0 { cursor += routingWidth(chain) } }
            return (chain, cursor)
        }
        applySelectedRouting(assignments, direction: direction)
    }

    func routeSelectedSame(direction: RoutingDirection, channel: Int32) {
        let targets = selectedChainsOrdered
        guard let width = targets.map(routingWidth).max(),
              channel == -1 || (channel >= 0 && channel <= routingChannelCount(direction) - width)
        else { return }
        applySelectedRouting(targets.map { ($0, channel) }, direction: direction)
    }

    func ascendingStartOptions(direction: RoutingDirection, channelCount: Int32) -> [(start: Int32, label: String)] {
        let targets = selectedChainsOrdered
        guard let first = targets.first, let last = targets.last else { return [] }
        let totalWidth = targets.reduce(Int32(0)) { $0 + routingWidth($1) }
        let maxStart = min(channelCount, routingChannelCount(direction)) - totalWidth
        guard maxStart >= 0 else { return [] }
        return (0...maxStart).map { start in
            let firstLabel = channelRoutingLabel(start, stereo: first.stereo)
            let lastLabel = channelRoutingLabel(start + totalWidth - routingWidth(last), stereo: last.stereo)
            return (start, "\(firstLabel) → \(lastLabel)")
        }
    }

    func applyRouting(_ chain: Chain, stereo: Bool, input: Int32, output: Int32) -> Bool {
        guard let handle else { return false }
        guard si_engine_set_chain_routing(handle, chain.id, stereo, input, output) else {
            error = "Could not change chain routing."
            return false
        }
        chain.stereo = stereo
        chain.input = input
        chain.output = output
        refreshSlots(chain)
        return true
    }

    func unassignOutput(for chain: Chain) {
        applySelectedRouting([(chain, -1)], direction: .output)
    }

    private func applySelectedRouting(_ assignments: [(Chain, Int32)], direction: RoutingDirection) {
        guard !showMode, let handle else { return }
        let planned = assignments.filter { chain, channel in
            if direction == .input { return !chain.isBus && channel != chain.input }
            return channel != chain.output || (channel == -1 && chain.outputBusID != 0)
        }
        guard !planned.isEmpty else { return }
        let before = routingUndoSnapshot()
        defer { recordRoutingUndo("Route Channels", before: before) }
        var applied: [(chain: Chain, input: Int32, output: Int32, bus: Int32)] = []
        var failure: String?
        for (chain, channel) in planned {
            let input = direction == .input ? channel : chain.input
            let output = direction == .output ? channel : chain.output
            let previous = (chain, chain.input, chain.output, chain.outputBusID)
            guard applyRouting(chain, stereo: chain.stereo, input: input, output: output) else {
                failure = error ?? "Could not change chain routing."
                break
            }
            applied.append(previous)
            if direction == .output && channel == -1 && chain.outputBusID != 0 {
                // Clear the stored hardware destination before disconnecting the bus.
                guard si_engine_set_chain_output_bus(handle, chain.id, 0) else {
                    failure = "Could not change the bus routing."
                    break
                }
                chain.outputBusID = 0
            }
        }
        if let failure {
            for previous in applied.reversed() {
                if previous.chain.outputBusID != previous.bus {
                    guard si_engine_set_chain_output_bus(handle, previous.chain.id, previous.bus) else {
                        markDirty()
                        continue
                    }
                    previous.chain.outputBusID = previous.bus
                }
                if !applyRouting(previous.chain, stereo: previous.chain.stereo, input: previous.input, output: previous.output) {
                    markDirty()
                }
            }
            error = failure
            return
        }
        markDirty()
    }

    private func routingChannelCount(_ direction: RoutingDirection) -> Int32 {
        direction == .input ? audio.input_channels : audio.output_channels
    }

    private func routingWidth(_ chain: Chain) -> Int32 { chain.stereo ? 2 : 1 }
}

func channelRoutingLabel(_ start: Int32, stereo: Bool) -> String {
    guard start >= 0 else { return "—" }
    let first = Int(start) + 1
    return stereo ? "\(first)–\(first + 1)" : "\(first)"
}
