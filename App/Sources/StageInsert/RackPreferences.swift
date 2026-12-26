import AppKit
import CoreGraphics
import SwiftUI

struct RackPreferences: DynamicProperty {
    @AppStorage("rack.stripWidth") var width = 252.0
    @AppStorage("rack.listHeight") var listHeight = 116.0
    @AppStorage("rack.layout") var layout = RackLayout.strips
    @AppStorage("rack.showPreviews") var previews = true
    @AppStorage("rack.allowScreenCapturePreviews") var enhanced = false
    @AppStorage(AppPreferenceKeys.showCueSidebar) private var cueSidebar = false
    @AppStorage(AppPreferenceKeys.showMasterMetersSidebar) private var masterMetersSidebar = false

    var showCueSidebar: Bool {
        get { cueSidebar && !masterMetersSidebar }
        nonmutating set {
            if newValue { masterMetersSidebar = false }
            cueSidebar = newValue
        }
    }

    var showMasterMetersSidebar: Bool {
        get { masterMetersSidebar }
        nonmutating set {
            if newValue { cueSidebar = false }
            masterMetersSidebar = newValue
        }
    }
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
        Button("Refresh Open Previews") {
            previews.resetScreenCaptureDecline()
            engine.captureOpenPreviews()
        }
    }
}

@MainActor
final class RackFocus: ObservableObject {
    @Published var acceptsCommands = false
    weak var rack: NSWindow?
    private var didExpandWindow = false

    func attach(to window: NSWindow) {
        rack = window
        if !didExpandWindow, let frame = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame {
            didExpandWindow = true
            window.setFrame(frame, display: true)
        }
        update()
    }

    var isRackOpen: Bool { rack?.isVisible == true || rack?.isMiniaturized == true }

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
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var focus: RackFocus
    @ObservedObject var engine: EngineController
    @ObservedObject var updater: UpdateController
    @ObservedObject var rackUndo: RackUndoManager
    @ObservedObject var searchState: ChannelSearchState
    @Binding var showShortcutsReference: Bool
    let onJumpToChain: (Int32) -> Void
    @State private var templateRefreshToken = 0
    @MainActor private static var userTemplates = SessionTemplateStore.listUserTemplates()
    var prefs = RackPreferences()

    private var hasSelectionOutsideSheet: Bool {
        routingCommandsEnabled && !engine.selectedChainIDs.isEmpty
    }

    private var routingCommandsEnabled: Bool {
        !engine.showingProjectHub && engine.picking == nil && !engine.showingPluginManager && !engine.showingIOMatrix
            && !showShortcutsReference && !engine.showingSetupAssistant
    }

    private var selectionCommandsEnabled: Bool { focus.acceptsCommands && hasSelectionOutsideSheet }
    private var canClosePluginWithEscape: Bool { focus.acceptsCommands && routingCommandsEnabled && !engine.openEditors.isEmpty }

    private func performSelectionCommand(_ action: () -> Void) {
        guard focus.canHandleCommands, hasSelectionOutsideSheet else { return }
        action()
    }

    private var handlesRackUndo: Bool { focus.canHandleCommands && routingCommandsEnabled }

    private func undoTitle(_ verb: String, actionName: String?) -> String {
        guard handlesRackUndo, let actionName else { return verb }
        return "\(verb) \(actionName)"
    }

    private func showRack(ifSucceeded succeeded: Bool) {
        guard succeeded else { return }
        engine.showingProjectHub = false
        if !focus.isRackOpen { openWindow(id: "rack") }
    }

    private func createFromTemplate(_ session: StageInsertSession, name: String) {
        showRack(ifSucceeded: engine.newSessionFromTemplate(
            session, templateName: name, confirmDirty: engine.hasEnteredRack || engine.isDirty
        ))
    }

    private var templateMenu: some View {
        Menu("New from Template") {
            ForEach(SessionTemplateStore.builtInTemplates) { template in
                Button(template.name) { createFromTemplate(template.build(), name: template.name) }
            }
            Divider()
            let templates = Self.userTemplates
            if templates.isEmpty {
                Button("No Saved Templates") {}.disabled(true)
            } else {
                ForEach(templates) { template in
                    Button(template.name) {
                        guard !engine.showMode else { return }
                        do {
                            let session = try SessionTemplateStore.loadTemplate(from: template.url)
                            createFromTemplate(session, name: template.name)
                        } catch {
                            showRackFileError("Could Not Load Template", error: error)
                        }
                    }
                }
            }
            Divider()
            Button("Reveal Templates Folder") { SessionTemplateStore.revealInFinder() }
        }
        .id(templateRefreshToken)
        .disabled(engine.showMode)
    }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About StageInsert") { openWindow(id: "about") }
            Button("Check for Updates…") { updater.checkForUpdates() }
                .disabled(!updater.canCheckForUpdates || engine.showMode)
        }
        CommandGroup(replacing: .newItem) {
            Button("New Session") {
                showRack(ifSucceeded: engine.newSession(confirmDirty: engine.hasEnteredRack || engine.isDirty))
            }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(engine.showMode)
            templateMenu
            Button("Project Hub…") {
                searchState.close()
                engine.picking = nil
                engine.showingPluginManager = false
                engine.showingIOMatrix = false
                engine.showingProjectHub = true
                if !focus.isRackOpen { openWindow(id: "rack") }
            }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(engine.showMode)
            Button("Open Session…") {
                showRack(ifSucceeded: engine.openSessionPanel(confirmDirty: engine.hasEnteredRack || engine.isDirty))
            }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(engine.showMode)
            Menu("Open Recent") {
                if engine.recentSessionURLs.isEmpty {
                    Button("No Recent Sessions") {}.disabled(true)
                } else {
                    ForEach(engine.recentSessionURLs, id: \.path) { url in
                        Button(url.lastPathComponent) {
                            showRack(ifSucceeded: engine.openSession(
                                from: url, confirmDirty: engine.hasEnteredRack || engine.isDirty
                            ))
                        }
                    }
                    Divider()
                    Button("Clear Menu") { engine.clearRecentSessions() }
                }
            }
            .disabled(engine.showMode)
        }
        CommandGroup(replacing: .saveItem) {
            Group {
                Button("Save Session") { _ = engine.saveSession() }
                    .keyboardShortcut("s", modifiers: .command)
                Button("Save Session As…") { _ = engine.saveSessionAs() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                Button("Save as Template…") {
                    if saveNamedRackItem(title: "Save as Template", defaultName: engine.sessionTitle, kind: "Template",
                                         save: { engine.saveAsTemplate(named: $0, overwrite: $1) }) {
                        Self.userTemplates = SessionTemplateStore.listUserTemplates()
                        templateRefreshToken &+= 1
                    }
                }
            }
            .disabled(engine.showingProjectHub)
        }
        CommandGroup(replacing: .undoRedo) {
            // First responder can change independently of the rack undo stack.
            Button(undoTitle("Undo", actionName: rackUndo.undoActionName)) {
                if handlesRackUndo { _ = rackUndo.undo(on: engine) }
                else { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) }
            }
            .keyboardShortcut("z", modifiers: .command)
            Button(undoTitle("Redo", actionName: rackUndo.redoActionName)) {
                if handlesRackUndo { _ = rackUndo.redo(on: engine) }
                else { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) }
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(after: .textEditing) {
            Group {
                Button("Find Channel or Plugin…") {
                    showShortcutsReference = false
                    searchState.open()
                }
                .keyboardShortcut("f", modifiers: .command)
                Button("Find Next Match") {
                    if searchState.isPresented, let id = searchState.nextMatch() { onJumpToChain(id) }
                }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(!searchState.isPresented)
                Button("Find Previous Match") {
                    if searchState.isPresented, let id = searchState.previousMatch() { onJumpToChain(id) }
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(!searchState.isPresented)
            }
            .disabled(engine.showingProjectHub)
        }
        CommandGroup(replacing: .help) {
            Button("Setup Assistant…") {
                openWindow(id: "rack")
                engine.showingSetupAssistant = true
            }
            .disabled(engine.showMode)
            Button("Export Diagnostics…") { DiagnosticsExporter.export(engine: engine) }
            Button("Keyboard Shortcuts & Gestures") { showShortcutsReference.toggle() }
                .keyboardShortcut("/", modifiers: .command)
        }
        CommandGroup(after: .toolbar) {
            Group {
                Button("I/O Matrix") { engine.showingIOMatrix = true }
                    .keyboardShortcut("m", modifiers: .command)
                    .disabled(!focus.acceptsCommands || !routingCommandsEnabled)
                Button(engine.showMode ? "Unlock Show Mode" : "Lock Show Mode") { engine.toggleShowMode() }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                    .disabled(!engine.showMode && (!engine.loadingSlots.isEmpty || engine.showingSetupAssistant))
                WidthCommands(shortcuts: focus.acceptsCommands)
                Toggle("Show Plugin Previews", isOn: prefs.$previews)
                    .keyboardShortcut("p", modifiers: [.command, .shift]).disabled(!focus.acceptsCommands)
                PreviewCommands(engine: engine)
                Toggle("Show Cue Sidebar", isOn: Binding(
                    get: { prefs.showCueSidebar }, set: { prefs.showCueSidebar = $0 }
                ))
                .keyboardShortcut("k", modifiers: [.command, .option])
                Toggle("Show Master Meters", isOn: Binding(
                    get: { prefs.showMasterMetersSidebar }, set: { prefs.showMasterMetersSidebar = $0 }
                ))
                .keyboardShortcut("m", modifiers: [.command, .option])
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
            .disabled(engine.showingProjectHub)
        }
        CommandMenu("Snapshots") {
            Group {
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
            .disabled(engine.showingProjectHub)
        }
        CommandMenu("Channel") {
            Group {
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
                Button(!engine.openEditors.isEmpty ? "Close Plugin Window" : "Clear Channel Selection") {
                    guard focus.canHandleCommands, routingCommandsEnabled else { return }
                    if engine.windows.closeFrontmostInteractive() { return }
                    if hasSelectionOutsideSheet { engine.clearSelection() }
                }
                .keyboardShortcut(.escape, modifiers: [])
                .disabled(!(canClosePluginWithEscape || selectionCommandsEnabled))
            }
            .disabled(engine.showingProjectHub)
        }
    }
}
