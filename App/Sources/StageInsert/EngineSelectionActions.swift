import CStageInsertEngine

enum RoutingDirection {
    case input, output
}

extension EngineController {
    var selectedChainsOrdered: [Chain] {
        chains.filter { selectedChainIDs.contains($0.id) }
    }

    func toggleMuteSelected() {
        let targets = selectedChainsOrdered
        let muted = targets.contains { !$0.muted }
        for chain in selectionControlTargets(targets.filter { $0.muted != muted }, when: \.mute) {
            setParams(chain, muted: muted)
        }
    }

    func toggleBypassSelected() {
        let targets = selectedChainsOrdered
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
            guard let group = linkGroup(for: $0.id), syncs(group.scope) else { return true }
            return handledGroups.insert(group.index).inserted
        }
    }

    func routeSelectedAscending(direction: RoutingDirection, startChannel: Int32) {
        let targets = selectedChainsOrdered
        let totalWidth = targets.reduce(Int32(0)) { $0 + routingWidth($1) }
        guard !targets.isEmpty, startChannel >= 0, startChannel <= routingChannelCount(direction) - totalWidth else { return }
        var cursor = startChannel
        let assignments = targets.map { chain in
            defer { cursor += routingWidth(chain) }
            return (chain, cursor)
        }
        applySelectedRouting(assignments, direction: direction)
    }

    func routeSelectedSame(direction: RoutingDirection, channel: Int32) {
        let targets = selectedChainsOrdered
        guard let width = targets.map(routingWidth).max(),
              channel >= 0, channel <= routingChannelCount(direction) - width else { return }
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

    private func applySelectedRouting(_ assignments: [(Chain, Int32)], direction: RoutingDirection) {
        let planned = assignments.compactMap { chain, channel -> (chain: Chain, oldInput: Int32, oldOutput: Int32, newInput: Int32, newOutput: Int32)? in
            let input = direction == .input ? channel : chain.input
            let output = direction == .output ? channel : chain.output
            guard input != chain.input || output != chain.output else { return nil }
            return (chain, chain.input, chain.output, input, output)
        }
        guard !planned.isEmpty else { return }
        for item in planned {
            let width = routingWidth(item.chain)
            let inputValid = item.chain.isBus || (item.newInput >= 0 && item.newInput + width <= audio.input_channels)
            let outputValid = item.newOutput >= 0 && item.newOutput + width <= audio.output_channels
            guard inputValid, outputValid else {
                error = "Could not change chain routing."
                return
            }
        }
        var applied: [(chain: Chain, oldInput: Int32, oldOutput: Int32)] = []
        for item in planned {
            guard applyRouting(item.chain, stereo: item.chain.stereo, input: item.newInput, output: item.newOutput) else {
                let failure = error
                for previous in applied.reversed() {
                    _ = applyRouting(previous.chain, stereo: previous.chain.stereo,
                                     input: previous.oldInput, output: previous.oldOutput)
                }
                error = failure
                return
            }
            applied.append((item.chain, item.oldInput, item.oldOutput))
        }
        markDirty()
    }

    private func routingChannelCount(_ direction: RoutingDirection) -> Int32 {
        direction == .input ? audio.input_channels : audio.output_channels
    }

    private func routingWidth(_ chain: Chain) -> Int32 { chain.stereo ? 2 : 1 }
}

func channelRoutingLabel(_ start: Int32, stereo: Bool) -> String {
    stereo ? "\(start + 1)–\(start + 2)" : "\(start + 1)"
}
