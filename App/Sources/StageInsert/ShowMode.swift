import AppKit

extension EngineController {
    func toggleShowMode() {
        guard showMode || loadingSlots.isEmpty else { return }
        showMode.toggle()
        if showMode {
            picking = nil
            showingPluginManager = false
        }
    }

    func openUnlockedSessionPanel() {
        guard !showMode else { return }
        if isDirty {
            guard SessionStore.confirmDiscardIfNeeded(sessionName: sessionTitle, onSave: { self.saveSession() }) else {
                return
            }
        }
        guard !showMode, let url = SessionStore.runOpenPanel(), !showMode else { return }
        openSession(from: url, confirmDirty: false)
    }
}

@MainActor
func confirmShowModeQuit() -> Bool {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "Show Mode is Active"
    alert.informativeText = "Quitting will stop live audio processing. Quit StageInsert anyway?"
    alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
    let quit = alert.addButton(withTitle: "Quit")
    quit.hasDestructiveAction = true
    quit.keyEquivalent = ""
    return alert.runModal() == .alertSecondButtonReturn
}
