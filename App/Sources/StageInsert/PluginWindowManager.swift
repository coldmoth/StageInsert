import AppKit
import CStageInsertEngine
import SwiftUI

@MainActor
final class PluginWindowManager: NSObject, NSWindowDelegate {
    private enum ResizeState { case idle, applyingWindowSize, applyingEditorSize, closing }

    @MainActor
    private final class Editor {
        var state = ResizeState.idle
        var address: SlotAddress
        var closeFailsafe: DispatchWorkItem?
        var pendingClose = false
        var pinned = false
        var hiddenForSheet = false
        var edges: Edge.Set = []

        init(_ address: SlotAddress, _ panel: NSPanel, _ host: NSView, _ bar: NSHostingView<PluginEditorBar>) {
            self.address = address
            self.panel = panel
            self.host = host
            self.bar = bar
        }

        var isCapturable: Bool {
            !hiddenForSheet && panel.isVisible && host.bounds.width > 0 && host.bounds.height > 0 && !host.subviews.isEmpty
        }

        let panel: NSPanel
        let host: NSView
        let bar: NSHostingView<PluginEditorBar>
    }

    private unowned let engine: EngineController
    private var editors: [UInt64: Editor] = [:]
    private weak var rackWindow: NSWindow?
    private var modalSheetPresented = false
    private let barHeight: CGFloat = 28

    init(engine: EngineController) {
        self.engine = engine
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(willHidePanels),
            name: NSApplication.willHideNotification, object: nil)
    }

    @objc private func willHidePanels(_ notification: Notification) {
        captureVisibleEditors()
    }

    func setModalSheetPresented(_ presented: Bool) {
        guard modalSheetPresented != presented else { return }
        modalSheetPresented = presented
        for (id, editor) in editors where editor.state != .closing {
            if presented {
                hideForSheet(id, editor)
            } else if editor.hiddenForSheet {
                editor.hiddenForSheet = false
                guard !editor.pendingClose else { continue }
                show(editor)
                scheduleInitialCapture(for: id)
            }
        }
    }

    private func hideForSheet(_ id: UInt64, _ editor: Editor) {
        editor.hiddenForSheet = true
        engine.previews.cancelCapture(id)
        let panel = editor.panel
        panel.parent?.removeChildWindow(panel)
        panel.level = .normal
        panel.orderOut(nil)
    }

    private func show(_ editor: Editor) {
        let panel = editor.panel
        if editor.pinned {
            panel.parent?.removeChildWindow(panel)
            panel.level = .floating
        } else {
            panel.level = .normal
            if rackWindow == nil {
                rackWindow = NSApp.windows.first { !($0 is NSPanel) && $0.isVisible && $0.sheetParent == nil }
                    ?? NSApp.mainWindow
            }
            if let rackWindow, rackWindow !== panel, panel.parent !== rackWindow {
                rackWindow.addChildWindow(panel, ordered: .above)
            }
        }
        panel.orderFront(nil)
    }

    func open(_ address: SlotAddress, chain: Chain) -> Bool {
        guard let handle = engine.handle, let slot = chain.slots[Int(address.index)], slot.hasEditor else { return false }
        let id = si_engine_get_slot_instance_id(handle, address.chain, address.index)
        guard id != 0, id == slot.instanceID else { return false }
        let hideForModal = modalSheetPresented || engine.picking != nil || engine.showingPluginManager
        if let editor = editors[id] {
            guard editor.state != .closing, !editor.pendingClose else { return false }
            if hideForModal { hideForSheet(id, editor) } else { show(editor) }
            return true
        }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = slot.name
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .normal

        guard let content = panel.contentView else { return false }
        let host = NSView()
        let bar = NSHostingView(rootView: editorBar(for: address, chain: chain, id: id))
        bar.sizingOptions = []
        for view in [host, bar] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: content.topAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: barHeight),
            host.topAnchor.constraint(equalTo: bar.bottomAnchor),
            host.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            host.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        var width: Int32 = 0
        var height: Int32 = 0
        guard si_engine_open_slot_editor(handle, address.chain, address.index,
                                         Unmanaged.passUnretained(host).toOpaque(), &width, &height) else { return false }
        let editor = Editor(address, panel, host, bar)
        editors[id] = editor
        guard synchronize(id) else { editors[id] = nil; si_engine_close_editor_by_instance(handle, id); return false }
        reconcile()
        panel.delegate = self
        panel.center()
        fit(editor, width, height, centerOnly: true)
        if hideForModal {
            hideForSheet(id, editor)
        } else {
            show(editor)
            scheduleInitialCapture(for: id)
        }
        return true
    }

    func captureVisibleEditors() {
        for (id, editor) in editors where editor.state == .idle && !editor.pendingClose && editor.isCapturable {
            engine.previews.capture(id, host: editor.host)
        }
    }

    private func scheduleInitialCapture(for id: UInt64) {
        guard let editor = editors[id] else { return }
        Task { @MainActor [weak self, weak editor] in
            let opened = ContinuousClock.now
            for delay in [500, 1600, 3200] {
                try? await Task.sleep(until: opened + .milliseconds(delay))
                guard !Task.isCancelled, let self, let editor, self.editors[id] === editor,
                      !editor.pendingClose else { return }
                if delay != 500, self.engine.previews.hasCapturedFrame(id) { return }
                guard editor.state == .idle, editor.isCapturable else { continue }
                self.engine.previews.capture(id, host: editor.host)
            }
        }
    }

    func registerCallback(_ handle: OpaquePointer) {
        si_engine_set_editor_bounds_callback(handle, { context, id, _, _ in
            guard let context else { return }
            let owner = Unmanaged<PluginWindowManager>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor [weak owner] in
                // Always read current bounds. A queued notification may predate a drag or reopen.
                _ = owner?.synchronize(id)
            }
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    private func synchronize(_ id: UInt64) -> Bool {
        var g = SIEditorGeometry()
        guard let editor = editors[id], editor.state == .idle, let handle = engine.handle,
              si_engine_get_editor_geometry(handle, id, &g), g.width > 0, g.height > 0 else { return false }
        editor.state = .applyingWindowSize
        let panel = editor.panel
        if panel.styleMask.contains(.resizable) != g.resizable {
            if g.resizable { panel.styleMask.insert(.resizable) }
            else { panel.styleMask.remove(.resizable) }
        }
        panel.standardWindowButton(.zoomButton)?.isEnabled = g.resizable
        panel.contentMinSize = .zero
        panel.contentMaxSize = NSSize(width: CGFloat(Int32.max), height: CGFloat(Int32.max) + barHeight)
        fit(editor, g.width, g.height)
        panel.contentMinSize = contentSize(g.min_width, g.min_height)
        panel.contentMaxSize = contentSize(g.max_width, g.max_height)
        editor.state = .idle
        return true
    }

    private func contentSize(_ width: Int32, _ height: Int32) -> NSSize {
        NSSize(width: CGFloat(width), height: CGFloat(height) + barHeight)
    }

    private func fit(_ editor: Editor, _ width: Int32, _ height: Int32, centerOnly: Bool = false) {
        let panel = editor.panel
        let old = panel.frame
        let size = centerOnly ? old.size : panel.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize(width, height))).size
        var x = old.minX
        var top = old.maxY
        if let screen = panel.screen?.visibleFrame {
            top = max(screen.minY + 28, min(top, screen.maxY))
            x = max(screen.minX, min(x, screen.maxX - min(size.width, 120)))
        }
        let frame = NSRect(x: x, y: top - size.height, width: size.width, height: size.height)
        if frame != old { panel.setFrame(frame, display: true) }
        panel.contentView?.layoutSubtreeIfNeeded()
    }

    func reconcile() {
        for chain in engine.chains {
            for (index, slot) in chain.slots.enumerated() {
                guard let slot, let editor = editors[slot.instanceID] else { continue }
                let address = SlotAddress(chain: chain.id, index: Int32(index))
                guard address != editor.address else { continue }
                editor.address = address
                editor.bar.rootView = editorBar(for: address, chain: chain, id: slot.instanceID)
            }
        }
        engine.updateOpenEditors(Set(editors.values.map(\.address)))
    }

    private func editorBar(for address: SlotAddress, chain: Chain, id: UInt64) -> PluginEditorBar {
        PluginEditorBar(chain: chain, index: Int(address.index),
            setBypass: { [weak engine] bypassed in engine?.setSlotBypass(address, chain: chain, bypassed: bypassed) },
            setPinned: { [weak self] pinned in
                guard let self, let editor = self.editors[id], !editor.pendingClose else { return }
                editor.pinned = pinned
                if !editor.hiddenForSheet { self.show(editor) }
            },
            pinned: editors[id]?.pinned ?? false)
    }

    func closeInteractive(_ address: SlotAddress) {
        editors.values.first { $0.address == address }?.panel.performClose(nil)
    }

    func close(_ address: SlotAddress) { editors.values.first { $0.address == address }?.panel.close() }
    func close(chain: Int32) { editors.values.filter { $0.address.chain == chain }.forEach { $0.panel.close() } }
    func closeAll() {
        if let handle = engine.handle { si_engine_set_editor_bounds_callback(handle, nil, nil) }
        Array(editors.values).forEach { $0.panel.close() }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let panel = notification.object as? NSWindow,
              let (id, editor) = editors.first(where: { $0.value.panel === panel }),
              editor.state == .idle, !editor.pendingClose, editor.isCapturable else { return }
        engine.previews.capture(id, host: editor.host)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let (id, editor) = editors.first(where: { $0.value.panel === sender }),
              editor.isCapturable else { return true }
        guard !editor.pendingClose else { return false }
        editor.pendingClose = true
        let finish = { @MainActor [weak self, weak editor] in
            guard let editor, self?.editors[id] === editor, editor.pendingClose else { return }
            editor.closeFailsafe?.cancel()
            editor.closeFailsafe = nil
            editor.panel.close()
        }
        let failsafe = DispatchWorkItem { finish() }
        editor.closeFailsafe = failsafe
        let closeDelay = engine.previews.image(id) == nil ? 1500 : 450
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(closeDelay), execute: failsafe)
        engine.previews.capture(id, host: editor.host, isClosing: true) {
            DispatchQueue.main.async { finish() }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? NSWindow,
              let (id, editor) = editors.first(where: { $0.value.panel === panel }), editor.state != .closing else { return }
        editor.state = .closing
        panel.parent?.removeChildWindow(panel)
        editor.closeFailsafe?.cancel()
        editor.closeFailsafe = nil
        if let handle = engine.handle {
            if !editor.pendingClose, editor.isCapturable { engine.previews.capture(id, host: editor.host) }
            si_engine_close_editor_by_instance(handle, id)
        }
        editors[id] = nil
        reconcile()
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        guard let panel = notification.object as? NSWindow,
              let editor = editors.values.first(where: { $0.panel === panel }) else { return }
        let point = NSEvent.mouseLocation
        let frame = panel.frame
        editor.edges = []
        if abs(point.x - frame.minX) <= 16 { editor.edges.insert(.leading) }
        if abs(point.x - frame.maxX) <= 16 { editor.edges.insert(.trailing) }
        if abs(point.y - frame.maxY) <= 16 { editor.edges.insert(.top) }
        if abs(point.y - frame.minY) <= 16 { editor.edges.insert(.bottom) }
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard let (id, editor) = editors.first(where: { $0.value.panel === sender }), editor.state == .idle,
              let handle = engine.handle else { return frameSize }
        let size = sender.contentRect(forFrameRect: NSRect(origin: .zero, size: frameSize)).size
        var edges = sender.inLiveResize ? editor.edges : []
        if edges.isEmpty {
            if frameSize.width != sender.frame.width { edges.insert(.trailing) }
            if frameSize.height != sender.frame.height { edges.insert(.bottom) }
        }
        var w: Int32 = 0, h: Int32 = 0
        guard si_engine_constrain_editor_size(handle, id, Int32(size.width.rounded()), Int32((size.height - barHeight).rounded()),
            edges.contains(.leading), edges.contains(.top), edges.contains(.trailing), edges.contains(.bottom),
            &w, &h) else { return sender.frame.size }
        return sender.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize(w, h))).size
    }

    func windowDidResize(_ notification: Notification) {
        guard let panel = notification.object as? NSWindow,
              let (id, editor) = editors.first(where: { $0.value.panel === panel }), editor.state == .idle,
              let handle = engine.handle else { return }
        let size = panel.contentRect(forFrameRect: panel.frame).size
        editor.state = .applyingEditorSize
        var w: Int32 = 0, h: Int32 = 0
        let success = si_engine_set_editor_size(handle, id, Int32(size.width.rounded()),
                                                Int32((size.height - barHeight).rounded()), &w, &h)
        guard editor.state != .closing else { return }
        editor.state = .idle
        guard success else { _ = synchronize(id); return }
        if size != contentSize(w, h) {
            editor.state = .applyingWindowSize
            fit(editor, w, h)
            editor.state = .idle
        }
    }
}

private struct PluginEditorBar: View {
    @ObservedObject var chain: Chain
    let index: Int
    let setBypass: (Bool) -> Void
    let setPinned: (Bool) -> Void
    @State var pinned: Bool

    var body: some View {
        HStack(spacing: 5) {
            Text(chain.name).foregroundStyle(Desk.secondary).lineLimit(1)
            if let slot = chain.slots[index] {
                Text(slot.name).lineLimit(1)
                Spacer(minLength: 0)
                Text(Desk.ms(slot.latency)).font(Desk.number.monospacedDigit())
                    .foregroundStyle(slot.latency >= 5 ? Desk.amber : Desk.secondary)
                Button("BYP") { setBypass(!slot.bypassed) }.buttonStyle(DeskButton(signal: slot.bypassed ? Desk.amber : nil))
            }
            Button("PIN") {
                pinned.toggle()
                setPinned(pinned)
            }.buttonStyle(DeskButton(signal: pinned ? Desk.blue : nil)).help("Keep visible over other apps")
        }
        .padding(.horizontal, 5)
        .font(Desk.label)
        .foregroundStyle(Desk.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Desk.surface)
    }
}
