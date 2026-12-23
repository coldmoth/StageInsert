import AppKit
import CStageInsertEngine
import SwiftUI

struct ChainStripView: View {
    @ObservedObject var chain: Chain
    let position: Int
    let engine: EngineController
    let isSelected: Bool
    let isLinked: Bool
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

    private var levels: some View {
        VStack(spacing: 8) {
            ChainLevelsView(chain: chain, engine: engine)
            ChainSwitchesView(chain: chain, engine: engine)
        }
    }

    var body: some View {
        let selected = isSelected && !reorderDropTarget
        VStack(spacing: 4) {
            ChainHeaderView(chain: chain, position: position, engine: engine,
                            isSelected: selected, isLinked: isLinked,
                            renameRequest: renameRequest, isRenaming: $isRenaming,
                            nameSize: width < 208 ? 12 : width < 288 ? 13 : width < 352 ? 14 : 15)
            ChainRoutingView(chain: chain, engine: engine, inputs: inputs, outputs: outputs, compact: width < 208)
                .frame(maxWidth: .infinity, alignment: .leading)
            DeskDivider()
            ChainInsertsHeader(chain: chain, engine: engine, renameRequest: $renameRequest, isDropTarget: $insertsDropTarget)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 3) {
                    ForEach(chain.slots.indices, id: \.self) { index in
                        PluginSlotView(chain: chain, engine: engine, index: index, stripWidth: width)
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            DeskDivider()
            Spacer(minLength: 4).frame(height: 4)
            if width < 252 {
                meter(true)
                levels
                meter(false)
            } else {
                HStack(spacing: 5) {
                    meter(true)
                    levels
                    meter(false)
                }
            }
            DeskDivider()
            HStack {
                ChainLatencyView(chain: chain)
                Spacer()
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
    let isLinked: Bool
    let renameRequest: Int
    @Binding var isRenaming: Bool
    let nameSize: CGFloat

    var body: some View {
        HStack(spacing: 3) {
            ChannelColorPicker(chain: chain, engine: engine)
            Text(String(position))
                .font(Desk.label.monospacedDigit())
                .frame(minHeight: 27)
                .overlay {
                    ChainReorderDragSource(chain: chain, position: position, engine: engine, enabled: !isRenaming,
                                           onSelect: { engine.selectChain(chain, modifiers: $0) })
                }
            ChainNameView(chain: chain, position: position, engine: engine, renameRequest: renameRequest,
                          isEditing: $isRenaming, size: nameSize)
            Color.clear.frame(width: 19, height: 17)
                .overlay {
                    if isLinked {
                        Image(systemName: "link")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Desk.amber)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Desk.control)
                            .overlay(Rectangle().strokeBorder(Desk.amber, lineWidth: Desk.hairline))
                            .accessibilityLabel("Linked channel")
                            .help("Linked channel — controls, inserts & plugin parameters sync")
                    }
                }
            ChannelDeleteButton(chain: chain, engine: engine)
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
            .help("Channel format: \(chain.stereo ? "Stereo" : "Mono") — click to toggle")
            channelMenu("IN", current: chain.input, count: inputs) {
                engine.route(chain, stereo: chain.stereo, input: $0, output: chain.output)
            }
            Text("→").font(Desk.label).foregroundStyle(Desk.secondary)
            channelMenu("OUT", current: chain.output, count: outputs) {
                engine.route(chain, stereo: chain.stereo, input: chain.input, output: $0)
            }
        }
    }

    private func maxStart(_ count: Int32, _ stereo: Bool) -> Int32 { max(0, count - (stereo ? 2 : 1)) }

    private func channelMenu(_ label: String, current: Int32, count: Int32, select: @escaping (Int32) -> Void) -> some View {
        let available = count >= (chain.stereo ? 2 : 1)
        let end = maxStart(count, chain.stereo)
        return Menu {
            ForEach(0...end, id: \.self) { index in
                Button(channelLabel(index)) { select(index) }
            }
        } label: {
            Text(channelLabel(current))
                .font(.system(size: compact ? 11 : 12).monospacedDigit())
                .foregroundStyle(available && current <= end ? Desk.text : Desk.amber)
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: compact ? 45 : 59, height: 24)
        .background(hoveredMenu == label ? Desk.active : Desk.control)
        .overlay(Rectangle().strokeBorder(hoveredMenu == label ? Desk.secondary : Desk.border, lineWidth: Desk.hairline))
        .onHover { hovering in
            if hovering { hoveredMenu = label }
            else if hoveredMenu == label { hoveredMenu = nil }
        }
        .disabled(!available)
        .help(available && current <= end ? "\(label) channels" : "\(label) routing unavailable on this device")
    }

    private func channelLabel(_ index: Int32) -> String {
        chain.stereo ? "\(index + 1)–\(index + 2)" : "\(index + 1)"
    }
}

struct ChainLevelsView: View {
    @ObservedObject var chain: Chain
    let engine: EngineController
    var compact = false
    var input: Bool? = nil

    var body: some View {
        VStack(spacing: compact ? 0 : 6) {
            if input != false {
                level("TRIM", value: chain.trim, display: Desk.db(chain.trim),
                      raw: String(format: "%.1f", chain.trim),
                      unit: "dB", range: -24...12, defaultValue: 0) { value in
                    engine.setParams(chain, trim: (value * 10).rounded() / 10)
                }
            }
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
        let slider = LevelSlider(label: label, value: value, range: range, defaultValue: defaultValue, set: set)
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .help("Shift-drag for fine adjustment. Option-click or double-click to reset.")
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

private struct LevelSlider: NSViewRepresentable {
    let label: String
    let value: Float
    let range: ClosedRange<Float>
    let defaultValue: Float
    let set: (Float) -> Void

    func makeNSView(context: Context) -> ResettableSlider {
        let slider = ResettableSlider()
        slider.controlSize = .mini
        slider.numberOfTickMarks = 0
        slider.isContinuous = true
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        slider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        slider.setAccessibilityLabel(label)
        slider.target = slider
        slider.action = #selector(ResettableSlider.valueChanged)
        return slider
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ResettableSlider, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 80, height: 28)
    }

    func updateNSView(_ slider: ResettableSlider, context: Context) {
        slider.minValue = Double(range.lowerBound)
        slider.maxValue = Double(range.upperBound)
        if abs(slider.doubleValue - Double(value)) > 0.0001 {
            slider.applyVisualValue(Double(value))
        }
        slider.defaultValue = defaultValue
        slider.set = set
    }
}

private final class ResettableSlider: NSSlider {
    var defaultValue: Float = 0
    var set: ((Float) -> Void)?

    func applyVisualValue(_ target: Double) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            self.doubleValue = target
            (self.cell as? NSSliderCell)?.doubleValue = target
        }
        needsLayout = true
        needsDisplay = true
        layoutSubtreeIfNeeded()
        displayIfNeeded()
    }

    private func resetToDefault() {
        let target = Double(defaultValue)
        applyVisualValue(target)
        valueChanged()
        // Re-apply on the next runloop turn to override any deferred AppKit knob layout from click 1.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.applyVisualValue(target)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if isResetClick(event.modifierFlags) || event.clickCount >= 2 {
            resetToDefault()
            return
        }
        if event.modifierFlags.contains(.shift), let window {
            let start = doubleValue
            let scale = (maxValue - minValue) / (10 * max(1, bounds.width - 10))
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                if next.type == .leftMouseUp { break }
                doubleValue = min(maxValue, max(minValue, start + (next.locationInWindow.x - event.locationInWindow.x) * scale))
                valueChanged()
            }
            return
        }
        super.mouseDown(with: event)
    }

    @objc func valueChanged() { set?(floatValue) }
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

    var body: some View {
        HStack(spacing: 2) {
            Button("Ø") { engine.setParams(chain, inverted: !chain.inverted) }
                .buttonStyle(DeskButton(signal: chain.inverted ? Desk.blue : nil)).help("Invert polarity")
            Button("BYP") { engine.setParams(chain, bypassed: !chain.bypassed) }
                .buttonStyle(DeskButton(signal: chain.bypassed ? Desk.amber : nil)).help("Bypass chain")
            Button("MUTE") { engine.setParams(chain, muted: !chain.muted) }
                .buttonStyle(MuteDeskButton(active: chain.muted))
                .help("Mute chain")
        }.fixedSize()
    }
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
