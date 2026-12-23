import SwiftUI

enum RackLayout: String, CaseIterable {
    case strips = "Strips"
    case list = "List"
}

struct TopBarView: View {
    @ObservedObject var engine: EngineController
    private var prefs = RackPreferences()
    @State private var showDevice = false

    var body: some View {
        GeometryReader { proxy in
            toolbar(compact: proxy.size.width < 1140)
        }.frame(height: 48)
    }

    private func toolbar(compact: Bool) -> some View {
        HStack(spacing: compact ? 5 : 8) {
            Button("Audio Device") {
                engine.refreshDevices()
                showDevice.toggle()
            }
            .buttonStyle(DeskButton())
            .popover(isPresented: $showDevice, arrowEdge: .bottom) {
                AudioDeviceView(engine: engine)
            }
            Text(engine.audio.is_running
                 ? "\(Desk.rate(engine.audio.sample_rate)) · \(Desk.samples(engine.audio.buffer_size))"
                 : "Audio stopped")
            .foregroundStyle(engine.audio.is_running ? Desk.text : Desk.red)
            .fixedSize()
            Text(String(format: "CPU %.1f%%", engine.audio.cpu_load * 100))
                .fixedSize()
            Button("XRUN \(engine.audio.dropout_count)") { engine.resetDropouts() }
                .buttonStyle(DeskButton(signal: engine.audio.dropout_count > 0 ? Desk.red : nil))
                .fixedSize()
                .help("Audio dropouts (XRUN) — click to reset")
            Spacer(minLength: 4)
            if engine.scanning {
                HStack(spacing: 4) {
                    Button { engine.openPluginManager() } label: {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini).accessibilityLabel("Scanning AU and VST3")
                            Text("Scanning \(engine.scanCompleted)/\(engine.scanTotal)")
                                .font(Desk.number.monospacedDigit())
                                .foregroundStyle(Desk.text)
                                .fixedSize()
                        }
                        .padding(.horizontal, 7)
                        .frame(minHeight: 24)
                        .background(Desk.control)
                        .overlay(Rectangle().strokeBorder(Desk.blue, lineWidth: Desk.hairline))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open Plugins & Scanner window")

                    Button("Stop") { engine.stopScan() }
                        .buttonStyle(DeskButton(signal: Desk.red))
                        .fixedSize()
                        .help("Stop plugin scan now — scanned plugins are kept")
                }
            }
            Picker("Layout", selection: prefs.$layout) {
                ForEach(RackLayout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
            if compact {
                Menu("View") {
                    WidthCommands(shortcuts: false)
                    Toggle("Show Plugin Previews", isOn: prefs.$previews)
                    Divider()
                    Button("Reset All Peaks") { engine.resetAllPeaks() }
                }.fixedSize()
            } else {
                if prefs.layout == .strips {
                    HStack(spacing: 5) {
                        Text("WIDTH")
                            .font(Desk.label)
                            .foregroundStyle(Desk.secondary)
                        ProFlatSlider(value: prefs.$width, range: 168...384, step: 2, defaultValue: 252)
                            .frame(width: 96, height: 22)
                            .help("Channel strip width — double-click or Option-click to reset")
                    }
                }
                Button("Previews") { prefs.previews.toggle() }
                    .buttonStyle(DeskButton(signal: prefs.previews ? Desk.blue : nil))
                    .fixedSize()
                    .help("Toggle static plugin slot previews")
            }
            if !engine.scanning {
                Menu {
                    Button("Scan New (Resume)") { engine.scan(rescanAll: false) }
                    Button("Full Rescan (Clear Blacklist)") { engine.scan(rescanAll: true) }
                    Divider()
                    Button("Plugins & Scanner… (\(engine.plugins.count))") { engine.openPluginManager() }
                } label: {
                    Text(compact ? "Plugins" : "Plugins (\(engine.plugins.count))")
                        .font(Desk.label.monospacedDigit())
                        .foregroundStyle(Desk.text)
                        .padding(.horizontal, 7)
                        .frame(minHeight: 24)
                        .background(Desk.control)
                        .overlay(Rectangle().strokeBorder(Desk.border, lineWidth: Desk.hairline))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Scan new plugins, full rescan, or browse plugin library")
            }
            Button("BYPASS ALL") { engine.toggleBypass() }
                .buttonStyle(DeskButton(signal: engine.bypassed ? Desk.amber : nil))
                .fixedSize()
        }
        .font(Desk.number.monospacedDigit())
        .padding(.horizontal, 10)
        .frame(height: 48)
        .background(Desk.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Desk.border).frame(height: Desk.hairline) }
    }
}

private struct ProFlatSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let defaultValue: Double
    @State private var hovered = false
    @State private var dragging = false

    private var normalized: Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(1, max(0, (value - range.lowerBound) / span))
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let thumbW: CGFloat = 8
            let trackW = max(1, width - thumbW)
            let thumbX = CGFloat(normalized) * trackW

            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(Desk.canvas)
                    .frame(height: 4)
                    .overlay(Rectangle().strokeBorder(Desk.border, lineWidth: Desk.hairline))

                Rectangle()
                    .fill(dragging || hovered ? Desk.blue : Desk.blue.opacity(0.65))
                    .frame(width: thumbX + thumbW / 2, height: 4)

                Rectangle()
                    .fill(dragging ? Desk.blue : hovered ? Desk.text : Desk.secondary)
                    .frame(width: thumbW, height: 14)
                    .overlay(Rectangle().strokeBorder(Desk.canvas, lineWidth: Desk.hairline))
                    .offset(x: thumbX)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if NSEvent.modifierFlags.intersection([.option, .command]).isEmpty == false {
                            value = defaultValue
                            return
                        }
                        dragging = true
                        let frac = min(1, max(0, (gesture.location.x - thumbW / 2) / trackW))
                        let raw = range.lowerBound + Double(frac) * (range.upperBound - range.lowerBound)
                        let snapped = step > 0 ? (raw / step).rounded() * step : raw
                        value = min(range.upperBound, max(range.lowerBound, snapped))
                    }
                    .onEnded { _ in dragging = false }
            )
            .simultaneousGesture(
                TapGesture(count: 2).onEnded { value = defaultValue }
            )
            .onHover { hovered = $0 }
        }
    }
}

private struct AudioDeviceView: View {
    @ObservedObject var engine: EngineController
    @Environment(\.dismiss) private var dismiss
    @State private var input: String?
    @State private var output: String?
    @State private var rate: Double = 0
    @State private var buffer: Int32 = 0

    @State private var capabilities = AudioDeviceCapabilities(sampleRates: [], bufferSizes: [])
    private var rates: [Double] {
        capabilities.sampleRates.isEmpty ? [44100, 48000, 88200, 96000] : capabilities.sampleRates
    }
    private var buffers: [Int32] {
        capabilities.bufferSizes.isEmpty ? [16, 32, 64, 128, 256, 512, 1024] : capabilities.bufferSizes
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Picker("Input", selection: $input) {
                Text("System Default").tag(nil as String?)
                Text("Disabled").tag(Optional(""))
                ForEach(engine.devices.filter { $0.inputs > 0 }) { Text($0.name).tag(Optional($0.name)) }
            }
            Picker("Output", selection: $output) {
                Text("System Default").tag(nil as String?)
                Text("Disabled").tag(Optional(""))
                ForEach(engine.devices.filter { $0.outputs > 0 }) { Text($0.name).tag(Optional($0.name)) }
            }
            Picker("Sample Rate", selection: $rate) {
                Text("Device Default").tag(0.0)
                ForEach(rates, id: \.self) {
                    Text(Desk.rate($0)).tag($0)
                }
            }
            Picker("Buffer", selection: $buffer) {
                Text("Device Default").tag(Int32(0))
                ForEach(buffers, id: \.self) {
                    Text(Desk.samples($0)).tag($0)
                }
            }
            HStack {
                Spacer()
                Button("Apply") {
                    if engine.selectDevice(input: input, output: output, rate: rate, buffer: buffer) { dismiss() }
                }
                .buttonStyle(DeskButton(signal: Desk.blue))
                .disabled(input == "" && output == "")
            }
        }
        .font(.system(size: 12).monospacedDigit())
        .padding(12)
        .frame(width: 350)
        .background(Desk.surface)
        .onAppear {
            if engine.audio.is_running {
                input = engine.inputDevice
                output = engine.outputDevice
                rate = engine.audio.sample_rate
                buffer = engine.audio.buffer_size
            }
            refreshCapabilities()
        }
        .onChange(of: input) { refreshCapabilities() }
        .onChange(of: output) { refreshCapabilities() }
    }

    private func refreshCapabilities() {
        capabilities = engine.deviceCapabilities(input: input, output: output)
        if rate != 0, !rates.contains(rate) { rate = 0 }
        if buffer != 0, !buffers.contains(buffer) { buffer = 0 }
    }
}
