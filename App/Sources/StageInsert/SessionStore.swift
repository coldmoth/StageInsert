import AppKit
import CStageInsertEngine
import Foundation
import UniformTypeIdentifiers

struct StageInsertSession: Codable {
    let schemaVersion: Int
    let appVersion: String
    let globalBypass: Bool
    let audio: SessionAudio?
    let ui: SessionUI?
    let chains: [SessionChain]
    let linkedChainIndices: [Int]?
    let linkGroups: [SessionLinkGroup]?
    let pflOutputChannel: Int32?
    let pflTrimDB: Float?
    let snapshots: [GlobalSnapshot]?
    let activeSnapshotID: UUID?
}

struct SessionLinkGroup: Codable {
    let index: Int
    let chainIndices: [Int]
    let scope: LinkScope
}

struct SessionAudio: Codable, Equatable {
    let inputDevice: String
    let outputDevice: String
    let sampleRate: Double
    let bufferSize: Int32
}

struct SessionUI: Codable, Equatable {
    let layout: String
    let stripWidth: Double
    let listHeight: Double
    let showPreviews: Bool

    static var current: SessionUI {
        let defaults = UserDefaults.standard
        return SessionUI(
            layout: defaults.string(forKey: "rack.layout") ?? RackLayout.strips.rawValue,
            stripWidth: defaults.object(forKey: "rack.stripWidth") as? Double ?? 252.0,
            listHeight: defaults.object(forKey: "rack.listHeight") as? Double ?? 116.0,
            showPreviews: defaults.object(forKey: "rack.showPreviews") as? Bool ?? true
        )
    }

    func apply() {
        let defaults = UserDefaults.standard
        if let validLayout = RackLayout(rawValue: layout) {
            defaults.set(validLayout.rawValue, forKey: "rack.layout")
        }
        defaults.set(min(384.0, max(168.0, stripWidth)), forKey: "rack.stripWidth")
        defaults.set(min(184.0, max(84.0, listHeight)), forKey: "rack.listHeight")
        defaults.set(showPreviews, forKey: "rack.showPreviews")
    }
}

struct SessionChain: Codable {
    let name: String
    let stereo: Bool
    let input: Int32
    let output: Int32
    let trim: Float
    let mix: Float
    let inverted: Bool
    let bypassed: Bool
    let muted: Bool
    let colorIndex: Int
    let slots: [SessionSlot]
    let isBus: Bool?
    let outputBusIndex: Int?
    let pfl: Bool?
}

struct SessionSlot: Codable {
    let index: Int32
    let pluginIdentifier: String
    let pluginName: String
    let format: String
    let bypassed: Bool
    var deactivated: Bool = false
    let stateBase64: String?

    enum CodingKeys: String, CodingKey { case index, pluginIdentifier, pluginName, format, bypassed, deactivated, stateBase64 }
    init(index: Int32, pluginIdentifier: String, pluginName: String, format: String, bypassed: Bool, deactivated: Bool, stateBase64: String?) {
        self.index = index
        self.pluginIdentifier = pluginIdentifier
        self.pluginName = pluginName
        self.format = format
        self.bypassed = bypassed
        self.deactivated = deactivated
        self.stateBase64 = stateBase64
    }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        index = try container.decode(Int32.self, forKey: .index)
        pluginIdentifier = try container.decode(String.self, forKey: .pluginIdentifier)
        pluginName = try container.decode(String.self, forKey: .pluginName)
        format = try container.decode(String.self, forKey: .format)
        bypassed = try container.decode(Bool.self, forKey: .bypassed)
        deactivated = try container.decodeIfPresent(Bool.self, forKey: .deactivated) ?? false
        stateBase64 = try container.decodeIfPresent(String.self, forKey: .stateBase64)
    }
}

enum SessionError: LocalizedError {
    case unsupportedSchema(Int)
    case corruptFile(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedSchema(let version):
            return "Unsupported session file schema version \(version)."
        case .corruptFile(let detail):
            return "Could not read session file: \(detail)"
        }
    }
}

enum SessionStore {
    static let currentSchemaVersion = 1
    static let fileExtension = "stageinsert"
    static let fileType = UTType(filenameExtension: fileExtension) ?? .json
    private static let recentKey = "session.recentURLs"
    private static let maxRecents = 5

    static func encode(_ session: StageInsertSession) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(session)
    }

    static func decode(_ data: Data) throws -> StageInsertSession {
        let session: StageInsertSession
        do {
            session = try JSONDecoder().decode(StageInsertSession.self, from: data)
        } catch {
            throw SessionError.corruptFile(error.localizedDescription)
        }
        guard session.schemaVersion == currentSchemaVersion else {
            throw SessionError.unsupportedSchema(session.schemaVersion)
        }
        return session
    }

    static func write(_ session: StageInsertSession, to url: URL) throws {
        let data = try encode(session)
        try data.write(to: url, options: .atomic)
    }

    static func read(from url: URL) throws -> StageInsertSession {
        let data = try Data(contentsOf: url)
        return try decode(data)
    }

    static func recentURLs() -> [URL] {
        let paths = UserDefaults.standard.stringArray(forKey: recentKey) ?? []
        var seen = Set<String>()
        var result: [URL] = []
        for path in paths {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            if seen.insert(url.path).inserted {
                result.append(url)
            }
            if result.count >= maxRecents { break }
        }
        return result
    }

    @discardableResult
    static func recordRecent(_ url: URL) -> [URL] {
        let standardized = url.standardizedFileURL
        var urls = recentURLs().filter { $0.path != standardized.path }
        urls.insert(standardized, at: 0)
        if urls.count > maxRecents { urls = Array(urls.prefix(maxRecents)) }
        UserDefaults.standard.set(urls.map(\.path), forKey: recentKey)
        return urls
    }

    static func clearRecents() {
        UserDefaults.standard.removeObject(forKey: recentKey)
    }

    @MainActor
    static func runOpenPanel() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Open StageInsert Session"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [fileType, .json]
        return panel.runModal() == .OK ? panel.url : nil
    }

    @MainActor
    static func runSavePanel(suggestedName: String, directory: URL?) -> URL? {
        let panel = NSSavePanel()
        panel.title = "Save StageInsert Session"
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [fileType]
        panel.allowsOtherFileTypes = false
        let base = suggestedName.isEmpty ? "Untitled" : suggestedName
        panel.nameFieldStringValue = base.hasSuffix(".\(fileExtension)") ? base : "\(base).\(fileExtension)"
        if let directory { panel.directoryURL = directory }
        guard panel.runModal() == .OK, var url = panel.url else { return nil }
        if url.pathExtension.isEmpty { url.appendPathExtension(fileExtension) }
        return url
    }

    @MainActor
    static func confirmDiscardIfNeeded(sessionName: String, onSave: () -> Bool) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Save changes to \"\(sessionName)\"?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don't Save")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return onSave()
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }
}

extension EngineController {
    func addDefaultSessionChains() {
        addChain(named: "Insert 1")
        addChain(named: "Insert 2")
    }

    func buildSessionSnapshot() -> StageInsertSession {
        let appVersion = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        let audioSnapshot = SessionAudio(
            inputDevice: inputDevice,
            outputDevice: outputDevice,
            sampleRate: audio.sample_rate,
            bufferSize: audio.buffer_size
        )
        let sessionChains = chains.map { chain in
            let slots: [SessionSlot] = chain.slots.enumerated().compactMap { index, slot in
                guard let slot else { return nil }
                let stateData = readSlotState(chainId: chain.id, slotIndex: Int32(index))
                return SessionSlot(
                    index: Int32(index),
                    pluginIdentifier: slot.pluginIdentifier,
                    pluginName: slot.name,
                    format: slot.format,
                    bypassed: slot.bypassed,
                    deactivated: slot.deactivated,
                    stateBase64: stateData?.isEmpty == false ? stateData?.base64EncodedString() : nil
                )
            }
            return SessionChain(
                name: chain.name,
                stereo: chain.stereo,
                input: chain.input,
                output: chain.output,
                trim: chain.trim,
                mix: chain.mix,
                inverted: chain.inverted,
                bypassed: chain.bypassed,
                muted: chain.muted,
                colorIndex: chain.colorIndex,
                slots: slots,
                isBus: chain.isBus ? true : nil,
                outputBusIndex: chains.firstIndex { $0.isBus && $0.id == chain.outputBusID },
                pfl: chain.pfl ? true : nil
            )
        }
        return StageInsertSession(
            schemaVersion: SessionStore.currentSchemaVersion,
            appVersion: appVersion,
            globalBypass: bypassed,
            audio: audioSnapshot,
            ui: SessionUI.current,
            chains: sessionChains,
            linkedChainIndices: nil,
            linkGroups: linkGroups.map { group in
                SessionLinkGroup(index: group.index,
                                 chainIndices: chains.indices.filter { group.memberIDs.contains(chains[$0].id) },
                                 scope: group.scope)
            },
            pflOutputChannel: pflOutputChannel,
            pflTrimDB: pflTrimDB,
            snapshots: snapshots,
            activeSnapshotID: activeSnapshotID
        )
    }

    func newSession(confirmDirty: Bool = true) {
        guard handle != nil else { return }
        if confirmDirty && isDirty {
            guard SessionStore.confirmDiscardIfNeeded(sessionName: sessionTitle, onSave: { self.saveSession() }) else {
                return
            }
        }
        isLoadingSession = true
        defer { isLoadingSession = false }
        clearAllPFL()
        configurePFLBus(outputChannel: -1, trimDB: 0)
        snapshots = []
        activeSnapshotID = nil
        clearAllChainsForSession()
        setGlobalBypass(false)
        addDefaultSessionChains()
        sessionURL = nil
        isDirty = false
        savedSessionUI = .current
    }

    @discardableResult
    func saveSession() -> Bool {
        if let url = sessionURL {
            return saveSession(to: url)
        }
        return saveSessionAs()
    }

    @discardableResult
    func saveSessionAs() -> Bool {
        guard let url = SessionStore.runSavePanel(
            suggestedName: sessionTitle,
            directory: sessionURL?.deletingLastPathComponent()
        ) else {
            return false
        }
        return saveSession(to: url)
    }

    @discardableResult
    private func saveSession(to url: URL) -> Bool {
        let snapshot = buildSessionSnapshot()
        do {
            try SessionStore.write(snapshot, to: url)
            sessionURL = url
            isDirty = false
            savedSessionUI = snapshot.ui ?? .current
            recentSessionURLs = SessionStore.recordRecent(url)
            return true
        } catch {
            self.error = "Could not save session: \(error.localizedDescription)"
            return false
        }
    }

    func openSessionPanel() {
        if isDirty {
            guard SessionStore.confirmDiscardIfNeeded(sessionName: sessionTitle, onSave: { self.saveSession() }) else {
                return
            }
        }
        guard let url = SessionStore.runOpenPanel() else { return }
        openSession(from: url, confirmDirty: false)
    }

    func openSession(from url: URL, confirmDirty: Bool = true) {
        guard let handle else { return }
        if confirmDirty && isDirty {
            guard SessionStore.confirmDiscardIfNeeded(sessionName: sessionTitle, onSave: { self.saveSession() }) else {
                return
            }
        }

        let session: StageInsertSession
        do {
            session = try SessionStore.read(from: url)
        } catch {
            self.error = error.localizedDescription
            return
        }

        isLoadingSession = true
        defer { isLoadingSession = false }

        var warnings: [String] = []
        clearAllPFL()
        snapshots = []
        activeSnapshotID = nil
        clearAllChainsForSession()

        if let savedAudio = session.audio {
            refreshDevices()
            let alreadyActive = savedAudio.inputDevice == inputDevice
                && savedAudio.outputDevice == outputDevice
                && (savedAudio.sampleRate <= 0 || abs(savedAudio.sampleRate - audio.sample_rate) < 1)
                && (savedAudio.bufferSize <= 0 || savedAudio.bufferSize == audio.buffer_size)
            let inputMatches = savedAudio.inputDevice.isEmpty || devices.contains { $0.name == savedAudio.inputDevice && $0.inputs > 0 }
            let outputMatches = savedAudio.outputDevice.isEmpty || devices.contains { $0.name == savedAudio.outputDevice && $0.outputs > 0 }
            if alreadyActive {
                // Already running on the requested device/rate/buffer — avoid unnecessary CoreAudio restart.
            } else if inputMatches && outputMatches && (!savedAudio.inputDevice.isEmpty || !savedAudio.outputDevice.isEmpty) {
                let applied = selectDevice(
                    input: savedAudio.inputDevice,
                    output: savedAudio.outputDevice,
                    rate: max(0, savedAudio.sampleRate),
                    buffer: max(0, savedAudio.bufferSize)
                )
                if !applied {
                    self.error = nil
                    warnings.append("Audio device settings could not be applied; kept current device.")
                }
            } else if !savedAudio.inputDevice.isEmpty || !savedAudio.outputDevice.isEmpty {
                let desc = [savedAudio.inputDevice, savedAudio.outputDevice].filter { !$0.isEmpty }.joined(separator: " / ")
                warnings.append("Saved audio device unavailable (\(desc)); kept current device.")
            }
        }

        if let ui = session.ui {
            ui.apply()
            savedSessionUI = ui
        } else {
            savedSessionUI = .current
        }

        setGlobalBypass(session.globalBypass)
        if !configurePFLBus(outputChannel: session.pflOutputChannel ?? -1, trimDB: session.pflTrimDB ?? 0) {
            configurePFLBus(outputChannel: -1, trimDB: 0)
            warnings.append("Could not restore the Listen output settings.")
        }

        var restoredChainIDs: [Int: Int32] = [:]
        for (index, savedChain) in session.chains.enumerated() {
            let safeInput = max(-1, savedChain.input)
            let safeOutput = max(-1, savedChain.output)
            let isBus = savedChain.isBus == true
            let title = savedChain.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (isBus ? "Bus" : "Insert") : savedChain.name
            let restored = isBus
                ? addBus(name: title, stereo: savedChain.stereo, output: safeOutput)
                : addChain(named: title, stereo: savedChain.stereo, routing: (safeInput, safeOutput))
            guard let chain = restored else {
                warnings.append("Could not recreate channel \"\(title)\".")
                continue
            }
            let chainId = chain.id
            let clampedColor = Desk.channelColors.indices.contains(savedChain.colorIndex)
                ? savedChain.colorIndex
                : (abs(savedChain.colorIndex) % Desk.channelColors.count)
            chain.colorIndex = clampedColor

            let safeTrim = savedChain.trim.isFinite ? min(12, max(-24, savedChain.trim)) : 0
            let safeMix = savedChain.mix.isFinite ? min(1, max(0, savedChain.mix)) : 1
            let initialMuted = savedChain.outputBusIndex != nil ? true : savedChain.muted
            if si_engine_set_chain_params(handle, chainId, safeTrim, savedChain.inverted,
                                          initialMuted, savedChain.bypassed, safeMix) {
                chain.trim = safeTrim
                chain.mix = safeMix
                chain.inverted = savedChain.inverted
                chain.bypassed = savedChain.bypassed
                chain.muted = initialMuted
            }

            restoredChainIDs[index] = chain.id

            for savedSlot in savedChain.slots {
                guard savedSlot.index >= 0, savedSlot.index < Int32(SI_MAX_SLOTS_PER_CHAIN) else { continue }
                var errBuf = [CChar](repeating: 0, count: 512)
                let loadStatus = si_engine_load_plugin(handle, chainId, savedSlot.index,
                                                       savedSlot.pluginIdentifier, &errBuf, Int32(errBuf.count))
                guard loadStatus == 0 else {
                    warnings.append("\(title) [Slot \(savedSlot.index + 1)]: missing or failed plugin \"\(savedSlot.pluginName)\".")
                    continue
                }
                if let b64 = savedSlot.stateBase64, !b64.isEmpty {
                    if let stateData = Data(base64Encoded: b64) {
                        if let detail = restoreSlotState(stateData, chainId: chainId, slotIndex: savedSlot.index) {
                            warnings.append("\(title) [Slot \(savedSlot.index + 1)] \(savedSlot.pluginName): \(detail).")
                        }
                    } else {
                        warnings.append("\(title) [Slot \(savedSlot.index + 1)] \(savedSlot.pluginName): invalid saved state encoding.")
                    }
                }
                if savedSlot.deactivated {
                    _ = si_engine_set_slot_deactivated(handle, chainId, savedSlot.index, true)
                }
                if savedSlot.bypassed {
                    _ = si_engine_set_slot_bypass(handle, chainId, savedSlot.index, true)
                }
            }
            refreshSlots(chain)
        }

        let restoredChains = Dictionary(uniqueKeysWithValues: chains.map { ($0.id, $0) })
        for (index, savedChain) in session.chains.enumerated() {
            guard let busIndex = savedChain.outputBusIndex,
                  let chainID = restoredChainIDs[index], let chain = restoredChains[chainID],
                  !chain.isBus else { continue }
            guard let busID = restoredChainIDs[busIndex], restoredChains[busID]?.isBus == true,
                  setOutputBus(chain, busID: busID) else {
                warnings.append("Could not restore the bus route for \"\(chain.name)\" — muted for safety.")
                continue
            }
            if !savedChain.muted {
                if si_engine_set_chain_params(handle, chain.id, chain.trim, chain.inverted,
                                              false, chain.bypassed, chain.mix) {
                    chain.muted = false
                }
            }
        }

        for (index, savedChain) in session.chains.enumerated() where savedChain.pfl == true {
            guard let chainID = restoredChainIDs[index], let chain = restoredChains[chainID] else { continue }
            if si_engine_set_chain_pfl(handle, chainID, true) {
                chain.pfl = true
            } else {
                warnings.append("Could not restore PFL for \(chain.name).")
            }
        }
        snapshots = session.snapshots ?? []
        activeSnapshotID = snapshots.first { $0.id == session.activeSnapshotID }?.id

        let savedGroups = session.linkGroups ?? [
            SessionLinkGroup(index: 0, chainIndices: session.linkedChainIndices ?? [], scope: LinkScope())
        ]
        for group in savedGroups where linkGroups.indices.contains(group.index) {
            let members = Set(group.chainIndices.compactMap { restoredChainIDs[$0] })
            setLinkGroup(group.index, members: members, scope: group.scope, markSessionDirty: false)
        }
        nextColorIndex = max(chains.count, (chains.map(\.colorIndex).max() ?? -1) + 1)
        sessionURL = url
        isDirty = false
        recentSessionURLs = SessionStore.recordRecent(url)

        if !warnings.isEmpty {
            let shown = warnings.prefix(8).map { "• \($0)" }.joined(separator: "\n")
            let extra = warnings.count > 8 ? "\n• …and \(warnings.count - 8) more." : ""
            self.error = "Session loaded with warnings:\n\(shown)\(extra)"
        }
    }

    func clearRecentSessions() {
        SessionStore.clearRecents()
        recentSessionURLs = []
    }

    func restoreSlotState(_ state: Data, chainId: Int32, slotIndex: Int32) -> String? {
        guard let handle, state.count <= 64 * 1024 * 1024 else { return "invalid plugin state" }
        var stateError = [CChar](repeating: 0, count: 512)
        let restored = state.withUnsafeBytes { raw in
            si_engine_set_slot_state(handle, chainId, slotIndex,
                                     raw.baseAddress?.assumingMemoryBound(to: UInt8.self), Int32(raw.count),
                                     &stateError, Int32(stateError.count))
        }
        if restored { return nil }
        return stateError[0] == 0 ? "state restore failed" : String(cString: stateError)
    }

    func readSlotState(chainId: Int32, slotIndex: Int32) -> Data? {
        guard let handle else { return nil }
        var requiredSize: Int32 = 0
        _ = si_engine_get_slot_state(handle, chainId, slotIndex, nil, 0, &requiredSize)
        if requiredSize == 0 { return Data() }
        guard requiredSize > 0 else { return nil }
        for _ in 0..<2 {
            var buffer = Data(count: Int(requiredSize))
            let bufferSize = Int32(buffer.count)
            var writtenSize: Int32 = 0
            let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
                let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self)
                return si_engine_get_slot_state(handle, chainId, slotIndex, ptr, bufferSize, &writtenSize)
            }
            if ok {
                let count = max(0, min(buffer.count, Int(writtenSize)))
                return count == buffer.count ? buffer : buffer.prefix(count)
            }
            guard writtenSize > requiredSize else { return nil }
            requiredSize = writtenSize
        }
        return nil
    }
}
