import AppKit
import AVFoundation
import SwiftUI

struct SetupAssistantView: View {
    @ObservedObject var engine: EngineController
    let onComplete: () -> Void

    private enum Step: Int, CaseIterable {
        case access, interface, plugins

        var title: String {
            switch self {
            case .access: "Audio Input Access"
            case .interface: "Audio Interface"
            case .plugins: "Scan Plugins"
            }
        }
    }

    @State private var step = Step.access
    @State private var authorization = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var requestingAccess = false
    @State private var input: String?
    @State private var output: String?
    @State private var rate: Double = 0
    @State private var buffer: Int32 = 0
    @State private var capabilities = AudioDeviceCapabilities(sampleRates: [], bufferSizes: [])
    @State private var hasPendingInterfaceSelection = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Setup Assistant").font(.system(size: 17, weight: .semibold))
                Spacer()
                Text("\(step.rawValue + 1) / \(Step.allCases.count)")
                    .foregroundStyle(Desk.secondary)
            }
            DeskDivider()
            Text(step.title).font(.system(size: 14, weight: .semibold))
            switch step {
            case .access: accessStep
            case .interface: interfaceStep
            case .plugins: pluginStep
            }
            Spacer(minLength: 0)
            DeskDivider()
            HStack(spacing: 8) {
                Button("Skip", action: onComplete).buttonStyle(DeskButton())
                Spacer()
                Button("Back") {
                    if let previous = Step(rawValue: step.rawValue - 1) { step = previous }
                }
                .buttonStyle(DeskButton())
                .disabled(step == .access)
                Button(step == .plugins ? "Finish" : "Next", action: advance)
                    .buttonStyle(DeskButton(signal: Desk.blue))
                    .disabled(requestingAccess || (step == .interface && input == "" && output == ""))
            }
        }
        .font(.system(size: 12, weight: .medium).monospacedDigit())
        .padding(18)
        .frame(width: 520, height: 380)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            authorization = AVCaptureDevice.authorizationStatus(for: .audio)
        }
        .engineAlert(engine)
    }

    private var accessStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Allow microphone access to use audio interface inputs.")
                .foregroundStyle(Desk.secondary)
            switch authorization {
            case .authorized:
                status("Granted", color: Desk.green)
            case .notDetermined:
                status("Not Requested", color: Desk.secondary)
                Button("Grant Access") {
                    requestingAccess = true
                    AVCaptureDevice.requestAccess(for: .audio) { _ in
                        Task { @MainActor in
                            authorization = AVCaptureDevice.authorizationStatus(for: .audio)
                            requestingAccess = false
                        }
                    }
                }
                .buttonStyle(DeskButton(signal: Desk.blue))
                .disabled(requestingAccess)
            default:
                status("Denied", color: Desk.red)
                Button("Open System Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(DeskButton())
            }
        }
    }

    private var interfaceStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Input Device", selection: $input) {
                Text("System Default").tag(nil as String?)
                Text("Disabled").tag(Optional(""))
                ForEach(engine.devices.filter { $0.inputs > 0 }) { Text($0.name).tag(Optional($0.name)) }
            }
            Picker("Output Device", selection: $output) {
                Text("System Default").tag(nil as String?)
                Text("Disabled").tag(Optional(""))
                ForEach(engine.devices.filter { $0.outputs > 0 }) { Text($0.name).tag(Optional($0.name)) }
            }
            Picker("Sample Rate", selection: $rate) {
                Text("Device Default").tag(0.0)
                ForEach(capabilities.sampleRates, id: \.self) { Text(Desk.rate($0)).tag($0) }
            }
            Picker("Buffer Size", selection: $buffer) {
                Text("Device Default").tag(Int32(0))
                ForEach(capabilities.bufferSizes, id: \.self) { Text(Desk.samples($0)).tag($0) }
            }
            if engine.audio.device_disconnected {
                status("Device disconnected", color: Desk.amber)
            } else if engine.audio.is_running {
                status("Engine running", color: Desk.green)
            } else {
                status("Engine stopped", color: Desk.secondary)
            }
        }
        .onChange(of: input) { _, _ in refreshCapabilities() }
        .onChange(of: output) { _, _ in refreshCapabilities() }
    }

    private var pluginStep: some View {
        let auCount = engine.plugins.count { $0.format == "AU" }
        let vst3Count = engine.plugins.count { $0.format == "VST3" }
        return VStack(alignment: .leading, spacing: 10) {
            Text("\(auCount) AU  ·  \(vst3Count) VST3").foregroundStyle(Desk.secondary)
            Button("Scan Plugins") { engine.scan() }
                .buttonStyle(DeskButton(signal: Desk.blue))
                .disabled(engine.scanning || engine.showMode)
            if engine.scanning {
                ProgressView(value: Double(engine.scanCompleted), total: Double(max(1, engine.scanTotal)))
                Text("\(engine.scanCompleted) / \(engine.scanTotal)  \(engine.scanCurrentItem)")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(Desk.secondary)
            } else if !engine.scanStatus.isEmpty {
                Text(engine.scanStatus).foregroundStyle(Desk.secondary)
            }
        }
    }

    private func status(_ title: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(title)
        }
    }

    private func refreshCapabilities() {
        capabilities = engine.deviceCapabilities(input: input, output: output)
        if !capabilities.sampleRates.contains(rate) { rate = 0 }
        if !capabilities.bufferSizes.contains(buffer) { buffer = 0 }
    }

    private func advance() {
        switch step {
        case .access:
            engine.refreshDevices()
            input = engine.devices.contains { $0.name == engine.inputDevice && $0.inputs > 0 }
                ? engine.inputDevice : nil
            output = engine.devices.contains { $0.name == engine.outputDevice && $0.outputs > 0 }
                ? engine.outputDevice : nil
            if engine.audio.is_running {
                if engine.audio.input_channels == 0 { input = "" }
                if engine.audio.output_channels == 0 { output = "" }
            }
            rate = engine.audio.sample_rate
            buffer = engine.audio.buffer_size
            refreshCapabilities()
            step = .interface
        case .interface:
            hasPendingInterfaceSelection = true
            step = .plugins
        case .plugins:
            if hasPendingInterfaceSelection {
                let currentInput = engine.audio.input_channels == 0 ? "" : engine.inputDevice
                let currentOutput = engine.audio.output_channels == 0 ? "" : engine.outputDevice
                let unchanged = engine.audio.is_running && input == currentInput && output == currentOutput
                    && rate == engine.audio.sample_rate && buffer == engine.audio.buffer_size
                if !unchanged && !engine.selectDevice(input: input, output: output, rate: rate, buffer: buffer) {
                    return
                }
            }
            onComplete()
        }
    }
}
