import SwiftUI

struct PluginSlotView: View {
    @ObservedObject var chain: Chain
    let engine: EngineController
    @ObservedObject private var store: PluginPreviewStore
    let index: Int
    let stripWidth: CGFloat?
    @AppStorage("rack.showPreviews") private var previews = true
    @State private var cue: SlotCue?
    @State private var open = false
    @State private var hovered = false

    init(chain: Chain, engine: EngineController, index: Int, stripWidth: CGFloat?) {
        self.chain = chain
        self.engine = engine
        self.index = index
        self.stripWidth = stripWidth
        store = engine.previews
    }

    private var list: Bool { stripWidth == nil }
    private var address: SlotAddress { SlotAddress(chain: chain.id, index: Int32(index)) }
    private var slot: Slot? { chain.slots[index] }
    private var image: CGImage? { previews ? slot.flatMap { store.image($0.instanceID) } : nil }

    private func height(_ image: CGImage?) -> CGFloat {
        guard let width = stripWidth else { return previews ? 84 : 72 }
        guard image != nil else { return 30 }
        return width < 208 ? 34 : width < 288 ? 54 : width < 352 ? 100 : 118
    }

    var body: some View {
        let frame = image
        GeometryReader { proxy in
            ZStack {
                if let slot {
                    content(slot, frame, proxy.size.width)
                } else {
                    Image(systemName: "plus").foregroundStyle(Desk.muted)
                }
                PluginDragCoordinator(chain: chain, engine: engine, index: index, list: list, cue: $cue)
                    .accessibilityLabel(slot?.name ?? "Add plugin to slot \(index + 1)")
                    .help(slot?.name ?? "Add plugin")
                if let slot { controls(slot) }
                if let cue { feedback(cue).allowsHitTesting(false) }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .background(open ? Desk.active : Desk.control)
            .overlay(Rectangle().strokeBorder(open ? Desk.blue : Desk.border, lineWidth: Desk.hairline).allowsHitTesting(false))
        }
        .font(Desk.label.monospacedDigit())
        .frame(height: height(frame))
        .onReceive(engine.$openEditors) { open = $0.contains(address) }
        .onHover { hovered = $0 }
    }

    private func thumbnail(_ frame: CGImage) -> some View {
        Image(decorative: frame, scale: 1).resizable().aspectRatio(contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Desk.canvas)
            .overlay(Rectangle().strokeBorder(Desk.border, lineWidth: Desk.hairline))
    }

    @ViewBuilder private func content(_ slot: Slot, _ frame: CGImage?, _ width: CGFloat) -> some View {
        let title = Text(slot.name).lineLimit(1).truncationMode(.tail)
        let format = Text(slot.format).foregroundStyle(Desk.secondary)
        let latency = Text(String(format: "%.1f ms", slot.latency)).foregroundStyle(slot.latency >= 5 ? Desk.amber : Desk.secondary)
        if let stripWidth {
            let header = HStack(spacing: 3) {
                title.frame(maxWidth: .infinity, alignment: .leading)
                if stripWidth >= 252 { format }
                if frame == nil || stripWidth >= 288 { latency }
            }.lineLimit(1).frame(height: 24).padding(.horizontal, 24)
            if let frame, stripWidth >= 288 {
                VStack(spacing: 1) { header; thumbnail(frame).padding(3) }
            } else if let frame {
                HStack(spacing: 3) {
                    thumbnail(frame).frame(width: stripWidth < 208 ? 44 : 84, height: stripWidth < 208 ? 28 : 48)
                    VStack(alignment: .leading, spacing: 1) {
                        title
                        if stripWidth >= 208 { HStack(spacing: 2) { format; latency }.lineLimit(1).minimumScaleFactor(0.7) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.padding(.horizontal, 24)
            } else { header }
        } else {
            VStack(spacing: 1) {
                title
                if width >= 72 { HStack(spacing: 2) { format; latency }.lineLimit(1).minimumScaleFactor(0.7) }
                if let frame { thumbnail(frame).frame(height: 32) }
            }.padding(.horizontal, 2).padding(.bottom, 24)
        }
    }

    private func controls(_ slot: Slot) -> some View {
        HStack(spacing: 0) {
            Button {
                engine.setSlotBypass(address, chain: chain, bypassed: !slot.bypassed)
            } label: {
                Circle().fill(slot.bypassed ? Desk.amber : Desk.green).frame(width: 6, height: 6)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }.help(slot.bypassed ? "Enable plugin" : "Bypass plugin")
            Spacer(minLength: 0)
            if hovered {
                Button { engine.unload(address, chain: chain) } label: {
                    Image(systemName: "xmark").foregroundStyle(Desk.red).frame(width: 24, height: 24).contentShape(Rectangle())
                }.help("Remove plugin")
            }
        }.buttonStyle(.plain)
        .frame(maxHeight: .infinity, alignment: list ? .bottom : (stripWidth ?? 0) >= 288 ? .top : .center)
    }

    @ViewBuilder private func feedback(_ cue: SlotCue) -> some View {
        if case .insert(let after) = cue {
            Rectangle().fill(Desk.blue).frame(width: list ? 2 : nil, height: list ? nil : 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: list ? (after ? .trailing : .leading) : (after ? .bottom : .top))
        } else {
            Rectangle().strokeBorder(Desk.blue, lineWidth: 2)
                .overlay {
                    Text(cue.label).multilineTextAlignment(.center).padding(3)
                        .background(Desk.canvas).foregroundStyle(Desk.blue)
                }
        }
    }
}
