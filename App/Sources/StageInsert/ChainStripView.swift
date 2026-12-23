import SwiftUI

struct ChainStripView: View {
    @ObservedObject var chain: Chain
    let engine: EngineController
    let inputs: Int32
    let outputs: Int32

    let height: CGFloat

    var body: some View {
        VStack(spacing: 4) {
            ChainNameView(chain: chain, engine: engine)
            ChainRoutingView(chain: chain, engine: engine, inputs: inputs, outputs: outputs)
                .frame(maxWidth: .infinity, alignment: .leading)
            DeskDivider()
            VStack(spacing: 2) {
                ForEach(chain.slots.indices, id: \.self) { index in
                    PluginSlotView(chain: chain, engine: engine, index: index)
                }
            }
            DeskDivider()
            Spacer(minLength: 10)
            HStack(spacing: 7) {
                MeterView(state: chain.inputMeter, label: "IN", stereo: chain.stereo) { engine.resetClips(chain) }
                VStack(spacing: 12) {
                    ChainLevelsView(chain: chain, engine: engine)
                    ChainSwitchesView(chain: chain, engine: engine)
                }
                MeterView(state: chain.outputMeter, label: "OUT", stereo: chain.stereo) { engine.resetClips(chain) }
            }
            DeskDivider()
            HStack {
                ChainLatencyView(chain: chain)
                Spacer()
                ChainDeleteView(chain: chain, engine: engine)
            }
        }
        .padding(10)
        .frame(width: 252, height: height)
        .background(Desk.surface)
        .overlay(Rectangle().strokeBorder(Desk.border, lineWidth: Desk.hairline))
    }
}

struct ChainNameView: View {
    @ObservedObject var chain: Chain
    let engine: EngineController
    @State private var draft = ""
    @FocusState private var editing: Bool

    var body: some View {
        TextField("Chain name", text: $draft)
            .textFieldStyle(.plain)
            .font(.system(size: 13, weight: .semibold).monospacedDigit())
            .focused($editing)
            .padding(4)
            .background(Desk.control)
            .overlay(Rectangle().strokeBorder(editing ? Desk.blue : Desk.border, lineWidth: Desk.hairline))
            .onAppear { draft = chain.name }
            .onChange(of: chain.name) { _, name in if !editing { draft = name } }
            .onChange(of: editing) { _, focused in if !focused { commit() } }
            .onSubmit { commit(); editing = false }
    }

    private func commit() {
        engine.rename(chain, to: draft)
        draft = chain.name
    }
}

struct ChainRoutingView: View {
    @ObservedObject var chain: Chain
    let engine: EngineController
    let inputs: Int32
    let outputs: Int32

    var body: some View {
        HStack(spacing: 3) {
            Button(chain.stereo ? "ST" : "M") {
                let stereo = !chain.stereo
                engine.route(chain, stereo: stereo, input: min(chain.input, maxStart(inputs, stereo)),
                             output: min(chain.output, maxStart(outputs, stereo)))
            }.buttonStyle(DeskButton()).help("Switch mono / stereo")
            channelMenu("IN", current: chain.input, count: inputs) {
                engine.route(chain, stereo: chain.stereo, input: $0, output: chain.output)
            }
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
            Text("\(label) \(channelLabel(current))")
                .font(Desk.label.monospacedDigit())
                .foregroundStyle(available && current <= end ? Desk.text : Desk.amber)
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 4)
        .frame(height: 22)
        .background(Desk.control)
        .overlay(Rectangle().strokeBorder(Desk.border, lineWidth: Desk.hairline))
        .disabled(!available)
        .help(available && current <= end ? "\(label) channels" : "\(label) routing unavailable on this device")
    }

    private func channelLabel(_ index: Int32) -> String {
        chain.stereo ? "\(index + 1)–\(index + 2)" : "\(index + 1)"
    }
}

struct PluginSlotView: View {
    @ObservedObject var chain: Chain
    @ObservedObject var engine: EngineController
    let index: Int
    var compact = false
    @State private var hovered = false

    private var address: SlotAddress { SlotAddress(chain: chain.id, index: Int32(index)) }
    private var editorOpen: Bool { engine.openEditors.contains(address) }

    var body: some View {
        Group {
            if let slot = chain.slots[index] {
                HStack(spacing: compact ? 2 : 5) {
                    Button { engine.toggleEditor(address, chain: chain) } label: {
                        if compact {
                            VStack(alignment: .leading, spacing: 0) {
                                slotName(slot)
                                Text(slot.format).foregroundStyle(Desk.secondary)
                                latency(slot)
                            }
                            .frame(maxHeight: .infinity)
                            .contentShape(Rectangle())
                        } else {
                            HStack(spacing: 5) {
                                slotName(slot)
                                Text(slot.format).foregroundStyle(Desk.secondary)
                                    .padding(.horizontal, 3)
                                    .overlay(Rectangle().strokeBorder(Desk.border, lineWidth: Desk.hairline))
                                latency(slot)
                            }
                            .frame(maxHeight: .infinity)
                            .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!slot.hasEditor)
                    if compact {
                        VStack(spacing: 1) {
                            bypass(slot)
                            unload(slot)
                        }
                    } else {
                        bypass(slot)
                        unload(slot)
                    }
                }
                .help("\(slot.name) · \(slot.format) · \(Desk.ms(slot.latency))")
                .contextMenu { Button("Unload", role: .destructive) { engine.unload(address, chain: chain) } }
            } else {
                Button { engine.picking = address } label: {
                    Text(compact ? "+" : "+  Add Plugin")
                        .foregroundStyle(Desk.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: compact ? .center : .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add plugin to slot \(index + 1)")
            }
        }
        .font((compact ? Desk.label : .system(size: 10, weight: .medium)).monospacedDigit())
        .padding(.horizontal, compact ? 3 : 6)
        .frame(height: compact ? 36 : 30)
        .background(editorOpen ? Desk.active : Desk.control)
        .overlay(Rectangle().strokeBorder(editorOpen ? Desk.blue : Desk.border, lineWidth: Desk.hairline))
        .onHover { hovered = $0 }
    }

    private func slotName(_ slot: Slot) -> some View {
        Text(slot.name)
            .font(.system(size: compact ? 10 : 11, weight: .medium).monospacedDigit())
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bypass(_ slot: Slot) -> some View {
        Button {
            engine.setSlotBypass(address, chain: chain, bypassed: !slot.bypassed)
        } label: {
            Circle().fill(slot.bypassed ? Desk.amber : Desk.secondary)
                .frame(width: 6, height: 6)
                .frame(width: compact ? 13 : 16, height: compact ? 15 : 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(slot.bypassed ? "Enable plugin" : "Bypass plugin")
        .accessibilityLabel(slot.bypassed ? "Enable \(slot.name)" : "Bypass \(slot.name)")
    }

    private func unload(_ slot: Slot) -> some View {
        Button { engine.unload(address, chain: chain) } label: {
            Image(systemName: "xmark")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(Desk.red.opacity(0.85))
                .frame(width: compact ? 13 : 16, height: compact ? 15 : 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(hovered ? 1 : 0)
        .allowsHitTesting(hovered)
        .accessibilityHidden(!hovered)
        .help("Unload \(slot.name)")
    }

    private func latency(_ slot: Slot) -> some View {
        Text(compact ? String(format: "%.1f ms", slot.latency) : Desk.ms(slot.latency))
            .foregroundStyle(slot.latency >= 5 ? Desk.amber : Desk.secondary)
            .lineLimit(1)
            .fixedSize()
    }
}

struct ChainLevelsView: View {
    @ObservedObject var chain: Chain
    let engine: EngineController
    var compact = false

    var body: some View {
        VStack(spacing: compact ? 0 : 6) {
            level("TRIM", value: chain.trim, display: Desk.db(chain.trim),
                  raw: String(format: "%.1f", chain.trim),
                  unit: "dB", range: -24...12, step: 0.1, defaultValue: 0) { engine.setParams(chain, trim: $0) }
            let mix = chain.mix * 100
            level("MIX", value: mix, display: String(format: "%.0f%%", mix),
                  raw: mix.formatted(.number.precision(.fractionLength(0...3)).grouping(.never)
                      .locale(Locale(identifier: "en_US_POSIX"))),
                  unit: "%", range: 0...100, step: 1, defaultValue: 100) { engine.setParams(chain, mix: $0 / 100) }
        }
        .controlSize(.mini)
    }

    private func level(_ label: String, value: Float, display: String, raw: String, unit: String,
                       range: ClosedRange<Float>, step: Float, defaultValue: Float,
                       set: @escaping (Float) -> Void) -> some View {
        let slider = Slider(value: Binding(get: { value }, set: set), in: range, step: step) { Text(label) }
            .labelsHidden()
            .simultaneousGesture(TapGesture(count: 2).onEnded { set(defaultValue) })
            .help("Double-click to reset \(label.lowercased())")
        return VStack(spacing: 0) {
            HStack(spacing: 3) {
                Text(label).font(Desk.label).foregroundStyle(Desk.secondary)
                if compact { slider } else { Spacer(minLength: 0) }
                EditableNumericValue(label: label, display: display, raw: raw, unit: unit,
                                     range: range, defaultValue: defaultValue, set: set)
            }
            if !compact { slider }
        }
    }
}

private struct EditableNumericValue: View {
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
                    .onChange(of: focused) { _, focused in
                        if !focused { finish(commit: true) }
                    }
            } else {
                Text(display)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .contentShape(Rectangle())
                    .gesture(TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { result in
                        if NSEvent.modifierFlags.contains(.option) {
                            set(defaultValue)
                        } else if case .first = result {
                            draft = raw
                            editing = true
                        }
                    })
                    .accessibilityLabel(label)
                    .accessibilityValue(display)
                    .accessibilityAction(named: Text("Edit")) { draft = raw; editing = true }
                    .help("Double-click to edit. Option-click to reset.")
            }
        }
        .font(Desk.number.monospacedDigit())
        .frame(width: 56, height: 16)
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
                .buttonStyle(DeskButton(signal: chain.muted ? Desk.red : nil)).help("Mute chain")
        }.fixedSize()
    }
}

struct ChainLatencyView: View {
    @ObservedObject var chain: Chain

    var body: some View {
        Text("\(Desk.ms(chain.latencyMS)) · \(Desk.samples(chain.latencySamples))")
            .font(Desk.number.monospacedDigit())
            .foregroundStyle(chain.latencyMS >= 5 ? Desk.amber : Desk.secondary)
            .help("Total plugin latency")
    }
}

struct ChainDeleteView: View {
    @ObservedObject var chain: Chain
    let engine: EngineController
    @State private var confirming = false

    var body: some View {
        Button { confirming = true } label: { Image(systemName: "trash") }
            .buttonStyle(DeskButton())
            .help("Delete chain")
            .accessibilityLabel("Delete chain")
            .confirmationDialog("Delete \(chain.name)?", isPresented: $confirming) {
                Button("Delete Chain", role: .destructive) { engine.remove(chain) }
            }
    }
}
