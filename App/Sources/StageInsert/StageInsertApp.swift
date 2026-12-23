import AppKit
import SwiftUI

@main
struct StageInsertApp: App {
    @NSApplicationDelegateAdaptor(StageInsertDelegate.self) private var delegate

    @StateObject private var focus = RackFocus()

    var body: some Scene {
        Window("StageInsert", id: "rack") {
            RackView(engine: delegate.engine, focus: focus)
                .frame(minWidth: 960, minHeight: 620)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1120, height: 680)
        .commands { RackCommands(focus: focus, engine: delegate.engine) }
        .windowResizability(.contentMinSize)
    }
}

@MainActor
final class StageInsertDelegate: NSObject, NSApplicationDelegate {
    let engine = EngineController()
    private var pendingOpenURL: URL?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.activate(ignoringOtherApps: true)
        engine.start()
        if let url = pendingOpenURL {
            pendingOpenURL = nil
            engine.openSession(from: url, confirmDirty: false)
        }
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        let url = URL(fileURLWithPath: filename)
        if engine.handle == nil {
            pendingOpenURL = url
        } else {
            engine.openSession(from: url, confirmDirty: true)
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard engine.isDirty else { return .terminateNow }
        let ok = SessionStore.confirmDiscardIfNeeded(sessionName: engine.sessionTitle) {
            self.engine.saveSession()
        }
        return ok ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine.shutdown()
    }
}

private struct RackView: View {
    @ObservedObject var engine: EngineController
    let focus: RackFocus
    private var prefs = RackPreferences()
    @State private var anchor: Int32?

    private var isPluginSheetPresented: Bool { engine.picking != nil || engine.showingPluginManager }

    var body: some View {
        VStack(spacing: 0) {
            TopBarView(engine: engine)
            GeometryReader { proxy in
                ScrollViewReader { reader in
                    Group {
                        if prefs.layout == .strips {
                            strips(viewport: proxy.size)
                                .onChange(of: prefs.stripWidth) { _, _ in
                                    if let anchor { reader.scrollTo(anchor, anchor: .leading) }
                                }
                        } else {
                            rows(viewport: proxy.size)
                        }
                    }
                    .onChange(of: engine.chains.map(\.id)) { old, ids in
                        if ids.count > old.count, let id = ids.last {
                            DispatchQueue.main.async { reader.scrollTo(id) }
                        }
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            focus.update()
            syncWindowTitle()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in focus.update() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didUpdateNotification)) { _ in focus.update() }
        .onReceive(NotificationCenter.default.publisher(for: NSText.didBeginEditingNotification)) { _ in focus.update() }
        .onReceive(NotificationCenter.default.publisher(for: NSText.didEndEditingNotification)) { _ in
            DispatchQueue.main.async { focus.update() }
        }
        .onAppear { syncWindowTitle() }
        .onChange(of: engine.sessionURL) { _, _ in syncWindowTitle() }
        .onChange(of: engine.isDirty) { _, _ in syncWindowTitle() }
        .foregroundStyle(Desk.text)
        .background(Desk.canvas)
        .onChange(of: isPluginSheetPresented, initial: true) { _, presented in
            engine.windows.setModalSheetPresented(presented)
            focus.update()
            DispatchQueue.main.async { focus.update() }
        }
        .sheet(item: $engine.picking) { PluginPickerSheet(engine: engine, address: $0) }
        .sheet(isPresented: $engine.showingPluginManager) { PluginPickerSheet(engine: engine, address: nil) }
        .onChange(of: prefs.previews) { _, enabled in
            if enabled { engine.captureOpenPreviews() }
        }
        .engineAlert(engine, when: engine.picking == nil && !engine.showingPluginManager)
    }

    private func strips(viewport: CGSize) -> some View {
        let height = max(420, viewport.height - 20)
        let width = CGFloat(prefs.stripWidth)
        let occupiedWidth = CGFloat(engine.chains.count) * (width + 5) + 136
        return ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 5) {
                ForEach(Array(engine.chains.enumerated()), id: \.element.id) { index, chain in
                    ChainStripView(chain: chain, position: index + 1, engine: engine,
                                   isSelected: engine.selectedChainIDs.contains(chain.id),
                                   linkGroup: engine.linkGroup(for: chain.id), selectedCount: engine.selectedChainIDs.count,
                                   loadingSlots: engine.loadingSlots.filter { $0.key.chain == chain.id },
                                   inputs: engine.audio.input_channels,
                                   outputs: engine.audio.output_channels, height: height, width: width)
                        .id(chain.id)
                }
                AddChainCard(height: height) { engine.addChain() }
            }
            .scrollTargetLayout()
            .padding(10)
            .frame(minWidth: viewport.width, alignment: .leading)
            .frame(height: viewport.height, alignment: .topLeading)
            .background {
                RackEmptyArea(focus: focus, occupied: CGRect(x: 10, y: 10, width: occupiedWidth, height: height),
                              clearSelection: engine.clearSelection) {
                    engine.addChain()
                }
            }
        }
        .scrollPosition(id: $anchor, anchor: .leading)
    }

    private func rows(viewport: CGSize) -> some View {
        let rowHeight = CGFloat(prefs.listRowHeight)
        return ScrollView {
            LazyVStack(spacing: 3) {
                ForEach(Array(engine.chains.enumerated()), id: \.element.id) { index, chain in
                    ChainRowView(chain: chain, position: index + 1, engine: engine,
                                 isSelected: engine.selectedChainIDs.contains(chain.id),
                                 linkGroup: engine.linkGroup(for: chain.id), selectedCount: engine.selectedChainIDs.count,
                                 loadingSlots: engine.loadingSlots.filter { $0.key.chain == chain.id },
                                 inputs: engine.audio.input_channels,
                                 outputs: engine.audio.output_channels, scrollInserts: viewport.width < 1226,
                                 rowHeight: rowHeight)
                        .id(chain.id)
                }
                AddChainRow { engine.addChain() }
            }.padding(8)
            .frame(minHeight: viewport.height, alignment: .top)
            .background {
                let occupiedHeight = CGFloat(engine.chains.count) * (rowHeight + 3) + 44
                RackEmptyArea(focus: focus, occupied: CGRect(x: 8, y: 8, width: viewport.width - 16, height: occupiedHeight),
                              clearSelection: engine.clearSelection) {
                    engine.addChain()
                }
            }
        }
    }

    private func syncWindowTitle() {
        guard let window = focus.rack ?? NSApp.windows.first(where: { !($0 is NSPanel) }) else { return }
        window.title = "StageInsert — \(engine.sessionTitle)"
        window.isDocumentEdited = engine.isDirty
    }
}

private struct AddChainRow: View {
    let add: () -> Void

    var body: some View {
        AddChainCard(height: 44, width: nil, add: add)
    }
}

private struct AddChainCard: View {
    let height: CGFloat
    var width: CGFloat? = 136
    let add: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: add) {
            Label("Add Chain", systemImage: "plus")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(hovered ? Desk.text : Desk.secondary)
                .frame(maxWidth: width ?? .infinity)
                .frame(width: width, height: height)
                .background(hovered ? Desk.surface : Color.clear)
                .overlay {
                    Rectangle().inset(by: Desk.hairline / 2)
                        .stroke(hovered ? Desk.blue : Desk.border,
                                style: StrokeStyle(lineWidth: Desk.hairline, dash: [4, 3]))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
