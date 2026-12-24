import AppKit
import OSLog

@MainActor
final class AutosaveManager {
    private struct Metadata: Codable {
        let originalPath: String?
        let savedAt: Date
    }

    nonisolated private static let log = Logger(subsystem: "org.stageinsert.StageInsert", category: "Recovery")
    private let writer = DispatchQueue(label: "org.stageinsert.recovery")
    private let directory: URL
    var recoveryFolderURL: URL { directory }
    private var sentinel: URL { directory.appendingPathComponent("running.lock") }
    private var session: URL { directory.appendingPathComponent("autosave.stageinsert") }
    private var metadata: URL { directory.appendingPathComponent("autosave.meta.json") }
    private weak var engine: EngineController?
    private var timer: Timer?
    private var debounce: Timer?
    private var autosaveRevision: UInt64 = 0
    private var savedRevision: UInt64?
    private var recoveryGeneration: UInt64 = 0
    private var writing = false
    private var restoring = false
    private var hadUncleanExit = false

    init() {
        let override = ProcessInfo.processInfo.environment["STAGEINSERT_DATA_DIR"]
        let root = override.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL.applicationSupportDirectory.appendingPathComponent("StageInsert", isDirectory: true)
        directory = root.appendingPathComponent("Recovery", isDirectory: true)
    }

    func start(engine: EngineController) {
        guard self.engine == nil else { return }
        self.engine = engine
        let files = FileManager.default
        hadUncleanExit = files.fileExists(atPath: sentinel.path)
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data().write(to: sentinel, options: .atomic)
        } catch {
            Self.log.error("Could not start recovery: \(error.localizedDescription)")
        }
        reloadPreferences(clearIfDisabled: false)
    }

    func reloadPreferences(clearIfDisabled: Bool = true) {
        timer?.invalidate()
        timer = nil
        debounce?.invalidate()
        debounce = nil
        let interval = AppPreferences.autosaveIntervalSeconds
        engine?.setAutosaveIntervalSeconds(interval)
        guard engine != nil else { return }
        guard interval > 0 else {
            if clearIfDisabled { clear() }
            return
        }
        let timer = Timer(timeInterval: TimeInterval(interval), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.autosaveIfNeeded(periodic: true) }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func markDirty() {
        autosaveRevision &+= 1
        debounce?.invalidate()
        debounce = nil
    }

    func clear() {
        guard !restoring else { return }
        debounce?.invalidate()
        debounce = nil
        autosaveRevision &+= 1
        savedRevision = nil
        recoveryGeneration &+= 1
        if engine?.lastAutosaveDate != nil { engine?.setLastAutosaveDate(nil) }
        let (session, metadata) = (session, metadata)
        writer.sync {
            Self.remove(session)
            Self.remove(metadata)
        }
    }

    func shutdown() {
        guard engine != nil else { return }
        timer?.invalidate()
        timer = nil
        clear()
        engine = nil
        Self.remove(sentinel)
    }

    func offerRecovery() {
        guard let engine, engine.handle != nil, !engine.showMode, hadUncleanExit,
              FileManager.default.fileExists(atPath: session.path) else { return }
        let savedMetadata = (try? Data(contentsOf: metadata)).flatMap {
            try? JSONDecoder().decode(Metadata.self, from: $0)
        }
        let modified = try? session.resourceValues(forKeys: [.contentModificationDateKey])
        let formatted = (savedMetadata?.savedAt ?? modified?.contentModificationDate)?
            .formatted(date: .abbreviated, time: .shortened)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Recover Unsaved Session?"
        if let formatted {
            alert.informativeText = "StageInsert quit unexpectedly. An autosaved session from \(formatted) is available."
        } else {
            alert.informativeText = "StageInsert quit unexpectedly. An autosaved session is available."
        }
        alert.addButton(withTitle: "Restore Session")
        alert.addButton(withTitle: "Discard").hasDestructiveAction = true
        let choice = alert.runModal()
        guard engine.sessionURL == nil, !engine.isDirty, !engine.showMode else { return }
        guard choice == .alertFirstButtonReturn else {
            clear()
            return
        }

        let recents = engine.recentSessionURLs
        restoring = true
        engine.openSession(from: session, confirmDirty: false)
        restoring = false
        guard engine.sessionURL == session else { return }
        engine.sessionURL = nil
        SessionStore.clearRecents()
        for url in recents.reversed() { SessionStore.recordRecent(url) }
        engine.recentSessionURLs = recents
        engine.markDirty()
    }

    private func autosaveIfNeeded(periodic: Bool = false) {
        guard let engine, engine.autosaveIntervalSeconds > 0,
              !engine.showMode, !engine.isLoadingSession, engine.loadingSlots.isEmpty, !writing else {
            return
        }
        let captureOpenEditors = periodic && !engine.openEditors.isEmpty
        if captureOpenEditors { engine.refreshPluginDirtyState() }
        if engine.chains.isEmpty {
            if !engine.isDirty && FileManager.default.fileExists(atPath: session.path) { clear() }
            return
        }
        guard engine.isDirty, captureOpenEditors || savedRevision != autosaveRevision else { return }
        let revision = autosaveRevision
        let generation = recoveryGeneration
        // Capture engine-owned plugin state on the main actor. Encode and write on the serial queue.
        let (snapshot, failedSlots) = engine.buildSessionSnapshot()
        guard failedSlots.isEmpty else {
            Self.log.error("Could not autosave session: failed to read plugin state for \(failedSlots.joined(separator: ", ")).")
            return
        }
        writing = true
        let info = Metadata(originalPath: engine.sessionURL?.path, savedAt: Date())
        let (directory, session, metadata) = (directory, session, metadata)
        writer.async { [weak self] in
            var saved = false
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                Self.remove(metadata)
                try SessionStore.write(snapshot, to: session)
                try JSONEncoder().encode(info).write(to: metadata, options: .atomic)
                saved = true
            } catch {
                Self.log.error("Could not autosave session: \(error.localizedDescription)")
            }
            DispatchQueue.main.async { [weak self, saved] in
                guard let self else { return }
                self.writing = false
                guard saved, generation == self.recoveryGeneration else { return }
                self.engine?.setLastAutosaveDate(info.savedAt)
                if revision == self.autosaveRevision { self.savedRevision = revision }
            }
        }
    }

    nonisolated private static func remove(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
        } catch {
            log.error("Could not clear recovery file: \(error.localizedDescription)")
        }
    }
}
