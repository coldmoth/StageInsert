import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
func confirmReplacement(_ message: String, action: String = "Replace") -> Bool {
    let alert = NSAlert()
    alert.messageText = message
    let confirmButton = alert.addButton(withTitle: action)
    confirmButton.hasDestructiveAction = true
    confirmButton.keyEquivalent = "\r"
    alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
    return alert.runModal() == .alertFirstButtonReturn
}

@MainActor
func saveNamedRackItem(title: String, defaultName: String, kind: String,
                       save: (String, Bool) -> Result<URL, Error>) -> Bool {
    let alert = NSAlert()
    alert.messageText = title
    let field = NSTextField(string: defaultName)
    field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
    field.setAccessibilityLabel("Name")
    alert.accessoryView = field
    alert.addButton(withTitle: "Save")
    alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
    alert.window.initialFirstResponder = field
    guard alert.runModal() == .alertFirstButtonReturn else { return false }

    let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    var result = save(name, false)
    if case .failure(let error) = result,
       (error as NSError).domain == NSCocoaErrorDomain,
       (error as NSError).code == NSFileWriteFileExistsError {
        guard confirmReplacement("Replace \(kind) \"\(name)\"?") else { return false }
        result = save(name, true)
    }

    if case .failure(let error) = result {
        showRackFileError("Could Not Save \(kind)", error: error)
        return false
    }
    return true
}

@MainActor
func showRackFileError(_ title: String, error: Error) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = title
    alert.informativeText = error.localizedDescription
    alert.addButton(withTitle: "OK")
    alert.runModal()
}

@MainActor
private final class StripPresetMenuLibrary: ObservableObject {
    static let shared = StripPresetMenuLibrary()
    @Published private(set) var presets = ChannelPresetStore.listPresets()

    func reload() { presets = ChannelPresetStore.listPresets() }
}

private enum ChainInsertsDragState {
    @MainActor static var isDragging = false
}

private struct ChainInsertsDragPayload: Codable {
    let sessionUUID: UUID
    let sourceChainID: Int32
    let graphRevision: UInt64
}

/// Studio One-style `INSERTS` header bar: drag onto another channel to copy all inserts,
/// or click the corner triangle `▾` for channel actions.
struct ChainInsertsHeader: View {
    @ObservedObject var chain: Chain
    let engine: EngineController
    @Binding var renameRequest: Int
    @Binding var isDropTarget: Bool
    var showsBypass = true

    private var occupiedCount: Int { chain.slots.compactMap { $0 }.count + chain.missingSlots.count }

    var body: some View {
        HStack(spacing: 0) {
            if showsBypass {
                ChainInsertsPowerButton(chain: chain, engine: engine)
            }
            HStack(spacing: 4) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(occupiedCount > 0 ? Desk.secondary : Desk.muted)
                Text(occupiedCount > 0 ? "INSERTS · \(occupiedCount)" : "INSERTS")
                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                    .foregroundStyle(occupiedCount > 0 ? Desk.text : Desk.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, 6)
            .frame(height: showsBypass ? 24 : 20)
            .overlay {
                ChainInsertsDragSurface(chain: chain, engine: engine, isDropTarget: $isDropTarget)
                    .help(occupiedCount > 0
                          ? "Drag onto another channel to copy all inserts"
                          : "Drop another channel's INSERTS header here to copy plugins")
            }
            ChainActionsMenu(chain: chain, engine: engine, renameRequest: $renameRequest)
        }
        .background(isDropTarget ? Desk.blue.opacity(0.22) : Desk.control,
                    in: RoundedRectangle(cornerRadius: Desk.Radius.control))
    }
}

struct ChainInsertsPowerButton: View {
    @ObservedObject var chain: Chain
    let engine: EngineController
    @State private var hovered = false

    private var title: String { chain.bypassed ? "Enable Inserts Chain (Bypassed)" : "Bypass Inserts Chain" }

    var body: some View {
        Button {
            engine.setParams(chain, bypassed: !chain.bypassed)
        } label: {
            Image(systemName: "power")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(chain.bypassed ? Desk.canvas : Desk.text)
                .frame(width: 24, height: 24)
                .background(chain.bypassed ? Desk.amber : hovered ? Desk.active : Desk.control,
                            in: RoundedRectangle(cornerRadius: Desk.Radius.control))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(title)
        .help(title)
    }
}

struct ChainInsertsDropOverlay: NSViewRepresentable {
    let chain: Chain
    let engine: EngineController
    @Binding var isDropTarget: Bool

    func makeNSView(context: Context) -> DropReceiver { DropReceiver(self) }
    func updateNSView(_ view: DropReceiver, context: Context) { view.owner = self }

    final class DropReceiver: NSView {
        static let pasteboardType = NSPasteboard.PasteboardType("org.stageinsert.chain-inserts")
        var owner: ChainInsertsDropOverlay

        init(_ owner: ChainInsertsDropOverlay) {
            self.owner = owner
            super.init(frame: .zero)
            registerForDraggedTypes([Self.pasteboardType])
        }
        required init?(coder: NSCoder) { nil }

        // Pass all normal mouse events through; intercept only while an INSERTS header is being dragged.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard !owner.engine.showMode, ChainInsertsDragState.isDragging else { return nil }
            return super.hitTest(point)
        }

        private func resolveSource(_ sender: NSDraggingInfo) -> Chain? {
            guard !owner.engine.showMode, let data = sender.draggingPasteboard.data(forType: Self.pasteboardType),
                  let payload = try? JSONDecoder().decode(ChainInsertsDragPayload.self, from: data),
                  payload.sessionUUID == owner.engine.sessionUUID,
                  payload.graphRevision == owner.engine.graphRevision,
                  payload.sourceChainID != owner.chain.id,
                  let source = owner.engine.chains.first(where: { $0.id == payload.sourceChainID }),
                  source.slots.contains(where: { $0 != nil }) || !source.missingSlots.isEmpty
            else { return nil }
            return source
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            let valid = resolveSource(sender) != nil
            if owner.isDropTarget != valid { owner.isDropTarget = valid }
            return valid ? .copy : []
        }

        override func draggingExited(_ sender: NSDraggingInfo?) {
            if owner.isDropTarget { owner.isDropTarget = false }
        }

        override func draggingEnded(_ sender: NSDraggingInfo) {
            if owner.isDropTarget { owner.isDropTarget = false }
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            owner.isDropTarget = false
            guard let source = resolveSource(sender) else { return false }
            let target = owner.chain
            let engine = owner.engine
            let revision = engine.graphRevision
            let existingCount = target.slots.compactMap { $0 }.count + target.missingSlots.count
            if existingCount == 0 {
                return engine.copyChainSlots(from: source, to: target, replaceExisting: false)
            }
            DispatchQueue.main.async {
                guard !engine.showMode, engine.graphRevision == revision,
                      confirmReplacement("Replace \(existingCount) plugins on \"\(target.name)\" with inserts from \"\(source.name)\"?"),
                      engine.graphRevision == revision else { return }
                engine.copyChainSlots(from: source, to: target, replaceExisting: true)
            }
            return true
        }
    }
}

private struct ChainInsertsDragSurface: NSViewRepresentable {
    let chain: Chain
    let engine: EngineController
    @Binding var isDropTarget: Bool

    func makeNSView(context: Context) -> DragSurface { DragSurface(self) }
    func updateNSView(_ view: DragSurface, context: Context) { view.owner = self }

    final class DragSurface: NSView, NSDraggingSource {
        private static let type = ChainInsertsDropOverlay.DropReceiver.pasteboardType
        var owner: ChainInsertsDragSurface
        private var startEvent: NSEvent?

        init(_ owner: ChainInsertsDragSurface) {
            self.owner = owner
            super.init(frame: .zero)
            registerForDraggedTypes([Self.type])
        }
        required init?(coder: NSCoder) { nil }

        override func resetCursorRects() {
            if owner.chain.slots.contains(where: { $0 != nil }) || !owner.chain.missingSlots.isEmpty {
                addCursorRect(bounds, cursor: .openHand)
            }
        }

        override func mouseDown(with event: NSEvent) {
            startEvent = event
        }

        override func mouseUp(with event: NSEvent) {
            startEvent = nil
        }

        override func mouseDragged(with event: NSEvent) {
            guard !owner.engine.showMode, let start = startEvent else { return }
            let count = owner.chain.slots.compactMap { $0 }.count + owner.chain.missingSlots.count
            guard count > 0 else { return }
            let p = start.locationInWindow, q = event.locationInWindow
            guard hypot(p.x - q.x, p.y - q.y) >= 4 else { return }
            startEvent = nil

            let payload = ChainInsertsDragPayload(
                sessionUUID: owner.engine.sessionUUID,
                sourceChainID: owner.chain.id,
                graphRevision: owner.engine.graphRevision
            )
            let item = NSPasteboardItem()
            guard let data = try? JSONEncoder().encode(payload), item.setData(data, forType: Self.type) else { return }
            let drag = NSDraggingItem(pasteboardWriter: item)

            let badgeText = "\(owner.chain.name) · \(count) inserts"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let textSize = (badgeText as NSString).size(withAttributes: attrs)
            let size = NSSize(width: min(200, textSize.width + 16), height: 24)
            let image = NSImage(size: size)
            image.lockFocus()
            NSColor(calibratedRed: 0.12, green: 0.14, blue: 0.17, alpha: 0.95).setFill()
            NSRect(origin: .zero, size: size).fill()
            NSColor(calibratedRed: 0.29, green: 0.62, blue: 1.0, alpha: 1.0).setStroke()
            let borderPath = NSBezierPath(rect: NSRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5))
            borderPath.stroke()
            (badgeText as NSString).draw(at: NSPoint(x: 8, y: (size.height - textSize.height) / 2), withAttributes: attrs)
            image.unlockFocus()

            let local = convert(q, from: nil)
            drag.setDraggingFrame(NSRect(x: local.x + 6, y: local.y - size.height / 2, width: size.width, height: size.height),
                                  contents: image)
            ChainInsertsDragState.isDragging = true
            beginDraggingSession(with: [drag], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? .copy : []
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            ChainInsertsDragState.isDragging = false
        }

        private func resolveSource(_ sender: NSDraggingInfo) -> Chain? {
            guard !owner.engine.showMode, let data = sender.draggingPasteboard.data(forType: Self.type),
                  let payload = try? JSONDecoder().decode(ChainInsertsDragPayload.self, from: data),
                  payload.sessionUUID == owner.engine.sessionUUID,
                  payload.graphRevision == owner.engine.graphRevision,
                  payload.sourceChainID != owner.chain.id,
                  let source = owner.engine.chains.first(where: { $0.id == payload.sourceChainID }),
                  source.slots.contains(where: { $0 != nil }) || !source.missingSlots.isEmpty
            else { return nil }
            return source
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            let valid = resolveSource(sender) != nil
            if owner.isDropTarget != valid { owner.isDropTarget = valid }
            return valid ? .copy : []
        }

        override func draggingExited(_ sender: NSDraggingInfo?) {
            if owner.isDropTarget { owner.isDropTarget = false }
        }

        override func draggingEnded(_ sender: NSDraggingInfo) {
            if owner.isDropTarget { owner.isDropTarget = false }
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            owner.isDropTarget = false
            guard let source = resolveSource(sender) else { return false }
            let target = owner.chain
            let engine = owner.engine
            let revision = engine.graphRevision
            let existingCount = target.slots.compactMap { $0 }.count + target.missingSlots.count
            if existingCount == 0 {
                return engine.copyChainSlots(from: source, to: target, replaceExisting: false)
            }
            DispatchQueue.main.async {
                guard !engine.showMode, engine.graphRevision == revision,
                      confirmReplacement("Replace \(existingCount) plugins on \"\(target.name)\" with inserts from \"\(source.name)\"?"),
                      engine.graphRevision == revision else { return }
                engine.copyChainSlots(from: source, to: target, replaceExisting: true)
            }
            return true
        }
    }
}

struct ChainActionsMenu: View {
    @ObservedObject var chain: Chain
    let engine: EngineController
    @Binding var renameRequest: Int
    @State private var hovered = false
    @ObservedObject private var presetLibrary = StripPresetMenuLibrary.shared

    var body: some View {
        let hasPlugins = chain.slots.contains { $0 != nil } || !chain.missingSlots.isEmpty
        Menu {
            Button("Rename…") { renameRequest += 1 }
            Divider()
            Button("Duplicate Channel") { engine.duplicateChain(chain) }.disabled(engine.showMode)
            Button("Clear Inserts…") {
                if !engine.showMode, confirmReplacement("Remove all plugins from \"\(chain.name)\"?", action: "Clear") {
                    engine.clearSlots(in: chain)
                }
            }.disabled(engine.showMode || !hasPlugins)
            Section("Preset") {
                Button("Save Strip Preset…", action: savePreset)
                Menu("Load Strip Preset") {
                    ForEach(presetLibrary.presets) { preset in
                        Button(preset.name) { applyPreset(from: preset.url, revision: engine.graphRevision) }
                    }
                    if !presetLibrary.presets.isEmpty { Divider() }
                    Button("Load Preset File…", action: openPreset)
                    Divider()
                    Button("Reveal Presets Folder") { ChannelPresetStore.revealInFinder() }
                }
                .disabled(engine.showMode)
            }
            Divider()
            Button("Delete Channel…", role: .destructive) {
                deleteChannel(chain, engine: engine)
            }.disabled(engine.showMode)
        } label: {
            Image(systemName: "arrowtriangle.down.fill")
                .font(.system(size: 7))
                .foregroundStyle(Desk.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 20, height: 20)
        .background(hovered ? Desk.active : Color.clear, in: RoundedRectangle(cornerRadius: Desk.Radius.control))
        .onHover { hovered = $0 }
        .help("Channel actions")
    }

    private func savePreset() {
        if saveNamedRackItem(title: "Save Strip Preset", defaultName: chain.name, kind: "Strip Preset",
                             save: { engine.saveChannelPreset(from: chain, named: $0, overwrite: $1) }) {
            presetLibrary.reload()
        }
    }

    private func openPreset() {
        guard !engine.showMode else { return }
        let revision = engine.graphRevision
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: ChannelPresetStore.fileExtension) ?? .data]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              url.pathExtension.lowercased() == ChannelPresetStore.fileExtension else { return }
        applyPreset(from: url, revision: revision)
    }

    private func applyPreset(from url: URL, revision: UInt64) {
        func canApply() -> Bool {
            !engine.showMode && engine.graphRevision == revision && engine.chains.contains { $0 === chain }
        }
        guard canApply() else { return }
        let missingSlots = chain.missingSlots
        if chain.slots.contains(where: { $0 != nil }) || !missingSlots.isEmpty {
            guard confirmReplacement("Replace Inserts on \"\(chain.name)\"?") else { return }
        }
        guard canApply(), chain.missingSlots == missingSlots else {
            engine.statusMessage = "The rack changed. Choose the strip preset again."
            return
        }
        engine.applyChannelPreset(from: url, to: chain)
    }
}

struct ChannelDeleteButton: View {
    let chain: Chain
    let engine: EngineController

    var body: some View {
        DeskRemoveButton(size: 24, title: "Delete channel") {
            deleteChannel(chain, engine: engine)
        }
    }
}

@MainActor
func deleteChannel(_ chain: Chain, engine: EngineController) {
    guard !engine.showMode else { return }
    let revision = engine.graphRevision
    if AppPreferences.confirmOnDelete,
       chain.slots.contains(where: { $0 != nil }) || !chain.missingSlots.isEmpty {
        guard confirmReplacement("Delete channel \"\(chain.name)\" and its plugins?", action: "Delete") else { return }
    }
    guard !engine.showMode, engine.graphRevision == revision else { return }
    engine.remove(chain)
}

@MainActor
func deleteSelectedChannels(engine: EngineController) {
    guard !engine.showMode else { return }
    let targets = engine.selectedChainsOrdered
    guard let first = targets.first else { return }
    let revision = engine.graphRevision
    if AppPreferences.confirmOnDelete,
       targets.contains(where: { $0.slots.contains { $0 != nil } || !$0.missingSlots.isEmpty }) {
        let message = targets.count == 1
            ? "Delete channel \"\(first.name)\" and its plugins?"
            : "Delete \(targets.count) channels and their plugins?"
        guard confirmReplacement(message, action: "Delete") else { return }
    }
    guard !engine.showMode, engine.graphRevision == revision else { return }
    for chain in targets { engine.remove(chain) }
}
