import AppKit
import Foundation

struct BuiltInSessionTemplate: Identifiable, Hashable {
    let id: String
    let name: String
    let subtitle: String
    let build: () -> StageInsertSession

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct UserTemplateSummary: Identifiable, Hashable {
    var id: URL { url }
    let name: String
    let url: URL
}

enum SessionTemplateStore {
    static let builtInTemplates: [BuiltInSessionTemplate] = [8, 16, 32].map { count in
        BuiltInSessionTemplate(id: "mono-usb-\(count)", name: "\(count)ch Mono USB Inserts (1:1)",
                               subtitle: "\(count) mono channels with matching inputs and outputs") {
            document((0..<count).map { index in
                chain("Ch \(index + 1)", stereo: false, input: Int32(index), output: Int32(index), color: index)
            })
        }
    } + [
        BuiltInSessionTemplate(id: "stereo-fx-bus", name: "8ch Stereo FX & Bus Rack",
                               subtitle: "Six stereo inserts and two stereo buses") {
            let inserts = (0..<6).map { index in
                chain("FX \(index + 1)", stereo: true, input: Int32(index * 2), output: Int32(index * 2), color: index)
            }
            return document(inserts + [
                chain("FX Bus", stereo: true, input: -1, output: -1, color: 6, isBus: true),
                chain("Main Bus", stereo: true, input: -1, output: -1, color: 7, isBus: true)
            ])
        }
    ]

    private static func chain(_ name: String, stereo: Bool, input: Int32, output: Int32,
                              color: Int, isBus: Bool = false) -> SessionChain {
        SessionChain(name: name, stereo: stereo, input: input, output: output, trim: 0, mix: 1,
                     inverted: false, bypassed: false, muted: false, colorIndex: color % 10, slots: [],
                     isBus: isBus ? true : nil, outputBusIndex: nil, pfl: nil, persistentID: UUID())
    }

    private static func document(_ chains: [SessionChain]) -> StageInsertSession {
        StageInsertSession(schemaVersion: SessionStore.currentSchemaVersion,
                           appVersion: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1",
                           globalBypass: false, audio: nil, ui: nil, chains: chains, linkedChainIndices: nil,
                           linkGroups: nil, pflOutputChannel: nil, pflTrimDB: nil, snapshots: nil, activeSnapshotID: nil)
    }

    static func templatesDirectory() -> URL { RackLibraryFiles.directory("Templates") }

    static func listUserTemplates() -> [UserTemplateSummary] {
        RackLibraryFiles.list(in: templatesDirectory(), extension: SessionStore.fileExtension).compactMap { url in
            guard (try? loadTemplate(from: url)) != nil else { return nil }
            return UserTemplateSummary(name: url.deletingPathExtension().lastPathComponent, url: url)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func saveTemplate(_ session: StageInsertSession, named name: String, overwrite: Bool = false) throws -> URL {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw SessionError.corruptFile("Enter a template name.") }
        let url = templatesDirectory().appendingPathComponent(ChannelPresetStore.sanitizedFilename(for: title))
            .appendingPathExtension(SessionStore.fileExtension)
        try RackLibraryFiles.write(SessionStore.encode(withoutAudio(session)), to: url, overwrite: overwrite)
        return url
    }

    static func loadTemplate(from url: URL) throws -> StageInsertSession {
        withoutAudio(try SessionStore.read(from: url))
    }

    @MainActor static func revealInFinder() { NSWorkspace.shared.open(templatesDirectory()) }

    private static func withoutAudio(_ session: StageInsertSession) -> StageInsertSession {
        StageInsertSession(schemaVersion: session.schemaVersion, appVersion: session.appVersion,
                           globalBypass: session.globalBypass, audio: nil, ui: session.ui, chains: session.chains,
                           linkedChainIndices: session.linkedChainIndices, linkGroups: session.linkGroups,
                           pflOutputChannel: session.pflOutputChannel, pflTrimDB: session.pflTrimDB,
                           snapshots: session.snapshots, activeSnapshotID: session.activeSnapshotID)
    }
}
