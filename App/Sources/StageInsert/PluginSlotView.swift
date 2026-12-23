import SwiftUI

struct PluginSlotView: View {
    @ObservedObject var chain: Chain
    @ObservedObject var engine: EngineController
    @ObservedObject private var store: PluginPreviewStore
    let index: Int
    let stripWidth: CGFloat?
    let listSlotHeight: CGFloat?
    @AppStorage("rack.showPreviews") private var previews = true
    @State private var cue: SlotCue?
    @State private var open = false
    @State private var hovered = false

    init(chain: Chain, engine: EngineController, index: Int, stripWidth: CGFloat?, listSlotHeight: CGFloat? = nil) {
        self.chain = chain
        self.engine = engine
        self.index = index
        self.stripWidth = stripWidth
        self.listSlotHeight = listSlotHeight
        store = engine.previews
    }

    private var list: Bool { stripWidth == nil }
    private var address: SlotAddress { SlotAddress(chain: chain.id, index: Int32(index)) }
    private var slot: Slot? { chain.slots[index] }
    private var image: CGImage? { previews ? slot.flatMap { store.image($0.instanceID, pluginIdentifier: $0.pluginIdentifier) } : nil }

    private func height(_ image: CGImage?) -> CGFloat {
        guard let width = stripWidth else { return listSlotHeight ?? 92 }
        guard image != nil else { return 28 }
        return width < 208 ? 68 : width < 288 ? 96 : width < 352 ? 116 : 132
    }

    private func slotTooltip(_ slot: Slot?) -> String {
        guard let slot else { return "Add plugin" }
        let lat = slot.latency > 0 ? " · \(Desk.ms(slot.latency))" : ""
        return "\(slot.name) (\(slot.format)\(lat))"
    }

    var body: some View {
        let loadingName = engine.loadingSlots[address]
        let frame = image
        GeometryReader { proxy in
            ZStack {
                if let loadingName {
                    loadingIndicator(loadingName)
                } else {
                    if let slot {
                        content(slot, frame, proxy.size.width)
                    } else {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Desk.muted)
                    }
                    PluginDragCoordinator(chain: chain, engine: engine, index: index, list: list, cue: $cue)
                        .accessibilityLabel(slot?.name ?? "Add plugin to slot \(index + 1)")
                        .help(slotTooltip(slot))
                    if let slot { controls(slot, hasPreview: frame != nil) }
                    if let cue { feedback(cue).allowsHitTesting(false) }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .background(loadingName == nil && (open || hovered) ? Desk.active : Desk.control)
            .overlay {
                Rectangle()
                    .strokeBorder(loadingName != nil || open ? Desk.blue : hovered ? Desk.secondary : Desk.border,
                                  lineWidth: Desk.hairline)
                    .allowsHitTesting(false)
            }
        }
        .font(Desk.label.monospacedDigit())
        .frame(height: height(frame))
        .onReceive(engine.$openEditors) { open = $0.contains(address) }
        .onChange(of: loadingName) { _, name in
            if name != nil { cue = nil }
        }
        .onHover { hovered = $0 }
    }

    private func loadingIndicator(_ name: String) -> some View {
        let layout = list ? AnyLayout(VStackLayout(spacing: 3)) : AnyLayout(HStackLayout(spacing: 5))
        return layout {
            ProgressView().controlSize(.mini)
            Text(name)
                .foregroundStyle(Desk.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 4)
        .help("Loading \(name)…")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading \(name)…")
    }

    private func previewBackdrop(_ frame: CGImage, slot: Slot) -> some View {
        ZStack(alignment: .bottom) {
            Image(decorative: frame, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Desk.canvas)

            LinearGradient(
                colors: [Color.clear, Desk.canvas.opacity(0.82), Desk.canvas.opacity(0.94)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 24)
            .overlay(alignment: .bottom) {
                HStack(spacing: 4) {
                    Text(slot.name)
                        .font(.system(size: list ? 9.5 : 10, weight: .semibold))
                        .foregroundStyle(Desk.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    if slot.latency > 0 {
                        Text(String(format: "%.1fms", slot.latency))
                            .font(.system(size: 8.5, design: .monospaced).monospacedDigit())
                            .foregroundStyle(slot.latency >= 5 ? Desk.amber : Desk.secondary)
                            .fixedSize()
                    }
                }
                .padding(.horizontal, 5)
                .padding(.bottom, 3)
            }
            .allowsHitTesting(false)
        }
        .clipped()
    }

    @ViewBuilder private func content(_ slot: Slot, _ frame: CGImage?, _ width: CGFloat) -> some View {
        if let frame {
            previewBackdrop(frame, slot: slot)
        } else {
            let title = Text(slot.name).lineLimit(1).truncationMode(.tail)
            let latency = Text(String(format: "%.1fms", slot.latency))
                .font(.system(size: 9, design: .monospaced).monospacedDigit())
                .foregroundStyle(slot.latency >= 5 ? Desk.amber : Desk.secondary)
            if stripWidth != nil {
                HStack(spacing: 4) {
                    title.frame(maxWidth: .infinity, alignment: .leading)
                    if slot.latency > 0 { latency.fixedSize() }
                }
                .lineLimit(1)
                .padding(.leading, 22)
                .padding(.trailing, 22)
            } else {
                VStack(spacing: 2) {
                    title.font(.system(size: 10, weight: .semibold))
                    if slot.latency > 0 {
                        latency
                    } else if width >= 64 {
                        Text(slot.format).font(.system(size: 9)).foregroundStyle(Desk.muted)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.top, 16)
            }
        }
    }

    private func controls(_ slot: Slot, hasPreview: Bool) -> some View {
        HStack(spacing: 0) {
            Button {
                engine.setSlotBypass(address, chain: chain, bypassed: !slot.bypassed)
            } label: {
                ZStack {
                    if hasPreview {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Desk.canvas.opacity(0.76))
                            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Desk.border.opacity(0.8), lineWidth: Desk.hairline))
                            .frame(width: 16, height: 16)
                    }
                    Circle()
                        .fill(slot.bypassed ? Desk.amber : Desk.green)
                        .frame(width: 6, height: 6)
                }
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
            }
            .help(slot.bypassed ? "Enable plugin" : "Bypass plugin")

            Spacer(minLength: 0)

            if hovered {
                Button { engine.unload(address, chain: chain) } label: {
                    ZStack {
                        if hasPreview {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Desk.canvas.opacity(0.84))
                                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Desk.border.opacity(0.8), lineWidth: Desk.hairline))
                                .frame(width: 16, height: 16)
                        }
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Desk.red)
                    }
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
                }
                .help("Remove plugin")
            }
        }
        .buttonStyle(.plain)
        .padding(hasPreview ? 2 : 0)
        .frame(maxHeight: .infinity, alignment: (hasPreview || list) ? .top : .center)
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
