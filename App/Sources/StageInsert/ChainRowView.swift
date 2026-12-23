import SwiftUI
import CStageInsertEngine

struct ChainRowView: View {
    @ObservedObject var chain: Chain
    let engine: EngineController
    let inputs: Int32
    let outputs: Int32
    let scrollInserts: Bool
    @AppStorage("rack.showPreviews") private var previews = true
    @State private var renameRequest = 0
    @State private var insertsDropTarget = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 3) {
                HStack(spacing: 3) {
                    ChannelColorPicker(chain: chain)
                    Text(String(chain.id)).font(Desk.label.monospacedDigit())
                    ChainNameView(chain: chain, engine: engine, renameRequest: renameRequest, size: 14)
                    ChannelDeleteButton(chain: chain, engine: engine)
                }
                ChainRoutingView(chain: chain, engine: engine, inputs: inputs, outputs: outputs, compact: true)
                ChainInsertsHeader(chain: chain, engine: engine, renameRequest: $renameRequest,
                                   isDropTarget: $insertsDropTarget, compact: true)
            }.padding(.horizontal, 8).frame(width: 196)
            io(true)
            GeometryReader { proxy in
                if scrollInserts {
                    ScrollView(.horizontal) {
                        inserts.frame(width: max(464, proxy.size.width))
                    }
                } else {
                    inserts
                }
            }.frame(height: previews ? 92 : 72)
            io(false)
            VStack(spacing: 8) {
                ChainSwitchesView(chain: chain, engine: engine)
                ChainLatencyView(chain: chain)
            }.padding(.horizontal, 6).frame(width: 150)
        }
        .frame(height: previews ? 116 : 84)
        .background(Desk.surface)
        .overlay(alignment: .leading) { chain.accent.frame(width: 4) }
        .overlay {
            ChainInsertsDropOverlay(chain: chain, engine: engine, isDropTarget: $insertsDropTarget)
        }
        .overlay {
            if insertsDropTarget {
                Rectangle().strokeBorder(Desk.blue, lineWidth: 2)
                    .overlay {
                        Text("Copy Inserts")
                            .font(Desk.label)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Desk.canvas)
                            .overlay(Rectangle().strokeBorder(Desk.blue, lineWidth: Desk.hairline))
                            .foregroundStyle(Desk.blue)
                    }
                    .allowsHitTesting(false)
            } else {
                Rectangle().strokeBorder(Desk.border, lineWidth: Desk.hairline).allowsHitTesting(false)
            }
        }
    }

    private var inserts: some View {
        HStack(spacing: 3) {
            ForEach(chain.slots.indices, id: \.self) { index in
                PluginSlotView(chain: chain, engine: engine, index: index, stripWidth: nil)
                    .frame(minWidth: 0, maxWidth: .infinity)
            }
        }
    }

    private func io(_ input: Bool) -> some View {
        VStack(spacing: 7) {
            MeterView(state: input ? chain.inputMeter : chain.outputMeter, label: input ? "IN" : "OUT",
                      stereo: chain.stereo, horizontal: true,
                      reset: {
                          engine.resetChainPeak(chainId: chain.id, mask: UInt32(input ? SI_PEAK_RESET_IN : SI_PEAK_RESET_OUT))
                      },
                      resetAll: { engine.resetAllPeaks() }).frame(height: 28)
            ChainLevelsView(chain: chain, engine: engine, compact: true, input: input).frame(height: 28)
        }
        .padding(.top, 10).padding(.horizontal, 6)
        .frame(width: 184, height: previews ? 116 : 84, alignment: .top)
    }
}
