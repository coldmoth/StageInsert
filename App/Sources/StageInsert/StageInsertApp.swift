import AppKit
import SwiftUI

@main
struct StageInsertApp: App {
    @NSApplicationDelegateAdaptor(StageInsertDelegate.self) private var delegate

    @StateObject private var focus = RackFocus()
    @StateObject private var searchState = ChannelSearchState()
    @State private var showShortcutsReference = false
    @State private var searchJumpRequest: (id: Int32, nonce: Int)? = nil

    var body: some Scene {
        Window("StageInsert", id: "rack") {
            RackView(engine: delegate.engine, delegate: delegate, focus: focus, searchState: searchState,
                     showShortcutsReference: $showShortcutsReference, searchJumpRequest: searchJumpRequest,
                     jumpToChain: jumpToChain)
                .frame(minWidth: 960, minHeight: 620)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1240, height: 740)
        .commands { rackCommands }
        .windowResizability(.contentMinSize)

        Window("About StageInsert", id: "about") {
            AboutView().preferredColorScheme(.dark)
        }
        .windowResizability(.contentSize)
        .commandsRemoved()

        Settings {
            SettingsView(engine: delegate.engine, updater: delegate.updater)
                .preferredColorScheme(.dark)
        }
    }

    private var rackCommands: some Commands {
        RackCommands(focus: focus, engine: delegate.engine, updater: delegate.updater,
                     rackUndo: delegate.engine.rackUndo, searchState: searchState,
                     showShortcutsReference: $showShortcutsReference, onJumpToChain: jumpToChain)
    }

    private func jumpToChain(_ id: Int32) {
        searchJumpRequest = (id, (searchJumpRequest?.nonce ?? 0) &+ 1)
    }
}

@MainActor
final class StageInsertDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    let engine = EngineController()
    let updater = UpdateController()
    @Published private(set) var startupComplete = false
    private var pendingOpenURL: URL?
    private var requestedFileOpen = false
    private var openRack: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.activate(ignoringOtherApps: true)
        engine.start(openingSession: pendingOpenURL != nil)
        updater.engine = engine
        updater.start()
        DispatchQueue.main.async { [weak self] in self?.finishStartup() }
    }

    private func finishStartup() {
        let wasDirty = engine.isDirty
        if !requestedFileOpen { engine.autosave.offerRecovery() }
        // Recovery restores an untitled session and marks it dirty only after it loads.
        let recovered = !wasDirty && engine.isDirty
        if let url = pendingOpenURL {
            pendingOpenURL = nil
            engine.openSession(from: url, confirmDirty: recovered)
        }
        engine.showingProjectHub = !requestedFileOpen && !recovered && AppPreferences.showProjectHubOnStartup
        startupComplete = true
        if !engine.showingProjectHub { offerSetupAssistant() }
    }

    func registerRackOpener(_ action: @escaping () -> Void) {
        openRack = action
    }

    func offerSetupAssistant() {
        let defaults = UserDefaults.standard
        guard !engine.showingSetupAssistant,
              !defaults.bool(forKey: AppPreferenceKeys.hasCompletedSetupAssistant) else { return }
        guard !requestedFileOpen, engine.sessionURL == nil, !engine.hadCachedPluginsAtStartup,
              !engine.showMode, SessionStore.recentURLs().isEmpty else {
            defaults.set(true, forKey: AppPreferenceKeys.hasCompletedSetupAssistant)
            return
        }
        engine.showingSetupAssistant = true
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        if let url = urls.first(where: { $0.isFileURL && $0.pathExtension.lowercased() == "stageinsert" }) {
            _ = openFile(at: url)
        }
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        openFile(at: URL(fileURLWithPath: filename))
    }

    private func openFile(at url: URL) -> Bool {
        guard !engine.showMode else { return false }
        requestedFileOpen = true
        engine.showingSetupAssistant = false
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: AppPreferenceKeys.hasCompletedSetupAssistant) {
            defaults.set(true, forKey: AppPreferenceKeys.hasCompletedSetupAssistant)
        }
        if !startupComplete {
            pendingOpenURL = url
            return true
        }
        guard engine.openSession(from: url) else { return false }
        engine.showingProjectHub = false
        openRack?()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if updater.isInstalling && engine.showMode { return .terminateCancel }
        if engine.showMode && !confirmShowModeQuit() { return .terminateCancel }
        engine.refreshPluginDirtyState()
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
    @ObservedObject var delegate: StageInsertDelegate
    @Environment(\.openWindow) private var openWindow
    let focus: RackFocus
    @ObservedObject var searchState: ChannelSearchState
    @Binding var showShortcutsReference: Bool
    let searchJumpRequest: (id: Int32, nonce: Int)?
    let jumpToChain: (Int32) -> Void
    var prefs = RackPreferences()
    @State private var anchor: Int32?

    private var isModalSheetPresented: Bool {
        engine.showingSetupAssistant || engine.picking != nil || engine.showingPluginManager
            || engine.showingIOMatrix || showShortcutsReference
    }

    var body: some View {
        ZStack {
            Group {
                if !delegate.startupComplete {
                    Desk.canvas
                } else if engine.showingProjectHub {
                    ProjectHubView(engine: engine)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    rackContent
                }
            }
            .disabled(isModalSheetPresented)
            .allowsHitTesting(!isModalSheetPresented)
            .accessibilityHidden(isModalSheetPresented)

            if isModalSheetPresented {
                Color.black.opacity(0.58)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if !engine.showingSetupAssistant { dismissActiveModal() }
                    }
                    .accessibilityHidden(true)

                let shape = RoundedRectangle(cornerRadius: 6)
                activeModal
                    .background {
                        Desk.surface
                            .contentShape(Rectangle())
                            .onTapGesture {}
                    }
                    .clipShape(shape)
                    .contentShape(shape)
                    .overlay {
                        shape.strokeBorder(Desk.border, lineWidth: Desk.hairline)
                            .allowsHitTesting(false)
                    }
                    .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
                    .padding(24)
                    .onExitCommand(perform: dismissActiveModal)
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
        .background {
            RackWindowAttachment { window in
                focus.attach(to: window)
                syncWindowTitle()
            }
        }
        .onAppear {
            let open = openWindow
            delegate.registerRackOpener { open(id: "rack") }
        }
        .onChange(of: delegate.startupComplete && !engine.showingProjectHub, initial: true) { _, entered in
            if entered && !engine.hasEnteredRack { engine.hasEnteredRack = true }
        }
        .onChange(of: engine.showingProjectHub) { _, _ in syncWindowTitle() }
        .onChange(of: engine.sessionURL) { _, _ in syncWindowTitle() }
        .onChange(of: engine.isDirty) { _, _ in syncWindowTitle() }
        .onChange(of: engine.graphRevision) { _, _ in recomputeSearch() }
        .onChange(of: engine.chains.count) { _, _ in recomputeSearch() }
        .onChange(of: searchableNames) { _, _ in recomputeSearch() }
        .onChange(of: showShortcutsReference) { _, presented in
            if presented { focus.rack?.makeFirstResponder(nil) }
        }
        .foregroundStyle(Desk.text)
        .background(Desk.canvas)
        .onChange(of: isModalSheetPresented || engine.showingProjectHub, initial: true) { _, suppressEditors in
            engine.windows.setModalSheetPresented(suppressEditors)
            focus.update()
            DispatchQueue.main.async { focus.update() }
        }
        .onChange(of: prefs.previews) { _, enabled in
            if enabled {
                engine.previews.recheckScreenCapturePermission()
                engine.captureOpenPreviews()
            }
        }
        .onChange(of: prefs.enhanced) { _, enabled in
            guard enabled else { return }
            engine.previews.resetGPURecommendation()
            engine.previews.resetScreenCaptureDecline()
            if !CGPreflightScreenCaptureAccess() { engine.previews.requestScreenCapturePermission() }
            engine.captureOpenPreviews()
        }
        .engineAlert(engine, when: !isModalSheetPresented)
    }

    @ViewBuilder
    private var activeModal: some View {
        if engine.showingSetupAssistant {
            SetupAssistantView(engine: engine, onComplete: completeSetupAssistant)
        } else if showShortcutsReference {
            ShortcutsReferenceView(onClose: { showShortcutsReference = false })
        } else if let address = engine.picking {
            PluginPickerSheet(engine: engine, address: address, onDismiss: { engine.picking = nil })
                .id(address)
        } else if engine.showingPluginManager {
            PluginPickerSheet(engine: engine, address: nil, onDismiss: { engine.showingPluginManager = false })
        } else if engine.showingIOMatrix {
            IOMatrixView(engine: engine, onDismiss: { engine.showingIOMatrix = false })
        }
    }

    private func completeSetupAssistant() {
        UserDefaults.standard.set(true, forKey: AppPreferenceKeys.hasCompletedSetupAssistant)
        engine.showingSetupAssistant = false
    }

    private func dismissActiveModal() {
        if engine.showingSetupAssistant {
            completeSetupAssistant()
        } else if showShortcutsReference {
            showShortcutsReference = false
        } else if engine.picking != nil {
            engine.picking = nil
        } else if engine.showingPluginManager {
            engine.showingPluginManager = false
        } else {
            engine.showingIOMatrix = false
        }
    }

    private func recomputeSearch() {
        if searchState.isPresented { searchState.recompute(chains: engine.chains) }
    }

    private var searchableNames: [[String]] {
        guard searchState.isFilteringVisuals else { return [] }
        // Renames and missing plug-in edits can leave the graph revision unchanged.
        return engine.chains.map { chain in
            [chain.name] + chain.missingSlots.values.map(\.pluginName).sorted()
        }
    }

    private var rackContent: some View {
        VStack(spacing: 0) {
            TopBarView(engine: engine)
            if searchState.isPresented {
                ChannelSearchBar(search: searchState, chains: engine.chains, onJump: jumpToChain)
            }
            HStack(spacing: 0) {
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
                            if ids.count > old.count, let id = ids.last(where: { !old.contains($0) }) {
                                DispatchQueue.main.async { reader.scrollTo(id) }
                            }
                        }
                        .onChange(of: searchJumpRequest?.nonce) { _, _ in
                            guard let request = searchJumpRequest,
                                  engine.chains.contains(where: { $0.id == request.id }) else { return }
                            withAnimation(.easeInOut(duration: 0.2)) {
                                reader.scrollTo(request.id, anchor: .center)
                                engine.selectChains([request.id])
                            }
                        }
                    }
                }
                if prefs.showMasterMetersSidebar {
                    Rectangle().fill(Desk.border).frame(width: Desk.hairline)
                    MasterMetersSidebarView(engine: engine, onClose: { prefs.showMasterMetersSidebar = false })
                        .frame(width: 264)
                } else if prefs.showCueSidebar {
                    Rectangle().fill(Desk.border).frame(width: Desk.hairline)
                    SnapshotSidebarView(engine: engine, onClose: { prefs.showCueSidebar = false })
                        .frame(width: 264)
                }
            }
            StatusBarView(engine: engine)
        }
    }

    private func strips(viewport: CGSize) -> some View {
        let height = max(420, viewport.height - 20)
        let width = CGFloat(prefs.stripWidth)
        let occupiedWidth = CGFloat(engine.chains.count) * (width + 5) + (engine.showMode ? 0 : 136)
            + (engine.busChains.isEmpty ? 0 : 35)
        return ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 5) {
                stripChannels(engine.insertChains, height: height, width: width)
                if !engine.showMode {
                    AddChainCard(height: height, addChain: { engine.addChain() }, addBus: { engine.addBus() })
                }
                if !engine.busChains.isEmpty {
                    busDivider.frame(width: 30, height: height)
                    stripChannels(engine.busChains, height: height, width: width)
                }
            }
            .scrollTargetLayout()
            .padding(10)
            .frame(minWidth: viewport.width, alignment: .leading)
            .frame(height: viewport.height, alignment: .topLeading)
            .background {
                RackEmptyArea(focus: focus, occupied: CGRect(x: 10, y: 10, width: occupiedWidth, height: height),
                              clearSelection: engine.clearSelection) {
                    if !engine.showMode { engine.addChain() }
                }
            }
        }
        .scrollPosition(id: $anchor, anchor: .leading)
    }

    private func rows(viewport: CGSize) -> some View {
        let rowHeight = CGFloat(prefs.listRowHeight)
        return ScrollView {
            LazyVStack(spacing: 3) {
                rowChannels(engine.insertChains, viewport: viewport, height: rowHeight)
                if !engine.showMode {
                    AddChainCard(height: 44, width: nil, addChain: { engine.addChain() }, addBus: { engine.addBus() })
                }
                if !engine.busChains.isEmpty {
                    busDivider.frame(height: 24)
                    rowChannels(engine.busChains, viewport: viewport, height: rowHeight)
                }
            }.padding(8)
            .frame(minHeight: viewport.height, alignment: .top)
            .background {
                let occupiedHeight = CGFloat(engine.chains.count) * (rowHeight + 3) + (engine.showMode ? 0 : 44)
                    + (engine.busChains.isEmpty ? 0 : 27)
                RackEmptyArea(focus: focus, occupied: CGRect(x: 8, y: 8, width: viewport.width - 16, height: occupiedHeight),
                              clearSelection: engine.clearSelection) {
                    if !engine.showMode { engine.addChain() }
                }
            }
        }
    }

    private func stripChannels(_ chains: [Chain], height: CGFloat, width: CGFloat) -> some View {
        ForEach(Array(chains.enumerated()), id: \.element.id) { index, chain in
            ChainStripView(chain: chain, position: index + 1, engine: engine,
                           isSelected: engine.selectedChainIDs.contains(chain.id),
                           isSearchDimmed: searchState.isFilteringVisuals && !searchState.matchedIDs.contains(chain.id),
                           isActiveSearchMatch: searchState.activeMatchID == chain.id,
                           linkGroup: engine.linkGroup(for: chain.id), selectedCount: engine.selectedChainIDs.count,
                           loadingSlots: engine.loadingSlots.filter { $0.key.chain == chain.id },
                           inputs: engine.audio.input_channels, outputs: engine.audio.output_channels,
                           height: height, width: width)
                .id(chain.id)
        }
    }

    private func rowChannels(_ chains: [Chain], viewport: CGSize, height: CGFloat) -> some View {
        ForEach(Array(chains.enumerated()), id: \.element.id) { index, chain in
            ChainRowView(chain: chain, position: index + 1, engine: engine,
                         isSelected: engine.selectedChainIDs.contains(chain.id),
                         isSearchDimmed: searchState.isFilteringVisuals && !searchState.matchedIDs.contains(chain.id),
                         isActiveSearchMatch: searchState.activeMatchID == chain.id,
                         linkGroup: engine.linkGroup(for: chain.id), selectedCount: engine.selectedChainIDs.count,
                         loadingSlots: engine.loadingSlots.filter { $0.key.chain == chain.id },
                         inputs: engine.audio.input_channels, outputs: engine.audio.output_channels,
                         scrollInserts: viewport.width < 1226, rowHeight: height)
                .id(chain.id)
        }
    }

    private var busDivider: some View {
        Text("BUSES")
            .font(.system(size: 8, weight: .semibold))
            .foregroundStyle(Desk.secondary)
            .padding(.top, 6)
            .padding(.horizontal, 3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Desk.surface)
            .overlay(Rectangle().strokeBorder(Desk.border, lineWidth: Desk.hairline))
            .accessibilityAddTraits(.isHeader)
    }

    private func syncWindowTitle() {
        guard let window = focus.rack ?? NSApp.windows.first(where: { $0.identifier?.rawValue == "rack" }) else { return }
        window.isRestorable = false
        window.title = engine.showingProjectHub ? "StageInsert" : "StageInsert — \(engine.sessionTitle)"
        window.isDocumentEdited = engine.isDirty
    }
}

private struct RackWindowAttachment: NSViewRepresentable {
    let attach: (NSWindow) -> Void

    func makeNSView(context: Context) -> AttachmentView {
        let view = AttachmentView()
        view.attach = attach
        return view
    }

    func updateNSView(_ view: AttachmentView, context: Context) {
        view.attach = attach
    }

    final class AttachmentView: NSView {
        var attach: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window else { return }
                self.attach?(window)
            }
        }
    }
}

private struct AddChainCard: View {
    let height: CGFloat
    var width: CGFloat? = 136
    let addChain: () -> Void
    let addBus: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button("+ Chain", action: addChain)
                .accessibilityLabel("Add Chain")
            Button("+ Bus", action: addBus)
                .accessibilityLabel("Add Bus")
        }
        .buttonStyle(DeskButton())
        .fixedSize()
        .frame(maxWidth: .infinity)
        .frame(width: width, height: height)
        .overlay {
            Rectangle().inset(by: Desk.hairline / 2)
                .stroke(Desk.border, style: StrokeStyle(lineWidth: Desk.hairline, dash: [4, 3]))
                .allowsHitTesting(false)
        }
    }
}
