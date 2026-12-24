import SwiftUI

enum SlotCue: Equatable {
    case move, swap, copy, replace, insert(after: Bool)
    var label: String {
        switch self {
        case .move: "Move"
        case .swap: "Swap"
        case .copy: "Copy"
        case .replace: "Copy / Replace"
        case .insert: ""
        }
    }
}

private struct SlotDrag: Codable {
    let sessionUUID: UUID
    let slotInstanceID: UInt64
    let sourceChainID: Int32
    let sourceIndex: Int32
    let graphRevision: UInt64
    var address: SlotAddress { SlotAddress(chain: sourceChainID, index: sourceIndex) }
}

struct PluginDragCoordinator: NSViewRepresentable {
    let chain: Chain
    let engine: EngineController
    let index: Int
    let list: Bool
    @Binding var cue: SlotCue?

    func makeNSView(context: Context) -> Surface { Surface(self) }
    func updateNSView(_ view: Surface, context: Context) { view.owner = self }

    final class Surface: NSView, NSDraggingSource {
        private static let type = NSPasteboard.PasteboardType("org.stageinsert.local-slot")
        var owner: PluginDragCoordinator
        private var start: NSEvent?
        private var engine: EngineController { owner.engine }
        private var chain: Chain { owner.chain }
        private var slot: Slot? { chain.slots[owner.index] }
        private var address: SlotAddress { SlotAddress(chain: chain.id, index: Int32(owner.index)) }
        override var isFlipped: Bool { true }

        init(_ owner: PluginDragCoordinator) {
            self.owner = owner
            super.init(frame: .zero)
            registerForDraggedTypes([Self.type])
        }
        required init?(coder: NSCoder) { nil }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) { start = event }
        override func mouseUp(with event: NSEvent) {
            defer { start = nil }
            guard start != nil, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            if slot != nil { engine.toggleEditor(address, chain: chain) }
            else if !engine.showMode { engine.picking = address }
        }

        override func mouseDragged(with event: NSEvent) {
            if engine.showMode {
                start = nil
                return
            }
            guard let start, let slot else { return }
            let p = start.locationInWindow, q = event.locationInWindow
            guard hypot(p.x - q.x, p.y - q.y) >= 4 else { return }
            self.start = nil
            let payload = SlotDrag(sessionUUID: engine.sessionUUID, slotInstanceID: slot.instanceID,
                                   sourceChainID: chain.id, sourceIndex: address.index, graphRevision: engine.graphRevision)
            let item = NSPasteboardItem()
            guard let data = try? JSONEncoder().encode(payload), item.setData(data, forType: Self.type) else { return }
            let drag = NSDraggingItem(pasteboardWriter: item)
            let image = NSImage(size: NSSize(width: 128, height: 24))
            image.lockFocus()
            NSColor.darkGray.setFill()
            NSRect(origin: .zero, size: image.size).fill()
            (slot.name as NSString).draw(at: NSPoint(x: 5, y: 5), withAttributes: [.foregroundColor: NSColor.white])
            image.unlockFocus()
            let point = convert(q, from: nil)
            drag.setDraggingFrame(NSRect(x: point.x + 8, y: point.y + 8, width: 128, height: 24), contents: image)
            beginDraggingSession(with: [drag], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? [.move, .copy] : []
        }

        private func resolve(_ sender: NSDraggingInfo) -> (SlotDrag, SlotCue, String)? {
            guard !engine.showMode, let source = sender.draggingSource as? Surface, source.engine === engine,
                  let data = sender.draggingPasteboard.data(forType: Self.type),
                  let drag = try? JSONDecoder().decode(SlotDrag.self, from: data),
                  drag.sessionUUID == engine.sessionUUID, drag.graphRevision == engine.graphRevision,
                  source.address == drag.address, drag.address != address,
                  let original = source.slot, original.instanceID == drag.slotInstanceID else { return nil }
            if NSEvent.modifierFlags.contains(.option) {
                return (drag, slot == nil ? .copy : .replace, original.name)
            }
            if drag.sourceChainID == chain.id {
                let p = convert(sender.draggingLocation, from: nil)
                let offset = owner.list ? p.x : p.y
                let extent = owner.list ? bounds.width : bounds.height
                let edge = min(10, extent * 0.22)
                if offset < edge || offset > extent - edge {
                    return (drag, .insert(after: offset > extent / 2), original.name)
                }
            }
            return (drag, slot == nil ? .move : .swap, original.name)
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            let cue = resolve(sender)?.1
            if owner.cue != cue { owner.cue = cue }
            guard let cue else { return [] }
            return cue == .copy || cue == .replace ? .copy : .move
        }
        override func draggingExited(_ sender: NSDraggingInfo?) { owner.cue = nil }
        override func draggingEnded(_ sender: NSDraggingInfo) { owner.cue = nil }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            owner.cue = nil
            guard let (drag, cue, name) = resolve(sender) else { return false }
            let target = address
            switch cue {
            case .insert(let after):
                let boundary = target.index + (after ? 1 : 0)
                let index = boundary - (drag.sourceIndex < boundary ? 1 : 0)
                return index == drag.sourceIndex || engine.reorderSlot(from: drag.address, to: SlotAddress(chain: chain.id, index: index))
            case .move, .swap:
                return engine.moveSlot(from: drag.address, to: target)
            case .copy:
                return engine.copySlot(from: drag.address, to: target, allowOverwrite: false)
            case .replace:
                guard let slot else { return false }
                let message = "Replace \"\(slot.name)\" on \"\(chain.name)\" with a copy of \"\(name)\"?"
                let controller = engine
                DispatchQueue.main.async {
                    guard !controller.showMode, controller.graphRevision == drag.graphRevision, confirmReplacement(message),
                          controller.graphRevision == drag.graphRevision else { return }
                    controller.copySlot(from: drag.address, to: target, allowOverwrite: true)
                }
                return true
            }
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = NSMenu()
            func add(_ title: String, _ action: Selector) -> NSMenuItem {
                let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
                item.target = self
                return item
            }
            menu.autoenablesItems = false
            if let slot {
                let isOpen = engine.openEditors.contains(address)
                add(isOpen ? "Hide Editor" : "Open Editor", #selector(toggleEditor)).isEnabled = slot.hasEditor
                add("Bypass", #selector(bypass)).state = slot.bypassed ? .on : .off
                if !engine.showMode {
                    _ = add("Duplicate", #selector(duplicateSlot))
                    menu.addItem(.separator())
                    _ = add("Remove", #selector(removeSlot))
                }
            } else if !engine.showMode {
                _ = add("Add Plugin…", #selector(addPlugin))
            } else {
                return nil
            }
            return menu
        }
        @objc private func addPlugin() { if !engine.showMode { engine.picking = address } }
        @objc private func toggleEditor() { engine.toggleEditor(address, chain: chain) }
        @objc private func removeSlot() { engine.unload(address, chain: chain) }
        @objc private func bypass() {
            if let slot { engine.setSlotBypass(address, chain: chain, bypassed: !slot.bypassed) }
        }
        @objc private func duplicateSlot() {
            guard !engine.showMode else { return }
            let count = chain.slots.count
            for offset in 1..<count {
                let index = (owner.index + offset) % count
                if chain.slots[index] == nil {
                    engine.copySlot(from: address, to: SlotAddress(chain: chain.id, index: Int32(index)), allowOverwrite: false)
                    return
                }
            }
            engine.error = "All \(count) insert slots on \"\(chain.name)\" are full."
        }
    }
}
