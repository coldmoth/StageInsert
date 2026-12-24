import AppKit
import Foundation

struct ChannelStripPreset: Codable {
    let schemaVersion: Int
    let name: String
    let createdAt: Date
    let sourceStereo: Bool
    let trim: Float
    let mix: Float
    let inverted: Bool
    let slots: [SessionSlot]

    init(schemaVersion: Int = 1, name: String, createdAt: Date = Date(), sourceStereo: Bool,
         trim: Float, mix: Float, inverted: Bool, slots: [SessionSlot]) {
        self.schemaVersion = schemaVersion
        self.name = name
        self.createdAt = createdAt
        self.sourceStereo = sourceStereo
        self.trim = trim
        self.mix = mix
        self.inverted = inverted
        self.slots = slots
    }
}

struct ChannelPresetSummary: Identifiable, Hashable {
    var id: URL { url }
    let name: String
    let url: URL
    let sourceStereo: Bool
    let slotCount: Int
}

enum RackLibraryFiles {
    static func directory(_ name: String) -> URL {
        let override = ProcessInfo.processInfo.environment["STAGEINSERT_DATA_DIR"]
        let root = override.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL.applicationSupportDirectory.appendingPathComponent("StageInsert", isDirectory: true)
        let url = root.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func list(in directory: URL, extension fileExtension: String) -> [URL] {
        let files = try? FileManager.default.contentsOfDirectory(at: directory,
                                                                includingPropertiesForKeys: [.isRegularFileKey],
                                                                options: .skipsHiddenFiles)
        return (files ?? []).filter {
            $0.pathExtension.lowercased() == fileExtension
                && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    static func write(_ data: Data, to url: URL, overwrite: Bool) throws {
        if overwrite {
            try data.write(to: url, options: .atomic)
            return
        }
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try data.write(to: temporary, options: .withoutOverwriting)
        try FileManager.default.linkItem(at: temporary, to: url)
    }
}

enum ChannelPresetStore {
    static let fileExtension = "stagechain"

    static func presetsDirectory() -> URL { RackLibraryFiles.directory("Presets") }

    static func listPresets() -> [ChannelPresetSummary] {
        RackLibraryFiles.list(in: presetsDirectory(), extension: fileExtension).compactMap { url in
            guard let preset = try? load(from: url) else { return nil }
            return ChannelPresetSummary(name: preset.name, url: url, sourceStereo: preset.sourceStereo,
                                        slotCount: preset.slots.count)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func sanitizedFilename(for name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        let base = name.components(separatedBy: forbidden).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var filename = ""
        for character in base {
            guard filename.utf8.count + String(character).utf8.count <= 200 else { break }
            filename.append(character)
        }
        return filename.isEmpty ? "Untitled" : filename
    }

    static func save(_ preset: ChannelStripPreset, to url: URL) throws {
        try save(preset, to: url, overwrite: true)
    }

    static func save(_ preset: ChannelStripPreset, to url: URL, overwrite: Bool) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try RackLibraryFiles.write(encoder.encode(preset), to: url, overwrite: overwrite)
    }

    static func load(from url: URL) throws -> ChannelStripPreset {
        let preset = try JSONDecoder().decode(ChannelStripPreset.self, from: Data(contentsOf: url))
        guard preset.schemaVersion == 1 else { throw SessionError.unsupportedSchema(preset.schemaVersion) }
        return preset
    }

    static func delete(at url: URL) throws { try FileManager.default.removeItem(at: url) }

    @MainActor static func revealInFinder() { NSWorkspace.shared.open(presetsDirectory()) }
}

extension EngineController {
    func saveChannelPreset(from chain: Chain, named name: String, overwrite: Bool = false) -> Result<URL, Error> {
        Result {
            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw SessionError.corruptFile("Enter a preset name.") }
            let slots = try chain.slots.indices.compactMap { index -> SessionSlot? in
                guard let slot = chain.slots[index] else { return chain.missingSlots[index] }
                let state = try readSlotStateResult(chainId: chain.id, slotIndex: Int32(index)).get()
                return SessionSlot(index: Int32(index), pluginIdentifier: slot.pluginIdentifier, pluginName: slot.name,
                                   format: slot.format, bypassed: slot.bypassed, deactivated: slot.deactivated,
                                   stateBase64: state.base64EncodedString())
            }
            let preset = ChannelStripPreset(schemaVersion: 1, name: title, createdAt: Date(), sourceStereo: chain.stereo,
                                           trim: chain.trim, mix: chain.mix, inverted: chain.inverted, slots: slots)
            let url = ChannelPresetStore.presetsDirectory()
                .appendingPathComponent(ChannelPresetStore.sanitizedFilename(for: title))
                .appendingPathExtension(ChannelPresetStore.fileExtension)
            try ChannelPresetStore.save(preset, to: url, overwrite: overwrite)
            return url
        }
    }

    @discardableResult
    func applyChannelPreset(_ preset: ChannelStripPreset, to chain: Chain) -> Bool {
        guard !showMode, !isSessionLoading, handle != nil, self.chain(forPersistentID: chain.persistentID) === chain else {
            return false
        }
        guard !loadingSlots.keys.contains(where: { $0.chain == chain.id }) else {
            statusMessage = "Wait for plugin load to finish before applying a preset."
            return false
        }
        guard preset.schemaVersion == 1, preset.trim.isFinite, preset.mix.isFinite,
              preset.slots.allSatisfy({ chain.slots.indices.contains(Int($0.index)) }),
              Set(preset.slots.map(\.index)).count == preset.slots.count else {
            statusMessage = "The channel preset contains invalid settings."
            return false
        }

        let before = slotUndoSnapshot([chain])
        statusMessage = nil
        if let before, !allowRackDestruction(before.values, actionDescription: "Apply Channel Preset") { return false }
        let mixer = [chain.persistentID: ChainMixerSnapshot(chain)]
        var warnings: [String] = []
        let applied = rackUndo.withoutRecording {
            clearSlots(in: chain)
            guard chain.slots.allSatisfy({ $0 == nil }) else { return false }
            let trim = min(12, max(-24, preset.trim))
            let mix = min(1, max(0, preset.mix))
            setParams(chain, trim: trim, mix: mix, inverted: preset.inverted, propagateLink: false)
            guard chain.trim == trim, chain.mix == mix, chain.inverted == preset.inverted else { return false }
            for slot in preset.slots {
                let missing = !plugins.contains { $0.id == slot.pluginIdentifier }
                if missing { warnings.append("“\(slot.pluginName)” is missing from the plugin catalog.") }
                let snapshot = RackSlotSnapshot(slot: slot, wasMissing: missing)
                guard restoreRackSlot(snapshot, at: PersistentSlotAddress(chain, slot.index), warnings: &warnings)
                else { return false }
            }
            return true
        }
        recordSlotUndo("Apply Preset \"\(preset.name)\"", before: before, mixer: mixer)
        reportRackWarnings(warnings)
        if applied { markDirty() }
        else { reportRackWarnings(["The preset could only be partially applied."]) }
        return applied
    }

    @discardableResult
    func applyChannelPreset(from url: URL, to chain: Chain) -> Bool {
        do {
            return applyChannelPreset(try ChannelPresetStore.load(from: url), to: chain)
        } catch {
            statusMessage = "Could not read the channel preset: \(error.localizedDescription)"
            return false
        }
    }
}
