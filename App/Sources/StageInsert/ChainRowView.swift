import SwiftUI
import CStageInsertEngine

struct ChainRowView: View {
    @ObservedObject var chain: Chain
    @ObservedObject private var dragState = ChainReorderDragState.shared
    let position: Int
    let engine: EngineController
    let isSelected: Bool
    var isSearchDimmed = false
    var isActiveSearchMatch = false
    let linkGroup: ChannelLinkGroup?
    let selectedCount: Int
    let loadingSlots: [SlotAddress: String]
    let inputs: Int32
    let outputs: Int32
    let scrollInserts: Bool
    let rowHeight: CGFloat
    @State private var renameRequest = 0
    @State private var isRenaming = false
    @State private var insertsDropTarget = false
    @State private var reorderDropTarget = false
    @State private var rowWidth: CGFloat = 0

    var body: some View {
        let selected = isSelected && !reorderDropTarget
        let ghostSize = CGSize(width: rowWidth, height: rowHeight)
        let visibleSlots = chain.visibleSlotCount(loadingSlots: loadingSlots)
        let slotHeight = max(60, rowHeight - 24)
        HStack(spacing: 0) {
            VStack(spacing: 3) {
                ChainHeaderView(chain: chain, position: position, engine: engine,
                                isSelected: selected, axis: .vertical, ghostSize: ghostSize,
                                renameRequest: renameRequest, isRenaming: $isRenaming,
                                nameSize: 14)
                ChainRoutingView(chain: chain, engine: engine, inputs: inputs, outputs: outputs,
                                 isSelected: isSelected, selectedCount: selectedCount, compact: true)
                ChainInsertsHeader(chain: chain, engine: engine, renameRequest: $renameRequest,
                                   isDropTarget: $insertsDropTarget, showsBypass: false)
            }.padding(.horizontal, 8).frame(width: 196)
            io(true)
            HStack(spacing: 3) {
                ChainInsertsPowerButton(chain: chain, engine: engine)
                GeometryReader { proxy in
                    if scrollInserts || visibleSlots > 8 {
                        ScrollView(.horizontal) {
                            inserts(count: visibleSlots, height: slotHeight)
                                .frame(width: max(CGFloat(visibleSlots) * 58, proxy.size.width))
                        }
                    } else {
                        inserts(count: visibleSlots, height: slotHeight)
                    }
                }
            }
            .frame(height: slotHeight)
            .background(Desk.bay, in: RoundedRectangle(cornerRadius: Desk.Radius.slot))
            io(false)
            VStack(spacing: 8) {
                ChainSwitchesView(chain: chain, engine: engine)
                HStack {
                    ChainLatencyView(chain: chain)
                    Spacer(minLength: 4)
                    ChannelLinkButton(chain: chain, engine: engine, linkGroup: linkGroup,
                                      isSelected: isSelected, selectedCount: selectedCount)
                }
            }.padding(.horizontal, 6).frame(width: 150)
        }
        .frame(height: rowHeight)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
        .background {
            RoundedRectangle(cornerRadius: Desk.Radius.card)
                .fill(Desk.surface)
                .overlay {
                    RoundedRectangle(cornerRadius: Desk.Radius.card)
                        .fill(Desk.blue.opacity(selected ? 0.09 : 0))
                        .allowsHitTesting(false)
                }
                .overlay {
                    ChainReorderDragSource(chain: chain, position: position, engine: engine, enabled: !isRenaming,
                                           axis: .vertical, ghostSize: ghostSize, isSelected: isSelected,
                                           showHandCursor: false)
                }
        }
        .overlay(alignment: .leading) {
            chain.accent.frame(width: 4)
                .overlay {
                    ChainReorderDragSource(chain: chain, position: position, engine: engine, enabled: !isRenaming,
                                           axis: .vertical, ghostSize: ghostSize, isSelected: isSelected)
                }
        }
        .clipShape(RoundedRectangle(cornerRadius: Desk.Radius.card))
        .overlay {
            ChainInsertsDropOverlay(chain: chain, engine: engine, isDropTarget: $insertsDropTarget)
        }
        .overlay {
            if insertsDropTarget && !engine.showMode {
                RoundedRectangle(cornerRadius: Desk.Radius.card).strokeBorder(Desk.blue, lineWidth: 2)
                    .overlay {
                        Text("Copy Inserts")
                            .font(Desk.label)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Desk.bay, in: RoundedRectangle(cornerRadius: Desk.Radius.control))
                            .foregroundStyle(Desk.blue)
                    }
                    .allowsHitTesting(false)
            } else if isActiveSearchMatch || selected {
                RoundedRectangle(cornerRadius: Desk.Radius.card)
                    .strokeBorder(Desk.blue.opacity(isActiveSearchMatch ? 1 : 0.8), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            ChainReorderDropOverlay(chain: chain, engine: engine, axis: .vertical, isDropTarget: $reorderDropTarget)
        }
        .opacity(dragState.draggingChainID == chain.id ? 0.35 : 1)
        .opacity(isSearchDimmed ? 0.42 : 1)
        .animation(.easeOut(duration: 0.12), value: dragState.draggingChainID == chain.id)
        .animation(.easeOut(duration: 0.14), value: isSelected)
    }

    private func inserts(count: Int, height: CGFloat) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<count, id: \.self) { index in
                PluginSlotView(chain: chain, engine: engine, index: index, stripWidth: nil, listSlotHeight: height)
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
        .frame(width: 184, height: rowHeight, alignment: .top)
    }
}
