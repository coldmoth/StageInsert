import CryptoKit
import Foundation

@MainActor
final class PluginDirtyTracker {
    private enum Baseline {
        case hash(Data)
        case unavailable
    }

    private var baselines: [UInt64: Baseline] = [:]
    private var touchedInstances: Set<UInt64> = []

    func recordEditorOpened(instanceID: UInt64, slotAddress: SlotAddress, engine: EngineController) {
        touchedInstances.insert(instanceID)
        if baselines[instanceID] == nil {
            baselines[instanceID] = stateHash(at: slotAddress, in: engine).map(Baseline.hash) ?? .unavailable
        }
    }

    func checkInstance(_ instanceID: UInt64, in engine: EngineController) {
        guard touchedInstances.contains(instanceID) else { return }
        for chain in engine.chains {
            if let index = chain.slots.firstIndex(where: { $0?.instanceID == instanceID }) {
                check(instanceID, at: SlotAddress(chain: chain.id, index: Int32(index)), in: engine)
                return
            }
        }
    }

    func refresh(in engine: EngineController) {
        var liveInstances: Set<UInt64> = []
        for chain in engine.chains {
            for (index, slot) in chain.slots.enumerated() {
                guard let id = slot?.instanceID, touchedInstances.contains(id) else { continue }
                liveInstances.insert(id)
                check(id, at: SlotAddress(chain: chain.id, index: Int32(index)), in: engine)
            }
        }
        touchedInstances = liveInstances
        baselines = baselines.filter { liveInstances.contains($0.key) }
    }

    func resetBaseline(for engine: EngineController) {
        touchedInstances.removeAll()
        baselines.removeAll()
        for address in engine.openEditors {
            guard let slot = engine.chains.first(where: { $0.id == address.chain })?.slots[Int(address.index)] else {
                continue
            }
            recordEditorOpened(instanceID: slot.instanceID, slotAddress: address, engine: engine)
        }
    }

    private func check(_ instanceID: UInt64, at address: SlotAddress, in engine: EngineController) {
        guard let hash = stateHash(at: address, in: engine) else {
            engine.markDirty()
            return
        }
        if case .hash(let baseline) = baselines[instanceID], baseline == hash { return }
        engine.markDirty()
        baselines[instanceID] = .hash(hash)
    }

    private func stateHash(at address: SlotAddress, in engine: EngineController) -> Data? {
        guard case let .success(state) = engine.readSlotStateResult(chainId: address.chain, slotIndex: address.index) else {
            return nil
        }
        return Data(SHA256.hash(data: state))
    }
}
