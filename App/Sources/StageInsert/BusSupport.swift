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
    func setOutputBus(_ chain: Chain, busID: Int32) -> Bool {
        guard !showMode, let handle, !chain.isBus else { return false }
        guard chain.outputBusID != busID else { return true }
        guard si_engine_set_chain_output_bus(handle, chain.id, busID) else {
            error = "Could not change the bus routing."
            return false
        }
        chain.outputBusID = busID
        markDirty()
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
        var channel: Int32 = 0
        for chain in insertChains {
            if chain.input != channel || chain.output != channel {
                guard applyRouting(chain, stereo: chain.stereo, input: channel, output: channel) else { return }
                markDirty()
            }
            guard setOutputBus(chain, busID: 0) else { return }
            channel += chain.stereo ? 2 : 1
        }
    }
}
