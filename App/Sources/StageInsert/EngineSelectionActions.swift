extension EngineController {
    var selectedChainsOrdered: [Chain] {
        chains.filter { selectedChainIDs.contains($0.id) }
    }

    func toggleMuteSelected() {
        let targets = selectedChainsOrdered
        let muted = targets.contains { !$0.muted }
        for chain in selectionControlTargets(targets) {
            setParams(chain, muted: muted)
        }
    }

    func toggleBypassSelected() {
        let targets = selectedChainsOrdered
        let bypassed = targets.contains { !$0.bypassed }
        for chain in selectionControlTargets(targets) {
            setParams(chain, bypassed: bypassed)
        }
    }

    func duplicateSelectedChains() {
        for chain in selectedChainsOrdered {
            _ = duplicateChain(chain)
        }
    }

    private func selectionControlTargets(_ targets: [Chain]) -> [Chain] {
        // setParams already propagates to the whole link group.
        let firstLinkedID = targets.first { linkedChainIDs.contains($0.id) }?.id
        return targets.filter { !linkedChainIDs.contains($0.id) || $0.id == firstLinkedID }
    }
}
