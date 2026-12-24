import AppKit
import CoreGraphics
import SwiftUI

struct RackPreferences: DynamicProperty {
    @AppStorage("rack.stripWidth") var width = 252.0
    @AppStorage("rack.listHeight") var listHeight = 116.0
    @AppStorage("rack.layout") var layout = RackLayout.strips
    @AppStorage("rack.showPreviews") var previews = true
    @AppStorage("rack.allowScreenCapturePreviews") var enhanced = false
    @AppStorage(AppPreferenceKeys.showCueSidebar) var showCueSidebar = false
    var listRowHeight: Double { min(184, max(84, listHeight)) }
    var stripWidth: Double { min(384, max(168, width)) }
}

struct WidthCommands: View {
    var shortcuts = true
    var prefs = RackPreferences()

    private var list: Bool { prefs.layout == .list }

    var body: some View {
        Menu(list ? "Channel Row Height" : "Channel Width") {
            Button("Compact") { setSize(strip: 176, row: 84) }
            Button("Standard") { setSize(strip: 252, row: 116) }
            Button("Wide") { setSize(strip: 336, row: 156) }
            Divider()
            Button(list ? "Increase Row Height" : "Widen Strips") {
                setSize(strip: min(384, prefs.stripWidth + 16), row: min(184, prefs.listRowHeight + 12))
            }.keyboardShortcut(shortcuts ? KeyboardShortcut("=") : nil)
            Button(list ? "Decrease Row Height" : "Narrow Strips") {
                setSize(strip: max(168, prefs.stripWidth - 16), row: max(84, prefs.listRowHeight - 12))
            }.keyboardShortcut(shortcuts ? KeyboardShortcut("-") : nil)
            Button(list ? "Reset Row Height" : "Reset Strip Width") {
                setSize(strip: 252, row: 116)
            }.keyboardShortcut(shortcuts ? KeyboardShortcut("0") : nil)
        }
    }

    private func setSize(strip: Double, row: Double) {
        if list { prefs.listHeight = row }
        else { prefs.width = strip }
    }
}

struct PreviewCommands: View {
    let engine: EngineController
    @ObservedObject private var previews: PluginPreviewStore
    private var prefs = RackPreferences()

    init(engine: EngineController) {
        self.engine = engine
        previews = engine.previews
    }

    var body: some View {
        Toggle("GPU Plugin Snapshots", isOn: prefs.$enhanced)
        if !CGPreflightScreenCaptureAccess() || previews.screenCapturePermissionMissing {
            Button("Grant Screen Recording Permission…") {
                previews.requestScreenCapturePermission()
                previews.openScreenRecordingSettings()
            }
        }
        Button("Refresh Open Previews") { engine.captureOpenPreviews() }
    }
}

@MainActor
final class RackFocus: ObservableObject {
    @Published var acceptsCommands = false
    weak var rack: NSWindow?

    var canHandleCommands: Bool {
        guard let rack, rack.isKeyWindow, rack.attachedSheet == nil else { return false }
        let responder = rack.firstResponder
        return !(responder is NSText || responder is NSTextField)
    }

    func update() {
        let enabled = canHandleCommands
        if enabled != acceptsCommands { acceptsCommands = enabled }
    }
}

struct RackCommands: Commands {
    @ObservedObject var focus: RackFocus
    @ObservedObject var engine: EngineController
    var prefs = RackPreferences()

    private var hasSelectionOutsideSheet: Bool {
        routingCommandsEnabled && !engine.selectedChainIDs.isEmpty
    }

    private var routingCommandsEnabled: Bool {
        engine.picking == nil && !engine.showingPluginManager && !engine.showingIOMatrix
    }

    private var selectionCommandsEnabled: Bool { focus.acceptsCommands && hasSelectionOutsideSheet }

    private func performSelectionCommand(_ action: () -> Void) {
        guard focus.canHandleCommands, hasSelectionOutsideSheet else { return }
        action()
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Session") { if !engine.showMode { engine.newSession() } }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(engine.showMode)
            Button("Open Session…") { engine.openUnlockedSessionPanel() }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(engine.showMode)
            Menu("Open Recent") {
                if engine.recentSessionURLs.isEmpty {
                    Button("No Recent Sessions") {}.disabled(true)
                } else {
                    ForEach(engine.recentSessionURLs, id: \.path) { url in
                        Button(url.lastPathComponent) { if !engine.showMode { engine.openSession(from: url) } }
                    }
                    Divider()
                    Button("Clear Menu") { engine.clearRecentSessions() }
                }
            }
            .disabled(engine.showMode)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save Session") { _ = engine.saveSession() }
                .keyboardShortcut("s", modifiers: .command)
            Button("Save Session As…") { _ = engine.saveSessionAs() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
        }
        CommandGroup(after: .toolbar) {
            Button("I/O Matrix") { engine.showingIOMatrix = true }
                .keyboardShortcut("m", modifiers: .command)
                .disabled(!focus.acceptsCommands || !routingCommandsEnabled)
            Button(engine.showMode ? "Unlock Show Mode" : "Lock Show Mode") { engine.toggleShowMode() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(!engine.showMode && !engine.loadingSlots.isEmpty)
            WidthCommands(shortcuts: focus.acceptsCommands)
            Toggle("Show Plugin Previews", isOn: prefs.$previews)
                .keyboardShortcut("p", modifiers: [.command, .shift]).disabled(!focus.acceptsCommands)
            PreviewCommands(engine: engine)
            Toggle("Show Cue Sidebar", isOn: prefs.$showCueSidebar)
                .keyboardShortcut("k", modifiers: [.command, .option])
            Button("Close All Plugin Windows") { engine.windows.closeAllInteractive() }
                .keyboardShortcut("w", modifiers: [.command, .option])
                .disabled(!routingCommandsEnabled)
            Divider()
            Button("Reset All Peaks") { engine.resetAllPeaks() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Plugins & Scanner…") { engine.openPluginManager() }.disabled(engine.showMode)
            Divider()
            Button("Link / Unlink Selected Channels") { engine.quickLinkSelection() }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(engine.showMode || !focus.acceptsCommands || (engine.selectedChainIDs.count < 2 && !engine.anyActiveLinkGroup))
        }
        CommandMenu("Snapshots") {
            Button("Capture Snapshot") { engine.captureSnapshot() }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(engine.showMode || engine.handle == nil || !focus.acceptsCommands)
            Button("Previous Snapshot") { engine.recallAdjacentSnapshot(delta: -1) }
                .keyboardShortcut("[", modifiers: [.command, .option])
                .disabled(!engine.canRecallAdjacentSnapshot(delta: -1) || !focus.acceptsCommands)
            Button("Next Snapshot") { engine.recallAdjacentSnapshot(delta: 1) }
                .keyboardShortcut("]", modifiers: [.command, .option])
                .disabled(!engine.canRecallAdjacentSnapshot(delta: 1) || !focus.acceptsCommands)
        }
        CommandMenu("Channel") {
            Button("Clear All PFL") { engine.clearAllPFL() }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(engine.pflActiveChains.isEmpty)
            Divider()
            Button("New Bus") { if !engine.showMode { engine.addBus() } }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(engine.showMode || !focus.acceptsCommands || !routingCommandsEnabled)
            Divider()
            Button("Mute / Unmute Selected") {
                performSelectionCommand(engine.toggleMuteSelected)
            }
            .keyboardShortcut("m", modifiers: [])
            .disabled(!selectionCommandsEnabled)
            Button("Bypass / Unbypass Selected") {
                performSelectionCommand(engine.toggleBypassSelected)
            }
            .keyboardShortcut("b", modifiers: [])
            .disabled(!selectionCommandsEnabled)
            Button("Duplicate Selected") {
                if !engine.showMode { performSelectionCommand(engine.duplicateSelectedChains) }
            }
            .keyboardShortcut("d", modifiers: [])
            .disabled(engine.showMode || !selectionCommandsEnabled)
            Button("Delete Selected") {
                performSelectionCommand { deleteSelectedChannels(engine: engine) }
            }
            .keyboardShortcut(.delete, modifiers: [])
            .disabled(engine.showMode || !selectionCommandsEnabled)
            Divider()
            Button("Clear Channel Selection") {
                performSelectionCommand(engine.clearSelection)
            }
            .keyboardShortcut(.escape, modifiers: [])
            .disabled(!selectionCommandsEnabled)
        }
    }
}
