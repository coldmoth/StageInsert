import SwiftUI

struct ChainRowView: View {
    @ObservedObject var chain: Chain
    let engine: EngineController
    let inputs: Int32
    let outputs: Int32

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                ChainNameView(chain: chain, engine: engine)
                ChainRoutingView(chain: chain, engine: engine, inputs: inputs, outputs: outputs)
            }.frame(width: 161)
            HStack(spacing: 2) {
                ForEach(chain.slots.indices, id: \.self) { index in
                    PluginSlotView(chain: chain, engine: engine, index: index, compact: true)
                        .frame(minWidth: 49, maxWidth: .infinity)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                MeterView(state: chain.inputMeter, label: "IN", stereo: chain.stereo, horizontal: true) { engine.resetClips(chain) }
                MeterView(state: chain.outputMeter, label: "OUT", stereo: chain.stereo, horizontal: true) { engine.resetClips(chain) }
            }
            ChainLevelsView(chain: chain, engine: engine, compact: true).frame(width: 142)
            VStack(spacing: 2) {
                ChainSwitchesView(chain: chain, engine: engine)
                ChainLatencyView(chain: chain)
            }.fixedSize()
            ChainDeleteView(chain: chain, engine: engine)
        }
        .padding(.horizontal, 6)
        .frame(height: 56)
        .background(Desk.surface)
        .overlay(Rectangle().strokeBorder(Desk.border, lineWidth: Desk.hairline))
    }
}
