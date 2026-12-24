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
            Text(engine.audio.is_running
                 ? "\(Desk.rate(engine.audio.sample_rate)) · \(Desk.samples(engine.audio.buffer_size))"
                 : "Audio stopped")
            .foregroundStyle(engine.audio.is_running ? Desk.text : Desk.red)
            .fixedSize()
            Text(String(format: "CPU %.1f%%", engine.audio.cpu_load * 100))
                .fixedSize()
            Button(dropoutTitle) { engine.resetDropouts() }
                .buttonStyle(DeskButton(signal: dropouts > 0 ? Desk.red : nil))
                .fixedSize()
                .accessibilityLabel("Audio dropouts (XRUN): \(dropouts)")
                .help("Audio dropouts (XRUN): \(dropouts) — click to reset")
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
                .disabled(selectedCount < 2)
            Button("Clear All Links") { engine.clearAllLinkGroups() }
                .disabled(active.isEmpty)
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
