import AppKit
import CoreGraphics
import SwiftUI

@MainActor
struct SettingsView: View {
    @ObservedObject var engine: EngineController
    @ObservedObject var updater: UpdateController
    @ObservedObject private var previews: PluginPreviewStore
    var rack = RackPreferences()

    @AppStorage(AppPreferenceKeys.startupDeviceBehavior) private var startup = StartupDeviceBehavior.systemDefault
    @AppStorage(AppPreferenceKeys.defaultNewChainStereo) private var stereo = false
    @AppStorage(AppPreferenceKeys.scanIncludeAU) private var scanAU = true
    @AppStorage(AppPreferenceKeys.scanIncludeVST3) private var scanVST3 = true
    @AppStorage(AppPreferenceKeys.scanTimeoutProfile) private var timeout = ScanTimeoutProfile.standard
    @AppStorage(AppPreferenceKeys.singlePluginWindowMode) private var singleWindow = false
    @AppStorage(AppPreferenceKeys.confirmOnDelete) private var confirmDelete = true
    @AppStorage(AppPreferenceKeys.autosaveIntervalSeconds) private var autosave = AutosaveIntervalOption.thirtySeconds
    @AppStorage(AppPreferenceKeys.confirmShowModeQuit) private var confirmQuit = true
    @AppStorage(AppPreferenceKeys.confirmShowModeUnlock) private var confirmUnlock = false
    @AppStorage(AppPreferenceKeys.showProjectHubOnStartup) private var showProjectHubOnStartup = true

    @State private var blacklist: [String] = []
    @State private var blacklistMessage: String?
    @State private var blacklistFileExists = false

    init(engine: EngineController, updater: UpdateController) {
        self.engine = engine
        self.updater = updater
        previews = engine.previews
    }

    var body: some View {
        TabView {
            audioTab.tabItem { Label("Audio & Engine", systemImage: "waveform") }
            pluginTab.tabItem { Label("Plugins", systemImage: "puzzlepiece.extension") }
            interfaceTab.tabItem { Label("Interface", systemImage: "rectangle.3.group") }
            backupTab.tabItem { Label("Safety & Backup", systemImage: "externaldrive") }
            updatesTab.tabItem { Label("Updates", systemImage: "arrow.triangle.2.circlepath") }
        }
        .padding(12)
        .frame(width: 560, height: 410)
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(Desk.text)
        .background(Desk.canvas)
        .tint(Desk.blue)
        .onChange(of: autosave) { _, _ in engine.autosave.reloadPreferences() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            previews.recheckScreenCapturePermission()
        }
    }

    private var audioTab: some View {
        tabContent {
            section("Engine") {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Startup Device", selection: $startup) {
                        Text("System Default").tag(StartupDeviceBehavior.systemDefault)
                        Text("Remember Last Used").tag(StartupDeviceBehavior.rememberLastDevice)
                    }
                    Toggle("Multicore DSP (Audio Workgroups)", isOn: Binding(
                        get: { engine.multicoreEnabled },
                        set: { engine.setMulticoreEnabled($0) }
                    ))
                }
                .disabled(engine.showMode)
                if engine.showMode {
                    Text("Device and multicore settings are locked in Show Mode.")
                        .foregroundStyle(Desk.amber)
                }
                Picker("Default New Chain Format", selection: $stereo) {
                    Text("Mono").tag(false)
                    Text("Stereo").tag(true)
                }
            }
            section("Audio Status") {
                readout("Device", deviceSummary)
                let format = engine.audio.is_running
                    ? "\(Desk.rate(engine.audio.sample_rate)) · \(Desk.samples(engine.audio.buffer_size))" : "—"
                readout("Rate / Buffer", format)
                readout("Workgroup Workers", "\(engine.audio.multicore_worker_count)")
                Text(engine.audio.device_disconnected
                     ? "Auto-reconnect active · Waiting for \(engine.disconnectedDeviceLabel)"
                     : "Audio automatically reconnects after device loss.")
                    .foregroundStyle(engine.audio.device_disconnected ? Desk.amber : Desk.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var deviceSummary: String {
        if engine.audio.device_disconnected { return "Disconnected" }
        guard engine.audio.is_running else { return "Audio stopped" }
        if engine.inputDevice == engine.outputDevice { return engine.outputDevice }
        return [engine.inputDevice, engine.outputDevice].filter { !$0.isEmpty }.joined(separator: " / ")
    }

    private var pluginTab: some View {
        tabContent {
            section("Scanner") {
                HStack(spacing: 18) {
                    Toggle("Scan AudioUnit (AU)", isOn: $scanAU).disabled(scanAU && !scanVST3)
                    Toggle("Scan VST3", isOn: $scanVST3).disabled(scanVST3 && !scanAU)
                }
                Picker("Scanner Watchdog Timeout", selection: $timeout) {
                    ForEach(ScanTimeoutProfile.allCases, id: \.self) { profile in
                        Text(profile.title).tag(profile)
                    }
                }
                Text("AU / VST3 limits. VST3 shells are given at least 180s.")
                    .foregroundStyle(Desk.secondary)
            }
            section("Blacklist") {
                Text(blacklistMessage ?? "\(blacklist.count) entries")
                    .foregroundStyle(blacklistMessage == nil ? Desk.secondary : Desk.amber)
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(blacklist, id: \.self) { entry in
                            Text(entry.replacingOccurrences(of: "\t", with: " · "))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(entry)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 76)
                .background(Desk.bay, in: RoundedRectangle(cornerRadius: Desk.Radius.control))
                HStack {
                    Button("Clear Blacklist") {
                        if engine.clearPluginBlacklist() { reloadBlacklist() }
                        else { blacklistMessage = "Could not clear the plugin blacklist." }
                    }
                    .disabled(engine.showMode || engine.scanning || engine.handle == nil || !blacklistFileExists)
                    Button("Reveal File") {
                        NSWorkspace.shared.activateFileViewerSelecting([AppPreferences.blacklistFileURL])
                    }
                    .disabled(!blacklistFileExists)
                }
                .buttonStyle(DeskButton())
            }
        }
        .onAppear(perform: reloadBlacklist)
        .onChange(of: engine.blacklistedCount) { _, _ in reloadBlacklist() }
        .onChange(of: engine.scanning) { _, _ in reloadBlacklist() }
    }

    private var interfaceTab: some View {
        tabContent {
            section("Rack") {
                Toggle("Show Project Hub on startup", isOn: $showProjectHubOnStartup)
                Picker("Rack Layout", selection: rack.$layout) {
                    ForEach(RackLayout.allCases, id: \.self) { layout in
                        Text(layout.rawValue).tag(layout)
                    }
                }
                Toggle("Show Plugin Previews", isOn: rack.$previews)
                Toggle("Confirm before deleting channels with plugins", isOn: $confirmDelete)
            }
            section("Plugin Windows") {
                Toggle("GPU Plugin Snapshots (ScreenCaptureKit)", isOn: rack.$enhanced)
                let granted = CGPreflightScreenCaptureAccess() && !previews.screenCapturePermissionMissing
                readout("Screen Recording", granted ? "Granted" : "Permission Required",
                        signal: granted ? Desk.green : Desk.amber)
                HStack {
                    Button("Grant Permission…") {
                        previews.requestScreenCapturePermission()
                        previews.openScreenRecordingSettings()
                    }
                    .disabled(granted)
                    Button("Refresh Open Previews") {
                        previews.resetScreenCaptureDecline()
                        engine.captureOpenPreviews()
                    }
                        .disabled(!rack.previews || engine.openEditors.isEmpty)
                }
                .buttonStyle(DeskButton())
                if !granted {
                    Text("Relaunch StageInsert after enabling Screen Recording in System Settings. After an update, remove the old entry (−) and re-add if needed.")
                        .foregroundStyle(Desk.secondary)
                }
                Toggle("Single Plugin Window Mode", isOn: $singleWindow)
                Text("Opening another plugin closes unpinned windows. Pinned windows stay open.")
                    .foregroundStyle(Desk.secondary)
            }
        }
        .onAppear { previews.recheckScreenCapturePermission() }
    }

    private var backupTab: some View {
        tabContent {
            section("Recovery") {
                Picker("Background Autosave", selection: $autosave) {
                    ForEach(AutosaveIntervalOption.allCases, id: \.self) { interval in
                        Text(interval.title).tag(interval)
                    }
                }
                Text(StatusBarView.autosaveStatus(for: engine))
                    .foregroundStyle(Desk.secondary)
                Text("Writes recovery snapshots on the selected interval when dirty. Turning autosave off clears existing recovery files.")
                    .foregroundStyle(Desk.secondary)
                Button("Reveal Recovery Folder") {
                    NSWorkspace.shared.open(engine.autosave.recoveryFolderURL)
                }
                .buttonStyle(DeskButton())
            }
            section("Show Mode") {
                Toggle("Confirm before quitting while Show Mode is locked", isOn: $confirmQuit)
                Toggle("Confirm before unlocking Show Mode", isOn: $confirmUnlock)
            }
        }
    }

    private var updatesTab: some View {
        tabContent {
            section("Software Updates") {
                readout("Installed", Bundle.main.stageInsertVersionLabel)
                Toggle("Automatically check for updates", isOn: $updater.automaticallyChecksForUpdates)
                    .disabled(!updater.isConfigured || engine.showMode)
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .buttonStyle(DeskButton())
                    .disabled(!updater.canCheckForUpdates || engine.showMode)
                Text("Automatic checks are deferred during Show Mode or live audio. Show Mode blocks update restarts.")
                    .foregroundStyle(Desk.secondary)
                if !updater.isConfigured {
                    Text("Updates are unavailable. This build is missing an update key or feed URL.")
                        .foregroundStyle(Desk.amber)
                }
                if engine.showMode {
                    Text("Updates are locked in Show Mode.")
                        .foregroundStyle(Desk.amber)
                }
                if updater.hasAvailableUpdate {
                    Text("An update is available. Choose Check for Updates to review it.")
                        .foregroundStyle(Desk.secondary)
                }
                if let status = updater.status {
                    Text(status).foregroundStyle(Desk.amber)
                }
                if updater.hasPostponedRelaunch {
                    Button("Restart to Update") { updater.resumeRelaunch() }
                        .buttonStyle(DeskButton())
                        .disabled(engine.showMode)
                }
            }
        }
    }

    private func tabContent<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10, content: content)
                .padding(12)
        }
        .background(Desk.canvas)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(Desk.label)
                .foregroundStyle(Desk.secondary)
                .accessibilityAddTraits(.isHeader)
            DeskDivider()
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Desk.surface, in: RoundedRectangle(cornerRadius: Desk.Radius.card))
    }

    private func readout(_ label: String, _ value: String, signal: Color = Desk.text) -> some View {
        HStack {
            Text(label).foregroundStyle(Desk.secondary)
            Spacer(minLength: 8)
            Text(value)
                .foregroundStyle(signal)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(value)
        }
        .accessibilityElement(children: .combine)
    }

    private func reloadBlacklist() {
        blacklistFileExists = FileManager.default.fileExists(atPath: AppPreferences.blacklistFileURL.path)
        do {
            blacklist = try AppPreferences.readBlacklist()
            blacklistMessage = nil
        } catch {
            blacklist = []
            blacklistMessage = "Could not read the plugin blacklist."
        }
    }
}
