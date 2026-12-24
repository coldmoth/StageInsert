import CStageInsertEngine

extension EngineController {
    var insertChains: [Chain] { chains.filter { !$0.isBus } }
    var busChains: [Chain] { chains.filter(\.isBus) }

    func feeders(forBus busID: Int32) -> [Chain] {
        chains.filter { !$0.isBus && $0.outputBusID == busID }
    }

    @discardableResult
    func addBus(name: String? = nil, stereo: Bool = true, output: Int32? = nil) -> Chain? {
        guard !showMode, let handle else { return nil }
        let title = name ?? "Bus \(busChains.count + 1)"
        let channel = output ?? 0
        let id = si_engine_add_bus(handle, title, stereo, channel)
        guard id > 0 else {
            error = "Could not add the bus."
            return nil
        }
        let bus = Chain(id: id, name: title, isBus: true)
        bus.stereo = stereo
        bus.output = channel
        append(bus)
        return bus
    }

    @discardableResult
    func setOutputBus(_ chain: Chain, busID: Int32, markSessionDirty: Bool = true) -> Bool {
        guard !showMode, let handle, !chain.isBus else { return false }
        guard chain.outputBusID != busID else { return true }
        guard si_engine_set_chain_output_bus(handle, chain.id, busID) else {
            error = "Could not change the bus routing."
            return false
        }
        chain.outputBusID = busID
        if markSessionDirty { markDirty() }
        return true
    }

    func routeToHardware(_ chain: Chain, output: Int32) {
        guard !showMode else { return }
        if output != chain.output {
            guard applyRouting(chain, stereo: chain.stereo, input: chain.input, output: output) else { return }
            markDirty()
        }
        if !chain.isBus { setOutputBus(chain, busID: 0) }
    }

    var requiredAutoPatchChannels: Int32 {
        insertChains.reduce(0) { $0 + ($1.stereo ? 2 : 1) }
    }

    func autoPatchOneToOne() {
        guard !showMode else { return }
        let required = requiredAutoPatchChannels
        guard required <= min(audio.input_channels, audio.output_channels) else {
            error = "Auto 1:1 requires \(required) hardware inputs and outputs."
            return
        }
        let previous = insertChains.map {
            (chain: $0, stereo: $0.stereo, input: $0.input, output: $0.output, busID: $0.outputBusID)
        }
        var channel: Int32 = 0
        var changed = false
        for (index, saved) in previous.enumerated() {
            let chain = saved.chain
            let needsRouting = saved.input != channel || saved.output != channel
            let routed = !needsRouting || applyRouting(chain, stereo: saved.stereo, input: channel, output: channel)
            guard routed, setOutputBus(chain, busID: 0, markSessionDirty: false) else {
                var rollbackFailures: [String] = []
                for original in previous.prefix(index + 1).reversed() {
                    let touched = original.chain
                    let busRestored = setOutputBus(touched, busID: original.busID, markSessionDirty: false)
                    let needsRestore = touched.stereo != original.stereo
                        || touched.input != original.input || touched.output != original.output
                    let routingRestored = !needsRestore || applyRouting(touched, stereo: original.stereo,
                                                                       input: original.input, output: original.output)
                    if !busRestored || !routingRestored { rollbackFailures.append(touched.name) }
                }
                var message = "Could not apply Auto 1:1 routing on \(chain.name)."
                if !rollbackFailures.isEmpty {
                    markDirty()
                    message += " Could not restore routing on \(rollbackFailures.joined(separator: ", "))."
                }
                error = message
                return
            }
            if needsRouting || saved.busID != 0 { changed = true }
            channel += saved.stereo ? 2 : 1
        }
        if changed { markDirty() }
    }
}
