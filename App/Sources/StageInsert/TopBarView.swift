import SwiftUI

enum RackLayout: String, CaseIterable {
    case strips = "Strips"
    case list = "List"
}

struct TopBarView: View {
    @ObservedObject var engine: EngineController
    @ObservedObject private var previews: PluginPreviewStore
    private var prefs = RackPreferences()
    @State private var showDevice = false
    @State private var showLinkSettings = false
    @State private var linkTab = 0
    @State private var scanningHovered = false
    @State private var pluginsHovered = false

    init(engine: EngineController) {
        self.engine = engine
        previews = engine.previews
    }

    var body: some View {
        GeometryReader { proxy in
            toolbar(compact: proxy.size.width < 1180, narrow: proxy.size.width < 1080)
        }
        .frame(height: 48)
        .onChange(of: engine.showMode) { _, locked in
            if locked { showDevice = false }
        }
        .onChange(of: prefs.previews) { _, enabled in
            // The rack already captures open editors when previews are enabled.
            if enabled { previews.recheckScreenCapturePermission() }
        }
        .onChange(of: prefs.enhanced) { _, enhanced in
            guard enhanced else { return }
            previews.resetGPURecommendation()
            if !CGPreflightScreenCaptureAccess() { previews.requestScreenCapturePermission() }
            engine.captureOpenPreviews()
        }
    }

    private var previewHelp: String {
        if prefs.previews && previews.screenCapturePermissionMissing {
            return "GPU and OpenGL plugin previews need macOS Screen Recording permission. Right-click for permission settings."
        }
        if previews.gpuCaptureRecommended && !prefs.enhanced {
            return "Toggle static plugin slot previews. Right-click for GPU snapshots."
        }
        return "Toggle static plugin slot previews"
    }

    private func toolbar(compact: Bool, narrow: Bool) -> some View {
        let dropouts = engine.audio.dropout_count
        let dropoutTitle = compact && dropouts > 99_999 ? "XRUN 99999+" : "XRUN \(dropouts)"
        let clamps = engine.audio.safety_clamp_count
        return HStack(spacing: compact ? 5 : 8) {
            Button(narrow ? "Device" : "Audio Device") {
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
            deviceStatus(narrow: narrow)
            if engine.audio.is_running && !narrow {
                Text(String(format: "RTL %.1fms", engine.totalRTLMs))
                    .monospacedDigit()
                    .foregroundStyle(engine.totalRTLMs >= 10 || engine.maxPluginLatencyMs >= 5
                                     ? Desk.amber : Desk.secondary)
                    .fixedSize()
                    .help(latencyHelp)
            }
            cpuReadout(narrow: narrow)
            Button(dropoutTitle) { engine.resetDropouts() }
                .buttonStyle(DeskButton(signal: dropouts > 0 ? Desk.red : nil))
                .fixedSize()
                .accessibilityLabel("Audio dropouts (XRUN): \(dropouts)")
                .help("Audio dropouts (XRUN): \(dropouts) — click to reset")
            if clamps > 0 {
                Button("SAFE " + (compact && clamps > 999 ? "999+" : String(clamps))) {
                    engine.resetSafetyClamps()
                }
                .buttonStyle(DeskButton(signal: Desk.amber))
                .monospacedDigit()
                .fixedSize()
                .help("Output safety clamp / NaN guard triggered \(clamps) block(s) — click to clear")
            }
            Spacer(minLength: 4)
            if !narrow {
                layoutPicker
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .clipShape(RoundedRectangle(cornerRadius: Desk.Radius.control))
            }
            if compact {
                Menu("View") {
                    if narrow { layoutPicker }
                    WidthCommands(shortcuts: false)
                    Toggle("Show Plugin Previews", isOn: prefs.$previews)
                    PreviewCommands(engine: engine)
                    Divider()
                    Button("Reset All Peaks") { engine.resetAllPeaks() }
                }.fixedSize()
            } else {
                let list = prefs.layout == .list
                HStack(spacing: 5) {
                    Text("WIDTH")
                        .font(Desk.label)
                        .foregroundStyle(Desk.secondary)
                    ProFlatSlider(value: list ? prefs.$listHeight : prefs.$width,
                                  range: list ? 84...184 : 168...384,
                                  step: list ? 4 : 2, defaultValue: list ? 116 : 252)
                        .frame(width: 96, height: 22)
                        .help(list ? "Channel row height — double-click or Option-click to reset" :
                                     "Channel strip width — double-click or Option-click to reset")
                }
                Button("Previews") { prefs.previews.toggle() }
                    .buttonStyle(DeskButton(signal: prefs.previews
                                           ? (previews.screenCapturePermissionMissing ? Desk.amber : Desk.blue)
                                           : nil))
                    .fixedSize()
                    .contextMenu {
                        PreviewCommands(engine: engine)
                    }
                    .help(previewHelp)
            }
            Button("I/O") { engine.showingIOMatrix = true }
                .buttonStyle(DeskButton())
                .fixedSize()
                .accessibilityLabel("I/O Matrix")
                .help("Open I/O Routing Matrix (⌘M)")
            pluginTools(compact: compact)
                .frame(width: compact && !engine.scanning ? nil : (narrow ? 112 : compact ? 136 : 176),
                       alignment: .leading)
            linkControl
            PFLTopBarControl(engine: engine)
            SnapshotsTopBarControl(engine: engine, compact: compact)
            Button { engine.toggleShowMode() } label: {
                Label("SHOW", systemImage: engine.showMode ? "lock.fill" : "lock.open")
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
    private func deviceStatus(narrow: Bool) -> some View {
        if engine.audio.device_disconnected {
            let name = engine.disconnectedDeviceLabel
            Text("Waiting for \(name)…")
                .foregroundStyle(Desk.amber)
                .lineLimit(1)
                .frame(maxWidth: narrow ? 115 : 170, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
                .help("Audio device disconnected — waiting for \(name) to reconnect. Built-in speakers will not be used.")
        } else if engine.audio.is_running {
            let status = Text("\(Desk.rate(engine.audio.sample_rate)) · \(Desk.samples(engine.audio.buffer_size))")
                .monospacedDigit()
                .foregroundStyle(Desk.text)
                .fixedSize()
            if narrow {
                status.help(latencyHelp)
            } else {
                status
            }
        } else {
            Text("Audio stopped")
                .foregroundStyle(Desk.red)
                .fixedSize()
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
        let current = engine.audio.cpu_load * 100
        let peak = engine.audio.peak_cpu_load * 100
        let color = engine.audio.peak_cpu_load >= 0.90 ? Desk.red
            : engine.audio.peak_cpu_load >= 0.70 ? Desk.amber : Desk.text
        let title = narrow ? String(format: "CPU %.0f%%", current)
            : String(format: "CPU %.0f%% · %.0f%%", current, peak)
        return Button(action: engine.resetPeakCPU) {
            Text(title)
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

    private var layoutPicker: some View {
        Picker("Layout", selection: prefs.$layout) {
            ForEach(RackLayout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
    }

    private var linkControl: some View {
        let selectedCount = engine.selectedChainIDs.count
        let active = engine.linkGroups.filter(\.isActive)
        return Button {
            linkTab = active.first?.index ?? 0
            showLinkSettings = true
        } label: {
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
                            ProgressView().controlSize(.mini).accessibilityLabel("Scanning AU and VST3")
                            Text(compact ? progress : "Scanning \(progress)")
                                .font(Desk.number.monospacedDigit())
                                .lineLimit(1)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(engine.showMode)
                .accessibilityLabel("Scanning plugins: \(progress)")
                .onHover { scanningHovered = $0 }
                .onDisappear { scanningHovered = false }
                .help("Open Plugins & Scanner window")

                Button("Stop") { engine.stopScan() }
                    .buttonStyle(DeskButton(signal: Desk.red))
                    .fixedSize()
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

struct ProFlatSlider: View {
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
                Capsule()
                    .fill(Desk.bay)
                    .frame(height: 4)

                Capsule()
                    .fill(dragging || hovered ? Desk.blue : Desk.blue.opacity(0.65))
                    .frame(width: thumbX + thumbW / 2, height: 4)

                RoundedRectangle(cornerRadius: Desk.Radius.control)
                    .fill(dragging ? Desk.blue : hovered ? Desk.text : Desk.secondary)
                    .frame(width: thumbW, height: 14)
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
