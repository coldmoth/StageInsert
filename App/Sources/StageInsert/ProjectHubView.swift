import AppKit
import SwiftUI

enum QuickPatchRouting: String, CaseIterable {
    case oneToOne = "1:1 Insert"
    case routeToBus = "Route to Bus"
    case unassigned = "Unassigned"
}

struct QuickPatchConfig {
    var channelCount = 10
    var isStereo = false
    var routing: QuickPatchRouting = .oneToOne
    var startChannel = 1
    var busOutputChannel = 1
    var namePrefix = "Ch"

    var maxStartChannel: Int { isStereo ? 63 : 64 }
    var maxChannelCount: Int {
        routing == .unassigned ? 64 : max(1, (64 - start + 1) / stride)
    }

    private var count: Int { min(maxChannelCount, max(1, channelCount)) }
    private var start: Int { min(maxStartChannel, max(1, startChannel)) }
    private var busStart: Int { ((min(63, max(1, busOutputChannel)) - 1) / 2) * 2 + 1 }
    private var stride: Int { isStereo ? 2 : 1 }
    private var format: String { isStereo ? "Stereo" : "Mono" }
    var lastChannel: Int { start + count * stride - 1 }
    var busOutputLabel: String { "Out \(busStart)–\(busStart + 1)" }

    mutating func clampToLimits() {
        startChannel = min(maxStartChannel, max(1, startChannel))
        channelCount = min(maxChannelCount, max(1, channelCount))
        busOutputChannel = busStart
    }

    func hardwareOverflowWarning(inputs: Int32, outputs: Int32) -> String? {
        guard routing != .unassigned else { return nil }
        var exceeded: [String] = []
        if lastChannel > Int(inputs) { exceeded.append("\(inputs) in") }
        let neededOutputs = routing == .oneToOne ? lastChannel : (busStart + 1)
        if neededOutputs > Int(outputs) { exceeded.append("\(outputs) out") }
        guard !exceeded.isEmpty else { return nil }
        return "Exceeds active interface (\(exceeded.joined(separator: " / "))) — extra channels will be unassigned."
    }

    var summaryText: String {
        let last = lastChannel
        let channels = start == last ? "\(start)" : "\(start)–\(last)"
        switch routing {
        case .oneToOne: return "\(count) \(format) · In \(channels) → Out \(channels)"
        case .routeToBus: return "\(count) \(format) (In \(channels)) → Main Bus (\(busOutputLabel))"
        case .unassigned: return "\(count) \(format) · Unassigned"
        }
    }

    var templateDisplayName: String {
        let suffix: String
        switch routing {
        case .oneToOne: suffix = "1:1"
        case .routeToBus: suffix = "→ Bus"
        case .unassigned: suffix = "Unassigned"
        }
        return "\(count)ch \(format) \(suffix)"
    }

    func buildSession() -> StageInsertSession {
        let trimmedPrefix = namePrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = trimmedPrefix.isEmpty ? "Ch" : trimmedPrefix
        var chains = (0..<count).map { index in
            let channel = Int32(start - 1 + index * stride)
            return SessionChain(
                name: "\(prefix) \(index + 1)", stereo: isStereo,
                input: routing == .unassigned ? -1 : channel,
                output: routing == .oneToOne ? channel : -1,
                trim: 0, mix: 1, inverted: false, bypassed: false, muted: false, colorIndex: index % 10, slots: [],
                isBus: nil, outputBusIndex: routing == .routeToBus ? count : nil, pfl: nil, persistentID: UUID()
            )
        }
        if routing == .routeToBus {
            chains.append(SessionChain(
                name: "Main Bus", stereo: true, input: -1, output: Int32(busStart - 1),
                trim: 0, mix: 1, inverted: false, bypassed: false, muted: false, colorIndex: count % 10, slots: [],
                isBus: true, outputBusIndex: nil, pfl: nil, persistentID: UUID()
            ))
        }
        return StageInsertSession(
            schemaVersion: SessionStore.currentSchemaVersion,
            appVersion: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1",
            globalBypass: false, audio: nil, ui: nil, chains: chains, linkedChainIndices: nil, linkGroups: nil,
            pflOutputChannel: nil, pflTrimDB: nil, snapshots: nil, activeSnapshotID: nil
        )
    }
}

struct ProjectHubView: View {
    private enum Mode: String, CaseIterable { case quickPatch = "Quick Patch", templates = "Templates" }

    @ObservedObject var engine: EngineController
    @AppStorage(AppPreferenceKeys.showProjectHubOnStartup) private var showProjectHubOnStartup = true
    @AppStorage(AppPreferenceKeys.hasCompletedSetupAssistant) private var hasCompletedSetupAssistant = false
    @AppStorage(AppPreferenceKeys.lastProjectLocationPath) private var lastLocationPath = ""
    @State private var sessionName = ""
    @State private var mode: Mode = .quickPatch
    @State private var config = QuickPatchConfig()
    @State private var userTemplates: [UserTemplateSummary] = []

    private var confirmDirty: Bool { engine.hasEnteredRack || engine.isDirty }
    private var actionsDisabled: Bool { engine.handle == nil || engine.showMode }

    private var targetDirectory: URL {
        var isDirectory: ObjCBool = false
        if !lastLocationPath.isEmpty,
           FileManager.default.fileExists(atPath: lastLocationPath, isDirectory: &isDirectory),
           isDirectory.boolValue {
            return URL(fileURLWithPath: lastLocationPath, isDirectory: true)
        }
        return SessionStore.defaultProjectsDirectory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/StageInsert", isDirectory: true)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            DeskDivider()
            GeometryReader { proxy in
                let contentWidth = min(1240, proxy.size.width)
                let columnsWidth = max(0, contentWidth - 56 - 20)
                HStack(alignment: .top, spacing: 20) {
                    ScrollView {
                        VStack(spacing: 16) {
                            card { HubAudioSetup(engine: engine) }
                            card { newSessionCard }
                        }
                    }
                    .frame(width: columnsWidth * 0.56)
                    card { recentSessions }
                }
                .padding(28)
                .frame(width: contentWidth)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            DeskDivider()
            footer
        }
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(Desk.text)
        .background(Desk.canvas)
        .onAppear { userTemplates = SessionTemplateStore.listUserTemplates() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            userTemplates = SessionTemplateStore.listUserTemplates()
        }
        .onChange(of: config.isStereo) { _, _ in config.clampToLimits() }
        .onChange(of: config.routing) { _, _ in config.clampToLimits() }
        .onChange(of: config.startChannel) { _, _ in config.clampToLimits() }
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Desk.Radius.card)
        return content()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Desk.surface, in: shape)
            .overlay { shape.strokeBorder(Desk.border, lineWidth: Desk.hairline).allowsHitTesting(false) }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("StageInsert").font(.system(size: 24, weight: .semibold))
                    Text(Bundle.main.stageInsertVersionLabel).font(Desk.number).foregroundStyle(Desk.secondary)
                }
                Text("Live AU/VST3 Insert Host").foregroundStyle(Desk.secondary)
            }
            Spacer(minLength: 12)
            audioStatus
            if hasCompletedSetupAssistant {
                SettingsLink { Text("Audio Settings") }
            } else {
                Button("Setup Assistant…") { engine.showingSetupAssistant = true }
                    .disabled(actionsDisabled)
            }
            if engine.hasEnteredRack {
                Button("Return to Rack") { engine.showingProjectHub = false }
            }
        }
        .buttonStyle(DeskButton())
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
        .background(Desk.surface)
    }

    private var audioStatus: some View {
        let disconnected = engine.audio.device_disconnected
        let running = engine.audio.is_running
        let offline = engine.isOfflinePrep
        let device = engine.disconnectedDeviceLabel
        let format = "\(Desk.rate(engine.audio.sample_rate)) · \(Desk.samples(engine.audio.buffer_size))"
        let status = disconnected ? "\(device) disconnected" : running
            ? "\(device) · \(format)" : offline ? "Offline Prep · \(format)" : "Audio stopped"
        return HStack(spacing: 7) {
            Circle().fill(disconnected ? Desk.amber : running ? Desk.green : offline ? Desk.blue : Desk.muted)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(status).font(Desk.number).lineLimit(1)
        }
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(Desk.bay, in: RoundedRectangle(cornerRadius: Desk.Radius.control))
        .help(status)
    }

    private var newSessionCard: some View {
        let directory = targetDirectory
        return VStack(alignment: .leading, spacing: 12) {
            Text("NEW SESSION").font(Desk.label).foregroundStyle(Desk.secondary)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    label("Name")
                    TextField("Session name", text: $sessionName, prompt: Text("Untitled (unsaved draft)"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                HStack(spacing: 6) {
                    label("Location")
                    Text((directory.path as NSString).abbreviatingWithTildeInPath)
                        .font(Desk.number)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                        .background(Desk.bay, in: RoundedRectangle(cornerRadius: Desk.Radius.control))
                        .help(directory.path)
                    Button("Choose…") { chooseProjectLocation() }
                        .buttonStyle(DeskButton())
                        .accessibilityLabel("Choose Session Location")
                }
            }
            .disabled(actionsDisabled)
            segments(Mode.allCases, selection: $mode, title: { $0.rawValue })
            if mode == .quickPatch { quickPatch } else { templates }
        }
    }

    private var quickPatch: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 5) {
                label("Channels")
                ForEach([4, 8, 10, 16, 32], id: \.self) { count in
                    Button("\(count)") { config.channelCount = min(config.maxChannelCount, count) }
                        .buttonStyle(DeskButton(signal: config.channelCount == count ? Desk.blue : nil))
                        .disabled(count > config.maxChannelCount)
                        .accessibilityLabel("\(count) channels")
                }
                Spacer(minLength: 4)
                stepper("Channel count", value: $config.channelCount, range: 1...config.maxChannelCount)
            }
            HStack(spacing: 6) {
                label("Format")
                segments([false, true], selection: $config.isStereo, title: { $0 ? "Stereo" : "Mono" })
                Spacer(minLength: 4)
                Text("Prefix").foregroundStyle(Desk.secondary)
                TextField("Prefix", text: $config.namePrefix, prompt: Text("Ch"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 76)
            }
            HStack(spacing: 6) {
                label("Routing")
                segments(QuickPatchRouting.allCases, selection: $config.routing, title: { $0.rawValue })
            }
            if config.routing != .unassigned {
                HStack(spacing: 6) {
                    label("Start Ch")
                    stepper("Start channel", value: $config.startChannel, range: 1...config.maxStartChannel)
                    if config.routing == .routeToBus {
                        Spacer(minLength: 8)
                        Text("Bus Out").foregroundStyle(Desk.secondary)
                        stepper("Bus output", value: $config.busOutputChannel, range: 1...63,
                                step: 2, readout: config.busOutputLabel)
                    }
                }
            }
            let overflowWarning = (!engine.isOfflinePrep && engine.audio.is_running)
                ? config.hardwareOverflowWarning(inputs: engine.audio.input_channels, outputs: engine.audio.output_channels)
                : nil
            VStack(alignment: .leading, spacing: 3) {
                Text(config.summaryText)
                    .font(Desk.number)
                if let overflowWarning {
                    Text(overflowWarning)
                        .font(.system(size: 11))
                        .foregroundStyle(Desk.amber)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .background(Desk.bay, in: RoundedRectangle(cornerRadius: Desk.Radius.control))
            .overlay(RoundedRectangle(cornerRadius: Desk.Radius.control)
                .strokeBorder(overflowWarning != nil ? Desk.amber.opacity(0.6) : Desk.border,
                              lineWidth: Desk.hairline).allowsHitTesting(false))
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button("Create Session") { createFromTemplate(config.buildSession(), name: config.templateDisplayName) }
                    .buttonStyle(DeskButton(signal: Desk.blue))
                emptySessionButton
            }
        }
        .disabled(actionsDisabled)
    }

    private var templates: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 4) {
                ForEach(SessionTemplateStore.builtInTemplates) { template in
                    templateRow(template.name, detail: template.subtitle) {
                        createFromTemplate(template.build(), name: template.name)
                    }
                }
                ForEach(userTemplates) { template in
                    templateRow(template.name, detail: "Saved template") {
                        do {
                            createFromTemplate(try SessionTemplateStore.loadTemplate(from: template.url), name: template.name)
                        } catch {
                            showRackFileError("Could Not Load Template", error: error)
                        }
                    }
                }
            }
            .disabled(actionsDisabled)
            Button("Reveal Templates Folder") { SessionTemplateStore.revealInFinder() }
                .buttonStyle(.link)
            emptySessionButton
        }
    }

    private var emptySessionButton: some View {
        Button("Empty Session") {
            createSession { destination in
                engine.newSession(confirmDirty: confirmDirty, includeDefaultChains: false, saveTo: destination)
            }
        }
        .buttonStyle(DeskButton())
        .disabled(actionsDisabled)
    }

    private var recentSessions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("RECENT SESSIONS").font(Desk.label).foregroundStyle(Desk.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Clear") { engine.clearRecentSessions() }
                    .buttonStyle(DeskButton())
                    .disabled(engine.recentSessionURLs.isEmpty)
            }
            if engine.recentSessionURLs.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No recent sessions").fontWeight(.semibold)
                    Text("Open a .stageinsert file or configure a Quick Patch on the left.")
                        .foregroundStyle(Desk.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, 6)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(engine.recentSessionURLs, id: \.self) { url in
                            RecentSessionRow(url: url, canOpen: !actionsDisabled) {
                                showRack(ifSucceeded: engine.openSession(from: url, confirmDirty: confirmDirty))
                            } remove: {
                                engine.removeRecentSession(url)
                            }
                        }
                    }
                }
            }
            Button {
                showRack(ifSucceeded: engine.openSessionPanel(confirmDirty: confirmDirty))
            } label: {
                Text("Open Existing Session…").frame(maxWidth: .infinity)
            }
            .buttonStyle(DeskButton())
            .disabled(actionsDisabled)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var footer: some View {
        HStack {
            Toggle("Show Project Hub on startup", isOn: $showProjectHubOnStartup).toggleStyle(.checkbox)
            Spacer()
            Text("⌘O Open  ·  ⇧⌘N Project Hub").font(Desk.number).foregroundStyle(Desk.secondary)
        }
        .padding(.horizontal, 28)
        .frame(height: 36)
        .background(Desk.surface)
    }

    private func label(_ title: String) -> some View {
        Text(title).foregroundStyle(Desk.secondary).frame(width: 56, alignment: .leading)
    }

    private func segments<Value: Hashable>(
        _ options: [Value], selection: Binding<Value>, title: @escaping (Value) -> String
    ) -> some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.self) { option in
                Button(title(option)) { selection.wrappedValue = option }
                    .buttonStyle(DeskButton(signal: selection.wrappedValue == option ? Desk.blue : nil))
                    .accessibilityAddTraits(selection.wrappedValue == option ? .isSelected : [])
            }
        }
    }

    private func stepper(_ title: String, value: Binding<Int>, range: ClosedRange<Int>,
                         step: Int = 1, readout: String? = nil) -> some View {
        HStack(spacing: 3) {
            Button("−") { value.wrappedValue = max(range.lowerBound, value.wrappedValue - step) }
                .disabled(value.wrappedValue <= range.lowerBound)
                .accessibilityLabel("Decrease \(title)")
            Text(readout ?? "\(value.wrappedValue)").font(Desk.number).frame(minWidth: 22)
                .accessibilityLabel("\(title): \(readout ?? String(value.wrappedValue))")
            Button("+") { value.wrappedValue = min(range.upperBound, value.wrappedValue + step) }
                .disabled(value.wrappedValue >= range.upperBound)
                .accessibilityLabel("Increase \(title)")
        }
        .buttonStyle(DeskButton())
    }

    private func templateRow(_ title: String, detail: String, action: @escaping () -> Void) -> some View {
        TemplateRow(title: title, detail: detail, action: action)
    }

    private func createFromTemplate(_ session: StageInsertSession, name: String) {
        createSession { destination in
            engine.newSessionFromTemplate(session, templateName: name, confirmDirty: confirmDirty, saveTo: destination)
        }
    }

    private func createSession(_ create: (URL?) -> Bool) {
        let destination = SessionStore.resolveNewSessionURL(name: sessionName, directory: targetDirectory)
        guard destination != nil || sessionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            engine.error = "Enter a valid session name, or leave it blank to create an unsaved draft."
            return
        }
        guard create(destination) else { return }
        sessionName = ""
        engine.showingProjectHub = false
    }

    private func chooseProjectLocation() {
        let panel = NSOpenPanel()
        panel.title = "Choose Session Location"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = targetDirectory
        if panel.runModal() == .OK, let url = panel.url {
            lastLocationPath = url.path
        }
    }

    private func showRack(ifSucceeded succeeded: Bool) {
        guard succeeded else { return }
        engine.showingProjectHub = false
    }
}

private struct HubAudioSetup: View {
    private struct DevicePair: Equatable {
        var input: String?
        var output: String?

        static let systemDefault = DevicePair(input: nil, output: nil)
        static let offline = DevicePair(input: "", output: "")
    }

    private enum DeviceChoice: Hashable {
        case none
        case systemDefault
        case named(String)

        init(_ name: String?) {
            switch name {
            case nil: self = .systemDefault
            case "": self = .none
            case let name?: self = .named(name)
            }
        }

        var name: String? {
            switch self {
            case .none: ""
            case .systemDefault: nil
            case let .named(name): name
            }
        }
    }

    @ObservedObject var engine: EngineController
    @State private var separateIO = false
    @State private var selection = DevicePair.systemDefault
    @State private var lastActiveDevices = DevicePair.systemDefault
    @State private var capabilities = AudioDeviceCapabilities(sampleRates: [], bufferSizes: [])

    private var activeDevices: DevicePair {
        DevicePair(input: engine.inputDevice, output: engine.outputDevice)
    }

    private var devices: [AudioDevice] {
        var names = Set<String>()
        return engine.devices.filter { names.insert($0.name).inserted }
    }

    private var interface: DeviceChoice? {
        if selection == .offline { return DeviceChoice.none }
        if selection == .systemDefault { return .systemDefault }
        if let device = devices.first(where: { pair(for: $0) == selection }) {
            return .named(device.name)
        }
        if let input = selection.input, !input.isEmpty,
           (selection.output == input || selection.output == "") {
            return .named(input)
        }
        if let output = selection.output, !output.isEmpty, selection.input == "" {
            return .named(output)
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("AUDIO ENGINE").font(Desk.label).foregroundStyle(Desk.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Button("Refresh") {
                    engine.refreshDevices()
                    refreshCapabilities()
                }
                .buttonStyle(DeskButton())
                Toggle("Separate Input / Output", isOn: Binding(
                    get: { separateIO },
                    set: { enabled in
                        if enabled || interface != nil || apply(.systemDefault) { separateIO = enabled }
                    }
                ))
                .toggleStyle(.checkbox)
            }
            if separateIO {
                HStack(alignment: .top, spacing: 12) {
                    endpointPicker("Input Device", isInput: true)
                    endpointPicker("Output Device", isInput: false)
                }
            } else {
                interfacePicker
            }
            formatPickers
            Text(statusLine)
                .foregroundStyle(engine.audio.device_disconnected ? Desk.amber : Desk.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(engine.handle == nil || engine.showMode)
        .onAppear {
            engine.refreshDevices()
            syncActiveDevices()
        }
        .onChange(of: activeDevices) { _, active in
            if active != lastActiveDevices { syncActiveDevices() }
        }
    }

    private var interfacePicker: some View {
        let current = interface ?? .systemDefault
        let binding = Binding<DeviceChoice>(
            get: { current },
            set: { choice in
                switch choice {
                case .none: _ = apply(.offline)
                case .systemDefault: _ = apply(.systemDefault)
                case let .named(name):
                    if let device = devices.first(where: { $0.name == name }) {
                        _ = apply(pair(for: device))
                    }
                }
            }
        )
        return field("Interface") {
            Picker("Interface", selection: binding) {
                Text("None (Offline Prep)").tag(DeviceChoice.none)
                Text("System Default").tag(DeviceChoice.systemDefault)
                ForEach(devices) { device in
                    Text("\(device.name) (\(device.inputs) in / \(device.outputs) out)")
                        .tag(DeviceChoice.named(device.name))
                }
                if case let .named(name) = current, !devices.contains(where: { $0.name == name }) {
                    Text("\(name) (Unavailable)").tag(current)
                }
            }
        }
    }

    private func endpointPicker(_ title: String, isInput: Bool) -> some View {
        let choice = DeviceChoice(isInput ? selection.input : selection.output)
        let available = devices.filter { (isInput ? $0.inputs : $0.outputs) > 0 }
        let binding = Binding(
            get: { choice },
            set: { (value: DeviceChoice) in
                var next = selection
                if isInput { next.input = value.name } else { next.output = value.name }
                _ = apply(next)
            }
        )
        return field(title) {
            Picker(title, selection: binding) {
                Text("None").tag(DeviceChoice.none)
                Text("System Default").tag(DeviceChoice.systemDefault)
                ForEach(available) { device in
                    Text(device.name).tag(DeviceChoice.named(device.name))
                }
                if case let .named(name) = choice, !available.contains(where: { $0.name == name }) {
                    Text("\(name) (Unavailable)").tag(choice)
                }
            }
        }
    }

    private var formatPickers: some View {
        let rate = engine.audio.sample_rate
        let buffer = engine.audio.buffer_size
        return HStack(alignment: .top, spacing: 12) {
            field("Sample Rate") {
                Picker("Sample Rate", selection: Binding(
                    get: { engine.audio.sample_rate },
                    set: { _ = apply(selection, rate: $0) }
                )) {
                    ForEach(capabilities.sampleRates, id: \.self) { Text(Desk.rate($0)).tag($0) }
                    if !capabilities.sampleRates.contains(rate) {
                        Text(rate > 0 ? Desk.rate(rate) : "Unavailable").tag(rate)
                    }
                }
                .disabled(capabilities.sampleRates.isEmpty)
            }
            field("Buffer Size") {
                Picker("Buffer Size", selection: Binding(
                    get: { engine.audio.buffer_size },
                    set: { _ = apply(selection, buffer: $0) }
                )) {
                    ForEach(capabilities.bufferSizes, id: \.self) { Text(Desk.samples($0)).tag($0) }
                    if !capabilities.bufferSizes.contains(buffer) {
                        Text(buffer > 0 ? Desk.samples(buffer) : "Unavailable").tag(buffer)
                    }
                }
                .disabled(capabilities.bufferSizes.isEmpty)
            }
        }
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(Desk.secondary)
            content().labelsHidden().pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statusLine: String {
        if engine.audio.device_disconnected { return "Waiting for \(engine.disconnectedDeviceLabel) to reconnect." }
        if engine.audio.is_running {
            return "\(engine.audio.input_channels) input channels · \(engine.audio.output_channels) output channels"
        }
        return engine.isOfflinePrep ? "Offline Prep — build racks, patch channels, and edit plugins without audio hardware."
            : "Select an interface or use Offline Prep."
    }

    private func pair(for device: AudioDevice) -> DevicePair {
        DevicePair(input: device.inputs > 0 ? device.name : "", output: device.outputs > 0 ? device.name : "")
    }

    private func syncActiveDevices() {
        lastActiveDevices = activeDevices
        selection = activeDevices == .offline && !engine.isOfflinePrep ? .systemDefault : activeDevices
        if interface == nil { separateIO = true }
        refreshCapabilities()
    }

    private func refreshCapabilities() {
        capabilities = engine.deviceCapabilities(input: selection.input, output: selection.output)
        if interface == nil { separateIO = true }
    }

    @discardableResult
    private func apply(_ pair: DevicePair, rate: Double? = nil, buffer: Int32? = nil) -> Bool {
        let options = engine.deviceCapabilities(input: pair.input, output: pair.output)
        let currentRate = engine.audio.sample_rate
        let currentBuffer = engine.audio.buffer_size
        let nextRate = rate ?? (options.sampleRates.contains(currentRate) ? currentRate : pair == .offline ? 48000 : 0)
        let nextBuffer = buffer ?? (options.bufferSizes.contains(currentBuffer) ? currentBuffer : pair == .offline ? 128 : 0)
        guard engine.selectDevice(input: pair.input, output: pair.output, rate: nextRate, buffer: nextBuffer) else {
            return false
        }
        selection = pair
        lastActiveDevices = activeDevices
        capabilities = options
        return true
    }
}

private struct TemplateRow: View {
    let title: String
    let detail: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HubRowLabel(title: title, detail: detail)
        }
        .buttonStyle(.plain)
        .background(hovered ? Desk.active : Desk.bay, in: RoundedRectangle(cornerRadius: Desk.Radius.control))
        .onHover { hovered = $0 }
    }
}

private struct HubRowLabel: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).fontWeight(.semibold).lineLimit(1)
            Text(detail).font(.system(size: 10).monospacedDigit()).foregroundStyle(Desk.secondary)
                .lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct RecentSessionRow: View {
    let url: URL
    let canOpen: Bool
    let open: () -> Void
    let remove: () -> Void
    @State private var hovered = false
    @State private var exists = true
    @State private var modified: Date?

    var body: some View {
        HStack(spacing: 4) {
            Button(action: open) {
                HubRowLabel(title: url.lastPathComponent,
                            detail: (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
            }
            .buttonStyle(.plain)
            .disabled(!canOpen || !exists)

            if exists {
                if let modified {
                    Text(modified, format: .dateTime.month(.abbreviated).day().year())
                        .font(Desk.number).foregroundStyle(Desk.secondary)
                }
            } else {
                Text("Missing").font(Desk.label).foregroundStyle(Desk.amber)
            }
            DeskRemoveButton(size: 24, title: "Remove from Recent", action: remove)
                .opacity(hovered ? 1 : 0)
                .allowsHitTesting(hovered)
                .accessibilityHidden(!hovered)
        }
        .padding(.trailing, 4)
        .background(hovered ? Desk.active : Desk.surface, in: RoundedRectangle(cornerRadius: Desk.Radius.control))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .help(url.path)
        .contextMenu {
            Button("Open", action: open).disabled(!canOpen || !exists)
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.disabled(!exists)
            Button("Remove from Recent", action: remove)
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() {
        exists = FileManager.default.fileExists(atPath: url.path)
        modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}
