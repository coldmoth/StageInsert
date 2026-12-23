import SwiftUI

enum RackLayout: String, CaseIterable {
    case strips = "Strips"
    case list = "List"
}

struct TopBarView: View {
    @ObservedObject var engine: EngineController
    @Binding var layout: RackLayout
    @State private var showDevice = false

    var body: some View {
        HStack(spacing: 8) {
            Text("STAGEINSERT").font(.system(size: 12, weight: .bold)).tracking(1.2)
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
            Text(String(format: "CPU %.1f%%", engine.audio.cpu_load * 100))
            Button("XRUN \(engine.audio.dropout_count)") { engine.resetDropouts() }
                .buttonStyle(DeskButton(signal: engine.audio.dropout_count > 0 ? Desk.red : nil))
                .fixedSize()
                .help("Audio dropouts (XRUN) — click to reset")
            Spacer(minLength: 4)
            if engine.scanning { ProgressView().controlSize(.small).accessibilityLabel("Scanning AU and VST3") }
            Picker("Layout", selection: $layout) {
                ForEach(RackLayout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
            Button("+ Chain") { engine.addChain() }.buttonStyle(DeskButton())
            Button(engine.scanning ? "Scanning…" : "Scan") { engine.scan() }
                .buttonStyle(DeskButton())
                .disabled(engine.scanning)
                .contextMenu {
                    Button("Full Rescan (Clear Blacklist)") { engine.scan(rescanAll: true) }
                        .disabled(engine.scanning)
                }
                .help(engine.scanStatus.isEmpty ? "Scan All AU & VST3" : engine.scanStatus)
            Button("BYPASS ALL") { engine.toggleBypass() }
                .buttonStyle(DeskButton(signal: engine.bypassed ? Desk.amber : nil))
        }
        .font(Desk.number.monospacedDigit())
        .padding(.horizontal, 10)
        .frame(height: 44)
        .background(Desk.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Desk.border).frame(height: Desk.hairline) }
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
