import AppKit
import CStageInsertEngine
import SwiftUI

@MainActor
final class PluginWindowManager: NSObject, NSWindowDelegate {
    private struct Editor {
        let panel: NSPanel
        let host: NSView
    }

    private unowned let engine: EngineController
    private var editors: [SlotAddress: Editor] = [:]
    private let barHeight: CGFloat = 28

    init(engine: EngineController) {
        self.engine = engine
    }

    func open(_ address: SlotAddress, chain: Chain) -> Bool {
        if let editor = editors[address] {
            editor.panel.makeKeyAndOrderFront(nil)
            return true
        }
        guard let handle = engine.handle, let slot = chain.slots[Int(address.index)], slot.hasEditor else { return false }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = slot.name
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.level = .floating

        guard let content = panel.contentView else { return false }
        let host = NSView()
        let bar = NSHostingView(rootView: PluginEditorBar(chain: chain, index: Int(address.index),
            setBypass: { [weak engine] bypassed in engine?.setSlotBypass(address, chain: chain, bypassed: bypassed) },
            setPinned: { [weak panel] pinned in panel?.hidesOnDeactivate = !pinned }))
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
        panel.contentMinSize = NSSize(width: min(CGFloat(width), 280), height: barHeight + 40)
        panel.setContentSize(NSSize(width: CGFloat(width), height: CGFloat(height) + barHeight))
        editors[address] = Editor(panel: panel, host: host)
        engine.editorDidChange(address, isOpen: true)
        panel.delegate = self
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        return true
    }

    func close(_ address: SlotAddress) { editors[address]?.panel.close() }
    func close(chain: Int32) { editors.keys.filter { $0.chain == chain }.forEach(close) }
    func closeAll() { Array(editors.keys).forEach(close) }

    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? NSWindow,
              let address = editors.first(where: { $0.value.panel === panel })?.key else { return }
        if let handle = engine.handle { si_engine_close_slot_editor(handle, address.chain, address.index) }
        editors.removeValue(forKey: address)
        engine.editorDidChange(address, isOpen: false)
    }

    func windowDidResize(_ notification: Notification) {
        guard let panel = notification.object as? NSWindow,
              let (address, editor) = editors.first(where: { $0.value.panel === panel }),
              let handle = engine.handle else { return }
        panel.contentView?.layoutSubtreeIfNeeded()
        let bounds = editor.host.bounds
        si_engine_resize_slot_editor(handle, address.chain, address.index,
                                     Int32(bounds.width), Int32(bounds.height))
    }
}

private struct PluginEditorBar: View {
    @ObservedObject var chain: Chain
    let index: Int
    let setBypass: (Bool) -> Void
    let setPinned: (Bool) -> Void
    @State private var pinned = false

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
