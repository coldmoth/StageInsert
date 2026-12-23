import SwiftUI

struct RackPreferences: DynamicProperty {
    @AppStorage("rack.stripWidth") var width = 252.0
    @AppStorage("rack.layout") var layout = RackLayout.strips
    @AppStorage("rack.showPreviews") var previews = true
    @AppStorage("rack.allowScreenCapturePreviews") var enhanced = false
    var stripWidth: Double { min(384, max(168, width)) }
}

struct WidthCommands: View {
    var shortcuts = true
    var prefs = RackPreferences()

    var body: some View {
        Menu("Channel Width") {
            Button("Compact") { prefs.width = 176 }
            Button("Standard") { prefs.width = 252 }
            Button("Wide") { prefs.width = 336 }
            Divider()
            Button("Widen Strips") { prefs.width = min(384, prefs.stripWidth + 16) }.keyboardShortcut(shortcuts ? KeyboardShortcut("=") : nil)
            Button("Narrow Strips") { prefs.width = max(168, prefs.stripWidth - 16) }.keyboardShortcut(shortcuts ? KeyboardShortcut("-") : nil)
            Button("Reset Strip Width") { prefs.width = 252 }.keyboardShortcut(shortcuts ? KeyboardShortcut("0") : nil)
        }.disabled(prefs.layout != .strips)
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
        CommandGroup(after: .toolbar) {
            WidthCommands().disabled(!focus.acceptsCommands)
            Toggle("Show Plugin Previews", isOn: prefs.$previews)
                .keyboardShortcut("p", modifiers: [.command, .shift]).disabled(!focus.acceptsCommands)
            Toggle("GPU Plugin Snapshots (Uses macOS Screen Permission)", isOn: prefs.$enhanced)
            Divider()
            Button("Reset All Peaks") { engine.resetAllPeaks() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Plugins & Scanner…") { engine.openPluginManager() }
        }
    }
}
