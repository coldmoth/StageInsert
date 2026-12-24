import AppKit
import CStageInsertEngine
import SwiftUI

struct ChainStripView: View {
    @ObservedObject var chain: Chain
    let position: Int
    let engine: EngineController
    let isSelected: Bool
    let linkGroup: ChannelLinkGroup?
    let selectedCount: Int
    let loadingSlots: [SlotAddress: String]
    let inputs: Int32
    let outputs: Int32

    @State private var renameRequest = 0
    @State private var isRenaming = false
    @State private var insertsDropTarget = false
    @State private var reorderDropTarget = false
    let height: CGFloat
    let width: CGFloat
    private var inset: CGFloat {
        switch width {
        case ..<208: return 5
        case ..<288: return 9
        case ..<352: return 12
        default: return 16
        }
    }

    private func meter(_ input: Bool) -> some View {
        MeterView(state: input ? chain.inputMeter : chain.outputMeter, label: input ? "IN" : "OUT",
                  stereo: chain.stereo, horizontal: width < 252,
                  reset: {
                      engine.resetChainPeak(chainId: chain.id, mask: UInt32(input ? SI_PEAK_RESET_IN : SI_PEAK_RESET_OUT))
                  },
                  resetAll: { engine.resetAllPeaks() })
    }

    private var consoleBay: some View {
        Group {
            if width < 252 {
                VStack(spacing: 4) {
                    meter(true)
                    DeskDivider()
                    ChainLevelsView(chain: chain, engine: engine)
                    DeskDivider()
                    ChainSwitchesView(chain: chain, engine: engine)
                    DeskDivider()
                    meter(false)
                }
            } else {
                HStack(spacing: 4) {
                    meter(true)
                        .padding(.trailing, 4)
                        .overlay(alignment: .trailing) { Desk.border.frame(width: Desk.hairline) }
                    VStack(spacing: 5) {
                        ChainLevelsView(chain: chain, engine: engine, separated: true)
                        DeskDivider()
                        ChainSwitchesView(chain: chain, engine: engine, twoRows: width < 304)
                    }
                    .frame(maxWidth: .infinity)
                    meter(false)
                        .padding(.leading, 4)
                        .overlay(alignment: .leading) { Desk.border.frame(width: Desk.hairline) }
                }
            }
        }
        .padding(4)
        .background(Desk.canvas.opacity(0.45))
        .overlay(Rectangle().strokeBorder(Desk.border, lineWidth: Desk.hairline).allowsHitTesting(false))
    }

    var body: some View {
        let selected = isSelected && !reorderDropTarget
        let visibleSlots = chain.visibleSlotCount(loadingSlots: loadingSlots)
        VStack(spacing: 4) {
            ChainHeaderView(chain: chain, position: position, engine: engine,
                            isSelected: selected,
                            renameRequest: renameRequest, isRenaming: $isRenaming,
                            nameSize: width < 208 ? 12 : width < 288 ? 13 : width < 352 ? 14 : 15)
            ChainRoutingView(chain: chain, engine: engine, inputs: inputs, outputs: outputs,
                             isSelected: isSelected, selectedCount: selectedCount, compact: width < 208)
                .frame(maxWidth: .infinity, alignment: .leading)
            DeskDivider()
            ChainInsertsHeader(chain: chain, engine: engine, renameRequest: $renameRequest, isDropTarget: $insertsDropTarget)
            ScrollView(.vertical) {
                VStack(spacing: 3) {
                    ForEach(0..<visibleSlots, id: \.self) { index in
                        PluginSlotView(chain: chain, engine: engine, index: index, stripWidth: width)
                    }
                }
            }
            .scrollIndicators(.automatic)
            .frame(maxHeight: .infinity, alignment: .top)
            DeskDivider()
            consoleBay
            DeskDivider()
            HStack {
                ChainLatencyView(chain: chain)
                Spacer(minLength: 4)
                ChannelLinkButton(chain: chain, engine: engine, linkGroup: linkGroup,
                                  isSelected: isSelected, selectedCount: selectedCount)
            }
        }
        .padding(.horizontal, inset)
        .padding(.vertical, 9)
        .frame(width: width, height: height)
        .overlay(alignment: .top) {
            chain.accent.frame(height: 4)
                .overlay {
                    ChainReorderDragSource(chain: chain, position: position, engine: engine, enabled: !isRenaming,
                                           onSelect: { engine.selectChain(chain, modifiers: $0) })
                }
        }
        .background {
            Desk.surface
                .overlay { Desk.blue.opacity(selected ? 0.09 : 0).allowsHitTesting(false) }
                .overlay {
                    ChainReorderDragSource(chain: chain, position: position, engine: engine, enabled: !isRenaming,
                                           showHandCursor: false, onSelect: { engine.selectChain(chain, modifiers: $0) })
                }
        }
        .overlay {
            ChainInsertsDropOverlay(chain: chain, engine: engine, isDropTarget: $insertsDropTarget)
        }
        .overlay {
            if insertsDropTarget && !engine.showMode {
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
                Rectangle().strokeBorder(selected ? Desk.blue.opacity(0.8) : Desk.border,
                                         lineWidth: selected ? 1.5 : Desk.hairline)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            ChainReorderDropOverlay(chain: chain, engine: engine, axis: .horizontal, isDropTarget: $reorderDropTarget)
        }
        .animation(.easeOut(duration: 0.14), value: isSelected)
    }
}

struct ChainHeaderView: View {
    @ObservedObject var chain: Chain
    let position: Int
    let engine: EngineController
    let isSelected: Bool
    let renameRequest: Int
    @Binding var isRenaming: Bool
    let nameSize: CGFloat

    var body: some View {
        HStack(spacing: 3) {
            ChannelColorPicker(chain: chain, engine: engine)
            Text(chain.isBus ? "B\(position)" : String(position))
                .font(Desk.label.monospacedDigit())
                .frame(minHeight: 27)
                .overlay {
                    ChainReorderDragSource(chain: chain, position: position, engine: engine, enabled: !isRenaming,
                                           onSelect: { engine.selectChain(chain, modifiers: $0) })
                }
            if chain.isBus {
                Text("BUS")
                    .font(Desk.label)
                    .foregroundStyle(Desk.amber)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .overlay(Capsule().strokeBorder(Desk.amber, lineWidth: Desk.hairline))
                    .accessibilityLabel("Bus")
            }
            ChainNameView(chain: chain, position: position, engine: engine, renameRequest: renameRequest,
                          isEditing: $isRenaming, size: nameSize)
            if !engine.showMode { ChannelDeleteButton(chain: chain, engine: engine) }
        }
        .overlay {
            Desk.blue.opacity(isSelected ? 0.14 : 0).allowsHitTesting(false)
        }
    }
}

struct ChainNameView: View {
    @ObservedObject var chain: Chain
    let position: Int
    let engine: EngineController
    let renameRequest: Int
    @Binding var isEditing: Bool
    let size: CGFloat
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        Group {
            if isEditing {
                TextField("Chain name", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($isFocused)
                    .onAppear { isFocused = true }
                    .onSubmit { finishEditing(commit: true) }
                    .onExitCommand { finishEditing(commit: false) }
            } else {
                Text(chain.name)
                    .accessibilityAction(named: Text("Rename Channel"), beginEditing)
            }
        }
        .font(.system(size: size, weight: .semibold).monospacedDigit())
        .lineLimit(1).truncationMode(.tail).frame(height: 19)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(4)
        .background(Desk.control)
        .overlay {
            Rectangle().strokeBorder(isEditing ? Desk.blue : Desk.border, lineWidth: Desk.hairline)
                .allowsHitTesting(false)
        }
        .overlay {
            if !isEditing {
                ChainReorderDragSource(chain: chain, position: position, engine: engine, enabled: true,
                                       onSelect: { engine.selectChain(chain, modifiers: $0) },
                                       onDoubleClick: beginEditing)
            }
        }
        .help(chain.name)
        .onChange(of: renameRequest) { beginEditing() }
        .onChange(of: isFocused) { _, focused in
            if !focused { finishEditing(commit: true) }
        }
    }

    private func beginEditing() {
        guard !isEditing else { return }
        draft = chain.name
        isEditing = true
    }

    private func finishEditing(commit: Bool) {
        guard isEditing else { return }
        isEditing = false
        isFocused = false
        if commit { engine.rename(chain, to: draft) }
    }
}

struct ChainRoutingView: View {
    @ObservedObject var chain: Chain
    let engine: EngineController
    let inputs: Int32
    let outputs: Int32
    let isSelected: Bool
    let selectedCount: Int
    var compact = false
    @State private var hoveredMenu: String?

    var body: some View {
        HStack(spacing: 3) {
            Button {
                let stereo = !chain.stereo
                engine.route(chain, stereo: stereo, input: min(chain.input, maxStart(inputs, stereo)),
                             output: min(chain.output, maxStart(outputs, stereo)))
            } label: {
                Text(chain.stereo ? "ST" : "MONO").frame(width: 34)
            }
            .buttonStyle(DeskButton())
            .fixedSize()
            .disabled(engine.showMode)
            .help("Channel format: \(chain.stereo ? "Stereo" : "Mono") — click to toggle")
            if chain.isBus {
                let feeders = engine.feeders(forBus: chain.id)
                Text("BUS IN (\(feeders.count))")
                    .font(Desk.label.monospacedDigit())
                    .foregroundStyle(Desk.amber)
                    .padding(.horizontal, 4)
                    .frame(height: 24)
                    .overlay(Rectangle().strokeBorder(Desk.border, lineWidth: Desk.hairline))
                    .fixedSize()
                    .help(feeders.isEmpty ? "No chains routed to this bus" : feeders.map(\.name).joined(separator: "\n"))
            } else {
                channelMenu("IN", direction: .input, current: chain.input, count: inputs) {
                    engine.route(chain, stereo: chain.stereo, input: $0, output: chain.output)
                }
                if chain.outputBusID == 0 {
                    Text("→").font(Desk.label).foregroundStyle(Desk.secondary)
                }
            }
            channelMenu("OUT", direction: .output, current: chain.output, count: outputs) {
                if !engine.showMode { engine.routeToHardware(chain, output: $0) }
            }
        }
    }

    private func maxStart(_ count: Int32, _ stereo: Bool) -> Int32 { max(0, count - (stereo ? 2 : 1)) }

    private func channelMenu(_ label: String, direction: RoutingDirection, current: Int32,
                             count: Int32, select: @escaping (Int32) -> Void) -> some View {
        let available = count >= (chain.stereo ? 2 : 1)
        let end = maxStart(count, chain.stereo)
        let isOutput = direction == .output
        let buses = isOutput && !chain.isBus ? engine.busChains : []
        let routedBus = buses.first { $0.id == chain.outputBusID }
        let supportsBulk = isSelected && selectedCount >= 2 && engine.selectedChainsOrdered.allSatisfy {
            isOutput ? $0.outputBusID == 0 : !$0.isBus
        }
        return Menu {
            if supportsBulk {
                let ascending = engine.ascendingStartOptions(direction: direction, channelCount: count)
                let stereo = engine.selectedChainsOrdered.contains(where: \.stereo)
                Menu("Assign Ascending (\(selectedCount) ch)") {
                    if ascending.isEmpty {
                        Button("Not enough channels") {}.disabled(true)
                    }
                    ForEach(ascending, id: \.start) { option in
                        Button(option.label) {
                            if !engine.showMode { engine.routeSelectedAscending(direction: direction, startChannel: option.start) }
                        }
                    }
                }
                Menu("Assign Same to All (\(selectedCount) ch)") {
                    if count >= (stereo ? 2 : 1) {
                        ForEach(0...maxStart(count, stereo), id: \.self) { index in
                            Button(channelRoutingLabel(index, stereo: stereo)) {
                                if !engine.showMode { engine.routeSelectedSame(direction: direction, channel: index) }
                            }
                        }
                    } else {
                        Button("Not enough channels") {}.disabled(true)
                    }
                }
                Divider()
            }
            if isOutput {
                Section("Hardware Outputs") {
                    if available {
                        hardwareOptions(end: end, select: select)
                    } else {
                        Button("Not enough channels") {}.disabled(true)
                    }
                }
                if !buses.isEmpty {
                    Section("Buses") {
                        ForEach(buses) { bus in
                            Button(bus.name) { if !engine.showMode { engine.setOutputBus(chain, busID: bus.id) } }
                        }
                    }
                }
            } else if available {
                hardwareOptions(end: end, select: select)
            }
        } label: {
            Text(routedBus.map { "→ \($0.name)" } ?? channelRoutingLabel(current, stereo: chain.stereo))
                .font(.system(size: compact ? 11 : 12).monospacedDigit())
                .foregroundStyle(routedBus != nil ? Desk.blue : available && current <= end ? Desk.text : Desk.amber)
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: routedBus == nil ? (compact ? 45 : 59) : (compact ? 59 : 112), height: 24)
        .background(hoveredMenu == label ? Desk.active : Desk.control)
        .overlay(Rectangle().strokeBorder(hoveredMenu == label ? Desk.secondary : Desk.border, lineWidth: Desk.hairline))
        .onHover { hovering in
            if hovering { hoveredMenu = label }
            else if hoveredMenu == label { hoveredMenu = nil }
        }
        .disabled(engine.showMode || (!available && buses.isEmpty))
        .help(routedBus.map { "OUT → \($0.name)" }
              ?? (available && current <= end ? "\(label) channels" : "\(label) routing unavailable on this device"))
    }

    private func hardwareOptions(end: Int32, select: @escaping (Int32) -> Void) -> some View {
        ForEach(0...end, id: \.self) { index in
            Button(channelRoutingLabel(index, stereo: chain.stereo)) { select(index) }
        }
    }
}

struct ChainLevelsView: View {
    @ObservedObject var chain: Chain
    let engine: EngineController
    var compact = false
    var input: Bool? = nil
    var separated = false

    var body: some View {
        VStack(spacing: compact ? 0 : 6) {
            if input != false {
                level("TRIM", value: chain.trim, display: Desk.db(chain.trim),
                      raw: String(format: "%.1f", chain.trim),
                      unit: "dB", range: -24...12, defaultValue: 0) { value in
                    engine.setParams(chain, trim: (value * 10).rounded() / 10)
                }
            }
            if separated { DeskDivider() }
            if input != true {
                let mix = chain.mix * 100
                level("MIX", value: mix, display: String(format: "%.0f%%", mix),
                      raw: mix.formatted(.number.precision(.fractionLength(0...3)).grouping(.never)
                          .locale(Locale(identifier: "en_US_POSIX"))),
                      unit: "%", range: 0...100, defaultValue: 100) { value in
                    engine.setParams(chain, mix: value.rounded() / 100)
                }
            }
        }
        .controlSize(.mini)
    }

    private func level(_ label: String, value: Float, display: String, raw: String, unit: String,
                       range: ClosedRange<Float>, defaultValue: Float,
                       set: @escaping (Float) -> Void) -> some View {
        let slider = DeskLevelFader(value: value, range: range, defaultValue: defaultValue, set: set)
            .accessibilityLabel(label)
            .accessibilityValue(display)
            .accessibilityAdjustableAction { direction in
                let step: Float = range.lowerBound < 0 ? 0.1 : 1
                switch direction {
                case .increment: set(min(range.upperBound, value + step))
                case .decrement: set(max(range.lowerBound, value - step))
                @unknown default: break
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .help("Shift-drag for fine adjustment. Option-click, Command-click or double-click to reset.")
        return VStack(spacing: 0) {
            HStack(spacing: 3) {
                Text(label)
                    .font(Desk.label)
                    .frame(width: compact ? 32 : nil, alignment: .leading)
                    .foregroundStyle(Desk.secondary)
                    .onTapGesture {
                        if isResetClick(NSEvent.modifierFlags) { set(defaultValue) }
                    }
                if compact { slider } else { Spacer(minLength: 0) }
                EditableNumericValue(compact: compact, label: label, display: display, raw: raw, unit: unit,
                                     range: range, defaultValue: defaultValue, set: set)
            }
            if !compact { slider }
        }
    }
}

private func isResetClick(_ modifiers: NSEvent.ModifierFlags) -> Bool {
    !modifiers.intersection([.command, .option]).isEmpty
}

private struct DeskLevelFader: NSViewRepresentable {
    let value: Float
    let range: ClosedRange<Float>
    let defaultValue: Float
    let set: (Float) -> Void

    func makeNSView(context: Context) -> LevelFaderView {
        LevelFaderView()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LevelFaderView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 80, height: 28)
    }

    func updateNSView(_ view: LevelFaderView, context: Context) {
        view.value = value
        view.range = range
        view.defaultValue = defaultValue
        view.set = set
    }
}

private final class LevelFaderView: NSView {
    var value: Float = 0 { didSet { if value != oldValue { needsDisplay = true } } }
    var range: ClosedRange<Float> = 0...100 { didSet { if range != oldValue { needsDisplay = true } } }
    var defaultValue: Float = 100
    var set: ((Float) -> Void)?
    private var tracking: NSTrackingArea?
    private var hovered = false { didSet { needsDisplay = true } }
    private var drag: (startX: CGFloat, startValue: Float, fine: Bool)? { didSet { needsDisplay = true } }
    private var travel: CGFloat { max(1, bounds.width - 6) }
    private let start: CGFloat = 3

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let scale = window?.backingScaleFactor ?? 1
        let pixel = 1 / scale
        let center = (bounds.midY * scale).rounded() / scale
        let trim = range.lowerBound < 0
        let thumb = (position(value) * scale).rounded() / scale
        let origin = (position(trim ? 0 : range.lowerBound) * scale).rounded() / scale

        let track = CGRect(x: start - pixel, y: center - 3, width: travel + 2 * pixel, height: 6)
        context.setFillColor(NSColor(Desk.border).cgColor)
        context.fill(track)
        context.setFillColor(NSColor(Desk.canvas).cgColor)
        context.fill(track.insetBy(dx: pixel, dy: pixel))
        context.setFillColor(NSColor(Desk.blue.opacity(trim ? 0.75 : 0.65)).cgColor)
        context.fill(CGRect(x: min(origin, thumb), y: center - 3 + pixel,
                            width: abs(thumb - origin), height: 6 - 2 * pixel))
        if trim {
            context.setFillColor(NSColor(Desk.secondary).cgColor)
            context.fill(CGRect(x: origin, y: center - 5, width: pixel, height: 10))
        }

        let cap = CGRect(x: thumb - 2, y: center - 7, width: 4, height: 14)
        context.setFillColor(NSColor(Desk.canvas).cgColor)
        context.fill(cap)
        context.setFillColor((hovered || drag != nil ? NSColor.white : NSColor(Desk.text)).cgColor)
        context.fill(cap.insetBy(dx: pixel, dy: pixel))
    }

    override func mouseDown(with event: NSEvent) {
        if isResetClick(event.modifierFlags) || event.clickCount >= 2 {
            apply(defaultValue)
            displayIfNeeded()
            return
        }
        window?.makeFirstResponder(self)
        let x = convert(event.locationInWindow, from: nil).x
        let fine = event.modifierFlags.contains(.shift)
        drag = (x, value, fine)
        if !fine { apply(value(at: x)) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let x = convert(event.locationInWindow, from: nil).x
        if drag.fine {
            apply(drag.startValue + Float((x - drag.startX) / (travel * 10)) * span)
        } else {
            apply(value(at: x))
        }
    }

    override func mouseUp(with event: NSEvent) { drag = nil }

    override func keyDown(with event: NSEvent) {
        let step: Float = range.lowerBound < 0 ? 0.1 : 1
        switch event.specialKey {
        case .leftArrow, .downArrow: apply(value - step)
        case .rightArrow, .upArrow: apply(value + step)
        default: super.keyDown(with: event)
        }
    }

    private var span: Float { range.upperBound - range.lowerBound }

    private func position(_ value: Float) -> CGFloat {
        start + travel * CGFloat((value - range.lowerBound) / span)
    }

    private func value(at x: CGFloat) -> Float {
        range.lowerBound + Float((x - start) / travel) * span
    }

    private func apply(_ target: Float) {
        value = min(range.upperBound, max(range.lowerBound, target))
        set?(value)
    }
}

private struct EditableNumericValue: View {
    let compact: Bool
    let label: String
    let display: String
    let raw: String
    let unit: String
    let range: ClosedRange<Float>
    let defaultValue: Float
    let set: (Float) -> Void

    @State private var draft = ""
    @State private var editing = false
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if editing {
                TextField(label, text: $draft)
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .padding(.horizontal, 2)
                    .background(Desk.control)
                    .overlay(Rectangle().strokeBorder(Desk.blue, lineWidth: Desk.hairline))
                    .focused($focused)
                    .onAppear { focused = true }
                    .onSubmit { finish(commit: true) }
                    .onExitCommand { finish(commit: false) }
                    .simultaneousGesture(TapGesture().onEnded {
                        if isResetClick(NSEvent.modifierFlags) {
                            finish(commit: false)
                            set(defaultValue)
                        }
                    })
                    .onChange(of: focused) { _, focused in
                        if !focused { finish(commit: true) }
                    }
            } else {
                Text(display)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .contentShape(Rectangle())
                    .gesture(TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { result in
                        if isResetClick(NSEvent.modifierFlags) {
                            set(defaultValue)
                        } else if case .first = result {
                            draft = raw
                            editing = true
                        }
                    })
                    .accessibilityLabel(label)
                    .accessibilityValue(display)
                    .accessibilityAction(named: Text("Edit")) { draft = raw; editing = true }
                    .help("Double-click to edit. Command-click or Option-click to reset.")
            }
        }
        .font(.system(size: compact ? 12 : 10).monospacedDigit())
        .frame(width: compact ? 62 : 56, height: compact ? 28 : 16)
    }

    private func finish(commit: Bool) {
        guard editing else { return }
        editing = false
        focused = false
        guard commit else { return }
        var input = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.lowercased().hasSuffix(unit.lowercased()) {
            input = String(input.dropLast(unit.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let value = Float(input.replacingOccurrences(of: ",", with: ".")), value.isFinite {
            set(min(range.upperBound, max(range.lowerBound, value)))
        }
    }
}

struct ChainSwitchesView: View {
    @ObservedObject var chain: Chain
    let engine: EngineController
    var spacing: CGFloat = 3
    var twoRows = false

    var body: some View {
        if twoRows {
            VStack(spacing: spacing) {
                HStack(spacing: spacing) {
                    polarity
                    bypass
                }
                HStack(spacing: spacing) {
                    mute
                    pfl
                }
            }
        } else {
            HStack(spacing: spacing) {
                polarity
                bypass
                mute
                pfl
            }
        }
    }

    private var polarity: some View {
        Button { engine.setParams(chain, inverted: !chain.inverted) } label: {
            Text("Ø").frame(maxWidth: .infinity)
        }
        .buttonStyle(DeskButton(signal: chain.inverted ? Desk.blue : nil))
        .help("Invert polarity")
    }

    private var bypass: some View {
        Button { engine.setParams(chain, bypassed: !chain.bypassed) } label: {
            Text("BYP").frame(maxWidth: .infinity)
        }
        .buttonStyle(DeskButton(signal: chain.bypassed ? Desk.amber : nil))
        .help("Bypass chain")
    }

    private var mute: some View {
        Button { engine.setParams(chain, muted: !chain.muted) } label: {
            Text("MUTE").frame(maxWidth: .infinity)
        }
        .buttonStyle(MuteDeskButton(active: chain.muted))
        .help("Mute chain")
    }

    private var pfl: some View { ChainPFLButton(chain: chain, engine: engine) }
}

private struct MuteDeskButton: ButtonStyle {
    let active: Bool

    func makeBody(configuration: Configuration) -> some View {
        MuteDeskButtonBody(configuration: configuration, active: active)
    }
}

private struct MuteDeskButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let active: Bool
    @State private var hovered = false

    private var background: Color {
        if active { return hovered ? Desk.red : Desk.red.opacity(0.85) }
        return configuration.isPressed ? Desk.active : hovered ? Desk.red.opacity(0.18) : Desk.control
    }

    var body: some View {
        configuration.label
            .font(Desk.label.monospacedDigit())
            .foregroundStyle(active ? Color.white : hovered ? Desk.red : Desk.red.opacity(0.9))
            .padding(.horizontal, 7)
            .frame(minHeight: 24)
            .background(background)
            .overlay(Rectangle().strokeBorder(active || hovered ? Desk.red : Desk.red.opacity(0.55), lineWidth: Desk.hairline))
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

struct ChainLatencyView: View {
    @ObservedObject var chain: Chain

    var body: some View {
        Text("\(Desk.ms(chain.latencyMS)) · \(Desk.samples(chain.latencySamples))")
            .font(Desk.number.monospacedDigit())
            .foregroundStyle(chain.latencyMS >= 5 ? Desk.amber : Desk.secondary)
            .lineLimit(1).minimumScaleFactor(0.75)
            .help("Total plugin latency")
    }
}
