import Foundation

final class AppActivityGuard {
    private enum Mode {
        case inactive
        case audioActive
        case showModeActive
    }

    private let processInfo = ProcessInfo.processInfo
    private var mode = Mode.inactive
    private var token: NSObjectProtocol?

    func update(audioRunning: Bool, showMode: Bool) {
        let nextMode: Mode = audioRunning ? (showMode ? .showModeActive : .audioActive) : .inactive
        guard nextMode != mode else { return }
        stop()
        guard nextMode != .inactive else { return }

        var options: ProcessInfo.ActivityOptions = [.userInitiated, .latencyCritical, .idleSystemSleepDisabled]
        let reason: String
        if nextMode == .showModeActive {
            options.insert(.idleDisplaySleepDisabled)
            reason = "StageInsert live Show Mode active"
        } else {
            reason = "StageInsert live audio engine active"
        }
        token = processInfo.beginActivity(options: options, reason: reason)
        mode = nextMode
    }

    func stop() {
        if let token { processInfo.endActivity(token) }
        token = nil
        mode = .inactive
    }

    deinit { stop() }
}
