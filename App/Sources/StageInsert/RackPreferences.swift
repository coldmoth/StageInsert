import CoreGraphics
import SwiftUI

struct RackPreferences: DynamicProperty {
    @AppStorage("rack.stripWidth") var width = 252.0
    @AppStorage("rack.listHeight") var listHeight = 116.0
    @AppStorage("rack.layout") var layout = RackLayout.strips
    @AppStorage("rack.showPreviews") var previews = true
    @AppStorage("rack.allowScreenCapturePreviews") var enhanced = false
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

    func update() {
        let enabled = rack?.isKeyWindow == true && !(rack?.firstResponder is NSText)
        if enabled != acceptsCommands { acceptsCommands = enabled }
    }
}

struct RackCommands: Commands {
    @ObservedObject var focus: RackFocus
    @ObservedObject var engine: EngineController
    var prefs = RackPreferences()

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Session") { engine.newSession() }
                .keyboardShortcut("n", modifiers: .command)
            Button("Open Session…") { engine.openSessionPanel() }
                .keyboardShortcut("o", modifiers: .command)
            Menu("Open Recent") {
                if engine.recentSessionURLs.isEmpty {
                    Button("No Recent Sessions") {}.disabled(true)
                } else {
                    ForEach(engine.recentSessionURLs, id: \.path) { url in
                        Button(url.lastPathComponent) { engine.openSession(from: url) }
                    }
                    Divider()
                    Button("Clear Menu") { engine.clearRecentSessions() }
                }
            }
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save Session") { _ = engine.saveSession() }
                .keyboardShortcut("s", modifiers: .command)
            Button("Save Session As…") { _ = engine.saveSessionAs() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
        }
        CommandGroup(after: .toolbar) {
            WidthCommands(shortcuts: focus.acceptsCommands)
            Toggle("Show Plugin Previews", isOn: prefs.$previews)
                .keyboardShortcut("p", modifiers: [.command, .shift]).disabled(!focus.acceptsCommands)
            PreviewCommands(engine: engine)
            Divider()
            Button("Reset All Peaks") { engine.resetAllPeaks() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Plugins & Scanner…") { engine.openPluginManager() }
            Divider()
            Button("Link / Unlink Selected Channels") { engine.toggleLinkSelection() }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(!focus.acceptsCommands || (engine.selectedChainIDs.count < 2 && engine.linkedChainIDs.count < 2))
            Button("Clear Channel Selection") { engine.clearSelection() }
                .keyboardShortcut(.escape, modifiers: [])
                .disabled(!focus.acceptsCommands)
        }
    }
}
