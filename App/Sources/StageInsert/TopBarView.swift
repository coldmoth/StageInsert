import SwiftUI

enum RackLayout: String, CaseIterable {
    case strips = "Strips"
    case list = "List"
}

struct TopBarView: View {
    @ObservedObject var engine: EngineController
    var prefs = RackPreferences()
    @State private var showDevice = false
    @State private var showLinkSettings = false
    @State private var linkTab = 0
    @State private var scanningHovered = false
    @State private var pluginsHovered = false

    var body: some View {
        GeometryReader { proxy in
            toolbar(compact: proxy.size.width < 1040, narrow: proxy.size.width < 940,
                    roomy: proxy.size.width >= 1240)
        }
        .frame(height: 48)
        .onChange(of: engine.showMode) { _, locked in
            if locked { showDevice = false }
        }
    }

    private func toolbar(compact: Bool, narrow: Bool, roomy: Bool) -> some View {
        let dropouts = engine.audio.dropout_count
        let dropoutTitle = dropouts > 99_999 ? "XRUN 99999+" : "XRUN \(dropouts)"
        let clamps = engine.audio.safety_clamp_count
        return HStack(spacing: roomy ? 8 : compact ? 4 : 5) {
            Button(roomy ? "Audio Device" : "Device") {
                engine.refreshDevices()
                showDevice.toggle()
            }
            .buttonStyle(DeskButton())
            .fixedSize()
            .accessibilityLabel("Audio Device")
            .disabled(engine.showMode)
            .popover(isPresented: $showDevice, arrowEdge: .bottom) {
                AudioDeviceView(engine: engine).disabled(engine.showMode)
            }
            deviceStatus(narrow: narrow, roomy: roomy)
                .lineLimit(1)
                .frame(width: roomy ? 138 : 78, alignment: .leading)
            if !narrow {
                Text("RTL 99.9ms").hidden()
                .overlay(alignment: .leading) {
                    Text(String(format: "RTL %.1fms", engine.totalRTLMs))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .monospacedDigit()
                .foregroundStyle(engine.totalRTLMs >= 10 || engine.maxPluginLatencyMs >= 5
                                 ? Desk.amber : Desk.secondary)
                .fixedSize()
                .help(latencyHelp)
                .opacity(engine.audio.is_running ? 1 : 0)
                .accessibilityHidden(!engine.audio.is_running)
            }
            cpuReadout(narrow: narrow)
            Button(action: engine.resetDropouts) {
                ZStack(alignment: .leading) {
                    Text("XRUN 99").hidden()
                    Text(dropoutTitle)
                }
                .monospacedDigit()
            }
            .buttonStyle(DeskButton(signal: dropouts > 0 ? Desk.red : nil))
            .fixedSize()
            .accessibilityLabel("Audio dropouts (XRUN): \(dropouts)")
            .help("Audio dropouts (XRUN): \(dropouts) — click to reset")
            if clamps > 0 {
                Button {
                    if NSEvent.modifierFlags.contains(.option) {
                        engine.resetSafetyClamps()
                    } else {
                        prefs.showMasterMetersSidebar = true
                    }
                } label: {
                    if roomy {
                        ZStack(alignment: .leading) {
                            Text("SAFE 999+").hidden()
                            Text("SAFE " + (clamps > 999 ? "999+" : String(clamps)))
                        }
                        .monospacedDigit()
                    } else {
                        Image(systemName: "exclamationmark.shield")
                            .frame(width: 10)
                    }
                }
                .buttonStyle(DeskButton(signal: Desk.amber))
                .fixedSize()
                .accessibilityLabel("Output safety clamps: \(clamps)")
                .help("Output safety clamp / NaN guard triggered \(clamps) block(s) — click to view outputs, Option-click to reset")
            }
            Spacer(minLength: 4)
            Button("I/O") { engine.showingIOMatrix = true }
                .buttonStyle(DeskButton())
                .fixedSize()
                .accessibilityLabel("I/O Matrix")
                .help("Open I/O Routing Matrix (⌘M)")
            pluginTools(compact: compact)
                .frame(width: 104, alignment: .leading)
            linkControl
            PFLTopBarControl(engine: engine)
            SnapshotsTopBarControl(engine: engine, compact: compact)
            Button { engine.toggleShowMode() } label: {
                HStack(spacing: 4) {
                    Image(systemName: engine.showMode ? "lock.fill" : "lock.open")
                        .frame(width: 12)
                    Text("SHOW")
                }
            }
            .buttonStyle(DeskButton(signal: engine.showMode ? Desk.amber : nil))
            .fixedSize()
            .disabled(!engine.showMode && !engine.loadingSlots.isEmpty)
            .accessibilityLabel("Show Mode")
            .accessibilityValue(engine.showMode ? "Locked" : "Unlocked")
            .help("Toggle Show Mode (⇧⌘L)")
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

    @ViewBuilder
    private func deviceStatus(narrow: Bool, roomy: Bool) -> some View {
        if engine.audio.device_disconnected {
            let name = engine.disconnectedDeviceLabel
            if roomy {
                Text("Waiting for \(name)…")
                    .foregroundStyle(Desk.amber)
                    .help("Audio device disconnected — waiting for \(name) to reconnect. Built-in speakers will not be used.")
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Waiting for")
                    Text(name)
                }
                .foregroundStyle(Desk.amber)
                .help("Audio device disconnected — waiting for \(name) to reconnect. Built-in speakers will not be used.")
            }
        } else if engine.audio.is_running {
            let rate = Desk.rate(engine.audio.sample_rate)
            let buffer = Desk.samples(engine.audio.buffer_size)
            if roomy {
                Text("\(rate) · \(buffer)")
                    .foregroundStyle(Desk.text)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(rate)
                    Text(buffer)
                }
                .monospacedDigit()
                .foregroundStyle(Desk.text)
                .help(narrow ? latencyHelp : "Sample rate: \(rate) · Buffer: \(buffer)")
            }
        } else {
            Text("Audio stopped")
                .foregroundStyle(Desk.red)
                .minimumScaleFactor(0.9)
        }
    }

    private var latencyHelp: String {
        let total = String(format: "%.1f ms", engine.totalRTLMs)
        let hardware = String(format: "%.1f ms", engine.hardwareRTLMs)
        let pdc = String(format: "%.1f ms", engine.maxPluginLatencyMs)
        return """
        Round-Trip Latency: \(total)
        Hardware I/O: \(hardware) (\(engine.audio.input_latency_samples) + \(engine.audio.output_latency_samples) samples)
        Max Plugin PDC: \(pdc) (\(engine.audio.max_plugin_latency_samples) samples)
        """
    }

    private func cpuReadout(narrow: Bool) -> some View {
        let current = engine.displayedCPULoad * 100
        let peak = engine.displayedPeakCPULoad * 100
        let color = engine.displayedPeakCPULoad >= 0.90 ? Desk.red
            : engine.displayedPeakCPULoad >= 0.70 ? Desk.amber : Desk.text
        let title = narrow ? String(format: "CPU %.0f%%", current)
            : String(format: "CPU %.0f%% · %.0f%%", current, peak)
        return Button(action: engine.resetPeakCPU) {
            Text(narrow ? "CPU 100%" : "CPU 100% · 100%").hidden()
            .overlay(alignment: .leading) {
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .monospacedDigit()
            .foregroundStyle(color)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(String(format: "DSP load %.1f percent, peak %.1f percent", current, peak))
        .accessibilityHint("Reset peak DSP load")
        .help(String(format: "DSP Load: current %.1f%% · 2s Peak: %.1f%% — click to reset peak", current, peak))
    }

    private var linkControl: some View {
        let selectedCount = engine.selectedChainIDs.count
        let active = engine.linkGroups.filter(\.isActive)
        return Button {
            linkTab = active.first?.index ?? 0
            showLinkSettings = true
        } label: {
            ZStack {
                Label("Link", systemImage: "link").hidden()
                HStack(spacing: 4) {
                    ForEach(engine.linkGroups) { group in Text(group.label) }
                }
                .hidden()
                if active.isEmpty {
                    Label("Link", systemImage: "link")
                } else {
                    HStack(spacing: 4) {
                        ForEach(active) { group in
                            Text(group.label).foregroundStyle(group.color)
                        }
                    }
                }
            }
        }
        .buttonStyle(DeskButton(signal: active.isEmpty && selectedCount >= 2 ? Desk.blue : nil))
        .fixedSize()
        .accessibilityLabel("Link Settings")
        .accessibilityValue(active.map(\.label).joined(separator: ", "))
        .contextMenu {
            Button("Link Selected (\(selectedCount))") { engine.quickLinkSelection() }
                .disabled(engine.showMode || selectedCount < 2)
            Button("Clear All Links") { engine.clearAllLinkGroups() }
                .disabled(engine.showMode || active.isEmpty)
        }
        .popover(isPresented: $showLinkSettings, arrowEdge: .bottom) {
            LinkSettingsPopover(engine: engine, selectedTab: $linkTab)
        }
    }

    @ViewBuilder private func pluginTools(compact: Bool) -> some View {
        if engine.scanning {
            let progress = "\(engine.scanCompleted)/\(engine.scanTotal)"
            HStack(spacing: 4) {
                Button { engine.openPluginManager() } label: {
                    PluginToolLabel(signal: Desk.blue, hovered: scanningHovered) {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini).accessibilityLabel("Scanning plugins")
                            Text(progress)
                                .font(Desk.number.monospacedDigit())
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(engine.showMode)
                .accessibilityLabel("Scanning plugins: \(progress)")
                .onHover { scanningHovered = $0 }
                .onDisappear { scanningHovered = false }
                .help("Open Plugins & Scanner window")

                Button { engine.stopScan() } label: {
                    Image(systemName: "stop.fill")
                        .frame(width: 10)
                }
                    .buttonStyle(DeskButton(signal: Desk.red))
                    .fixedSize()
                    .accessibilityLabel("Stop plugin scan")
                    .help("Stop plugin scan now — scanned plugins are kept")
            }
        } else {
            Menu {
                Button("Scan New (Resume)") { engine.scan(rescanAll: false) }
                Button("Full Rescan (Clear Blacklist)") { engine.scan(rescanAll: true) }
                Divider()
                Button("Plugins & Scanner… (\(engine.plugins.count))") { engine.openPluginManager() }
            } label: {
                PluginToolLabel(hovered: pluginsHovered) {
                    Text(compact ? "Plugins" : "Plugins (\(engine.plugins.count))")
                        .font(Desk.label.monospacedDigit())
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .disabled(engine.showMode)
            .fixedSize()
            .onHover { pluginsHovered = $0 }
            .onDisappear { pluginsHovered = false }
            .help("Scan new plugins, full rescan, or browse plugin library")
        }
    }
}

private struct PluginToolLabel<Content: View>: View {
    var signal: Color? = nil
    let hovered: Bool
    @ViewBuilder let content: Content

    var body: some View {
        content
            .foregroundStyle(Desk.text)
            .padding(.horizontal, 7)
            .frame(minHeight: 24)
            .background(hovered ? Desk.active : Desk.control,
                        in: RoundedRectangle(cornerRadius: Desk.Radius.control))
            .overlay {
                if let signal {
                    RoundedRectangle(cornerRadius: Desk.Radius.control)
                        .strokeBorder(signal.opacity(0.65), lineWidth: Desk.hairline)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
    }
}

private struct AudioDeviceView: View {
    private enum UnifiedDeviceChoice: Hashable {
        case systemDefault, device(String), split
    }

    @ObservedObject var engine: EngineController
    @Environment(\.dismiss) private var dismiss
    @State private var separateIO = false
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
            if engine.audio.device_disconnected {
                Text("Waiting for \(engine.disconnectedDeviceLabel) to reconnect…")
                    .foregroundStyle(Desk.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if separateIO {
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
            } else {
                unifiedDevicePicker
            }
            Toggle("Separate Input / Output", isOn: $separateIO)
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
            DeskDivider()
            Toggle("Multicore DSP (Audio Workgroups)", isOn: Binding(
                get: { engine.multicoreEnabled },
                set: { engine.setMulticoreEnabled($0) }
            ))
            Text(multicoreStatus)
                .font(Desk.label.monospacedDigit())
                .foregroundStyle(Desk.secondary)
            DeskDivider()
            latencyBreakdown
            HStack {
                Spacer()
                Button("Apply") {
                    if engine.selectDevice(input: input, output: output, rate: rate, buffer: buffer) { dismiss() }
                }
                .buttonStyle(DeskButton(signal: Desk.blue))
                .disabled(engine.showMode || (input == "" && output == ""))
            }
        }
        .font(.system(size: 12).monospacedDigit())
        .padding(12)
        .frame(width: 350)
        .background(Desk.surface)
        .onAppear {
            separateIO = false
            if engine.audio.is_running || engine.audio.device_disconnected {
                input = engine.inputDevice
                output = engine.outputDevice
            }
            if engine.audio.is_running {
                rate = engine.audio.sample_rate
                buffer = engine.audio.buffer_size
            }
            refreshCapabilities()
        }
        .onChange(of: input) { refreshCapabilities() }
        .onChange(of: output) { refreshCapabilities() }
    }

    private var duplexDevices: [AudioDevice] {
        engine.devices.filter { $0.inputs > 0 && $0.outputs > 0 }
    }

    private var unifiedDeviceChoice: UnifiedDeviceChoice {
        get {
            if input == nil && output == nil { return .systemDefault }
            if input == output, let name = input, duplexDevices.contains(where: { $0.name == name }) {
                return .device(name)
            }
            return .split
        }
        nonmutating set {
            switch newValue {
            case .systemDefault:
                input = nil
                output = nil
            case .device(let name):
                input = name
                output = name
            case .split:
                break
            }
        }
    }

    private var unifiedDevicePicker: some View {
        let isSplit = unifiedDeviceChoice == .split
        return VStack(alignment: .leading, spacing: 4) {
            Picker("Audio Device", selection: Binding(
                get: { unifiedDeviceChoice },
                set: { unifiedDeviceChoice = $0 }
            )) {
                if isSplit {
                    Text("Split (Custom)").tag(UnifiedDeviceChoice.split)
                }
                Text("System Default").tag(UnifiedDeviceChoice.systemDefault)
                ForEach(duplexDevices) { device in
                    Text("\(device.name) (\(device.inputs) in / \(device.outputs) out)")
                        .monospacedDigit()
                        .tag(UnifiedDeviceChoice.device(device.name))
                }
            }
            if isSplit {
                let summary = "IN: \(deviceLabel(input)) · OUT: \(deviceLabel(output))"
                Text(summary)
                    .font(Desk.label.monospacedDigit())
                    .foregroundStyle(Desk.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(summary)
            }
        }
    }

    private func deviceLabel(_ name: String?) -> String {
        guard let name else { return "System Default" }
        return name.isEmpty ? "Disabled" : name
    }

    private var multicoreStatus: String {
        guard engine.multicoreEnabled else { return "Single-threaded" }
        let workers = engine.audio.multicore_worker_count
        return workers > 0 ? "\(workers) workgroup workers" : "No active workgroup workers"
    }

    private var latencyBreakdown: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Latency Breakdown")
                .font(Desk.label)
                .foregroundStyle(Desk.secondary)
            latencyRow("Input", samples: engine.audio.input_latency_samples,
                       milliseconds: engine.latencyMs(samples: engine.audio.input_latency_samples))
            latencyRow("Output", samples: engine.audio.output_latency_samples,
                       milliseconds: engine.latencyMs(samples: engine.audio.output_latency_samples))
            latencyRow("HW RTL", samples: engine.hardwareRTLSamples, milliseconds: engine.hardwareRTLMs)
            latencyRow("Max PDC", samples: engine.audio.max_plugin_latency_samples, milliseconds: engine.maxPluginLatencyMs)
            latencyRow("Total RTL", samples: engine.totalRTLSamples, milliseconds: engine.totalRTLMs)
        }
    }

    private func latencyRow(_ label: String, samples: Int32, milliseconds: Double) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text("\(samples) samples")
                .foregroundStyle(Desk.secondary)
            Text(engine.audio.sample_rate > 0 ? String(format: "%.1f ms", milliseconds) : "— ms")
                .frame(minWidth: 64, alignment: .trailing)
        }
        .monospacedDigit()
    }

    private func refreshCapabilities() {
        capabilities = engine.deviceCapabilities(input: input, output: output)
        if rate != 0, !rates.contains(rate) { rate = 0 }
        if buffer != 0, !buffers.contains(buffer) { buffer = 0 }
    }
}
