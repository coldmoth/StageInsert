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
        let missing = slot == nil && loadingName == nil ? chain.missingSlots[index] : nil
        let frame = image
        GeometryReader { proxy in
            ZStack {
                if let loadingName {
                    loadingIndicator(loadingName)
                } else {
                    if let slot {
                        content(slot, frame, proxy.size.width)
                    } else if let missing {
                        missingContent(missing)
                    } else if !engine.showMode {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Desk.muted)
                    }
                    if slot != nil || missing != nil || !engine.showMode {
                        PluginDragCoordinator(chain: chain, engine: engine, index: index, list: list,
                                              previewImage: frame, cue: $cue)
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .accessibilityLabel(missing.map { "\($0.pluginName), missing" } ?? slot?.name ?? "Add plugin to slot \(index + 1)")
                            .help(missing.map { "\($0.pluginName) is unavailable. Its saved plugin state is preserved when you save the session." } ?? slotTooltip(slot))
                    }
                    if let slot { controls(slot, hasPreview: frame != nil) }
                    if missing != nil, hovered, !engine.showMode {
                        DeskRemoveButton(size: 22, title: "Remove missing plugin") {
                            engine.clearMissingSlot(chain, index: index)
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: list ? .topTrailing : .trailing)
                    }
                    if let cue, !engine.showMode { feedback(cue).allowsHitTesting(false) }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .background(missing != nil ? Desk.bay : open || hovered ? Desk.active : slot != nil || loadingName != nil ? Desk.control : Desk.bay)
            .clipShape(RoundedRectangle(cornerRadius: Desk.Radius.slot))
            .overlay {
                if missing != nil {
                    RoundedRectangle(cornerRadius: Desk.Radius.slot)
                        .strokeBorder(Desk.amber.opacity(0.55), lineWidth: 1)
                        .allowsHitTesting(false)
                } else if loadingName != nil || open || hovered || slot != nil {
                    RoundedRectangle(cornerRadius: Desk.Radius.slot)
                        .strokeBorder(loadingName != nil || open ? Desk.blue : hovered ? Desk.secondary.opacity(0.6) : Desk.border,
                                      lineWidth: Desk.hairline)
                        .allowsHitTesting(false)
                }
            }
        }
        .font(Desk.label.monospacedDigit())
        .frame(height: height(frame))
        .onReceive(engine.$openEditors) { open = $0.contains(address) }
        .onChange(of: loadingName) { _, name in
            if name != nil { cue = nil }
        }
        .onChange(of: engine.showMode) { _, locked in
            if locked { cue = nil }
        }
        .onHover { hovered = $0 }
    }

    private func missingContent(_ missing: SessionSlot) -> some View {
        let layout = list ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 5))
        return layout {
            Text(missing.pluginName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Desk.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: list ? .center : .leading)
            Text("MISSING")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(Desk.amber)
                .fixedSize()
        }
        .padding(.leading, 5)
        .padding(.trailing, list || engine.showMode ? 5 : 22)
        .allowsHitTesting(false)
    }

    private func loadingIndicator(_ name: String) -> some View {
        let load = engine.activeSlotLoads[address]
        let pluginName = load?.pluginName ?? name
        let elapsedMs = load?.elapsedMs ?? 0
        let elapsed = String(format: "%.1fs", Double(elapsedMs) / 1000)
        let phase = load?.phase ?? .queued
        let tooltip = "Loading \(pluginName) (\(phase.label) · \(elapsed))"
        let layout = list ? AnyLayout(VStackLayout(spacing: 3)) : AnyLayout(HStackLayout(spacing: 5))
        return layout {
            ProgressView().controlSize(.mini)
            Text(pluginName)
                .foregroundStyle(Desk.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            if elapsedMs >= 1000 {
                Text(elapsed)
                    .font(Desk.number.monospacedDigit())
                    .foregroundStyle(elapsedMs >= 10_000 ? Desk.red : elapsedMs >= 3000 ? Desk.amber : Desk.secondary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, list ? 16 : 0)
        .padding(.trailing, list ? 0 : 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .help(tooltip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tooltip)
        .overlay(alignment: list ? .topTrailing : .trailing) {
            Button { engine.cancelPluginLoad(at: address) } label: {
                Text("×")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Desk.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel plugin load")
            .help("Cancel plugin load")
        }
    }

    private func previewBackdrop(_ frame: CGImage, slot: Slot) -> some View {
        ZStack(alignment: .bottom) {
            Image(decorative: frame, scale: 1)
                .resizable()
                .opacity(slot.deactivated ? 0.35 : 1)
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
                let title = Text(slot.name)
                    .font(.system(size: list ? 9.5 : 10, weight: .semibold))
                    .foregroundStyle(slot.deactivated ? Desk.muted : Desk.text)
                    .lineLimit(1)
                Group {
                    if list {
                        VStack(alignment: .leading, spacing: 0) {
                            title
                            latencyReadout(slot, size: 8.5)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        HStack(spacing: 4) {
                            title.frame(maxWidth: .infinity, alignment: .leading)
                            latencyReadout(slot, size: 8.5).fixedSize()
                        }
                    }
                }
                .padding(.horizontal, 5)
                .padding(.bottom, 3)
            }
            .allowsHitTesting(false)
        }
        .clipped()
    }

    private func latencyReadout(_ slot: Slot, size: CGFloat, fallback: String = "") -> some View {
        let visible = slot.deactivated || slot.latency > 0
        let title = slot.deactivated ? "OFF" : String(format: "%.1fms", slot.latency)
        return Text("99.9ms").hidden()
            .overlay(alignment: .trailing) {
                Text(visible ? title : fallback)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(!visible || slot.deactivated || slot.bypassed
                                     ? Desk.muted : slot.latency >= 5 ? Desk.amber : Desk.secondary)
            }
            .font(.system(size: size, design: .monospaced).monospacedDigit())
            .accessibilityHidden(!visible && fallback.isEmpty)
    }

    @ViewBuilder private func content(_ slot: Slot, _ frame: CGImage?, _ width: CGFloat) -> some View {
        if let frame {
            previewBackdrop(frame, slot: slot)
        } else {
            let title = Text(slot.name).foregroundStyle(slot.deactivated ? Desk.muted : Desk.text).lineLimit(1).truncationMode(.tail)
            if stripWidth != nil {
                HStack(spacing: 4) {
                    title.frame(maxWidth: .infinity, alignment: .leading)
                    latencyReadout(slot, size: 9).fixedSize()
                }
                .lineLimit(1)
                .padding(.leading, 22)
                .padding(.trailing, 22)
            } else {
                VStack(spacing: 2) {
                    title.font(.system(size: 10, weight: .semibold))
                    latencyReadout(slot, size: 9, fallback: width >= 64 ? slot.format : "")
                }
                .padding(.horizontal, 4)
                .padding(.top, 16)
            }
        }
    }

    private func controls(_ slot: Slot, hasPreview: Bool) -> some View {
        HStack(spacing: 0) {
            Button {
                if NSEvent.modifierFlags.contains(.option) {
                    engine.setSlotDeactivated(address, chain: chain, deactivated: !slot.deactivated)
                } else if slot.deactivated {
                    engine.setSlotDeactivated(address, chain: chain, deactivated: false)
                } else {
                    engine.setSlotBypass(address, chain: chain, bypassed: !slot.bypassed)
                }
            } label: {
                ZStack {
                    if hasPreview {
                        RoundedRectangle(cornerRadius: Desk.Radius.control)
                            .fill(Desk.canvas.opacity(0.76))
                            .frame(width: 16, height: 16)
                    }
                    Circle()
                        .fill(slot.deactivated ? Color.clear : (slot.bypassed ? Desk.amber : Desk.green))
                        .overlay(Circle().stroke(slot.deactivated ? Desk.muted : Color.clear, lineWidth: 1))
                        .frame(width: 6, height: 6)
                }
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
            }
            .help(slot.deactivated ? "Powered off (0 ms latency) · Click to power on" : (slot.bypassed ? "Bypassed (PDC active) · Click to enable · Option+Click to Power Off (0 ms)" : "Bypass plugin (keeps PDC) · Option+Click to Power Off (0 ms)"))

            Spacer(minLength: 0)

            if hovered && !engine.showMode {
                DeskRemoveButton(size: 22, title: "Remove plugin",
                                 backdrop: hasPreview ? Desk.canvas.opacity(0.84) : .clear) {
                    engine.unload(address, chain: chain)
                }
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
            RoundedRectangle(cornerRadius: Desk.Radius.slot).strokeBorder(Desk.blue, lineWidth: 2)
                .overlay {
                    Text(cue.label).multilineTextAlignment(.center).padding(3)
                        .background(Desk.canvas).foregroundStyle(Desk.blue)
                }
        }
    }
}
