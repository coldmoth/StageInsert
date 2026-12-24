import AppKit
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
    let previewImage: CGImage?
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
        private var isMissing: Bool { slot == nil && chain.missingSlots[owner.index] != nil }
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
            guard let start else { return }
            let p = start.locationInWindow, q = event.locationInWindow
            guard hypot(p.x - q.x, p.y - q.y) >= 4 else { return }
            self.start = nil
            guard let slot, slot.instanceID != 0 else { return }
            let payload = SlotDrag(sessionUUID: engine.sessionUUID, slotInstanceID: slot.instanceID,
                                   sourceChainID: chain.id, sourceIndex: address.index, graphRevision: engine.graphRevision)
            let item = NSPasteboardItem()
            guard let data = try? JSONEncoder().encode(payload), item.setData(data, forType: Self.type) else { return }
            let drag = NSDraggingItem(pasteboardWriter: item)
            let card = dragCard(for: slot, preview: owner.previewImage)
            drag.setDraggingFrame(bounds, contents: card)
            beginDraggingSession(with: [drag], event: start, source: self)
        }

        private func dragCard(for slot: Slot, preview: CGImage?) -> NSImage {
            let name = slot.name
            let bypassed = slot.bypassed
            let deactivated = slot.deactivated
            let radius = Desk.Radius.slot
            // AppKit draws this representation at the drag display's backing scale.
            return NSImage(size: bounds.size, flipped: false) { rect in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                let card = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
                context.saveGState()
                context.setAlpha(0.88)
                context.beginTransparencyLayer(auxiliaryInfo: nil)

                NSColor(Desk.color(0x1E222A)).setFill()
                card.fill()
                if let preview {
                    let scale = max(rect.width / CGFloat(preview.width), rect.height / CGFloat(preview.height))
                    let size = CGSize(width: CGFloat(preview.width) * scale, height: CGFloat(preview.height) * scale)
                    let crop = CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                                      width: size.width, height: size.height)
                    context.saveGState()
                    card.addClip()
                    context.interpolationQuality = .high
                    context.draw(preview, in: crop)
                    NSColor(Desk.canvas).withAlphaComponent(0.48).setFill()
                    rect.fill()
                    context.restoreGState()
                }

                let paragraph = NSMutableParagraphStyle()
                paragraph.lineBreakMode = .byTruncatingTail
                let title = NSAttributedString(string: name, attributes: [
                    .foregroundColor: NSColor(Desk.text),
                    .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                    .paragraphStyle: paragraph
                ])
                let textHeight = ceil(title.size().height)
                let baselineAreaY = preview == nil ? rect.midY - textHeight / 2 : rect.minY + 4
                let titleRect = CGRect(x: rect.minX + 6, y: baselineAreaY,
                                       width: max(0, rect.width - (bypassed || deactivated ? 21 : 12)), height: textHeight)
                title.draw(with: titleRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                if bypassed || deactivated {
                    NSColor(deactivated ? Desk.muted : Desk.amber).setFill()
                    NSBezierPath(ovalIn: CGRect(x: rect.maxX - 11, y: titleRect.midY - 2.5, width: 5, height: 5)).fill()
                }

                NSColor(Desk.blue).withAlphaComponent(0.75).setStroke()
                let edge = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5),
                                        xRadius: radius - 0.5, yRadius: radius - 0.5)
                edge.lineWidth = 1
                edge.stroke()
                context.endTransparencyLayer()
                context.restoreGState()
                return true
            }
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
            let occupied = slot != nil || isMissing
            if NSEvent.modifierFlags.contains(.option) {
                return (drag, occupied ? .replace : .copy, original.name)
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
            return (drag, occupied ? .swap : .move, original.name)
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
            case .copy, .replace:
                return copyWithConfirmation(from: drag.address, to: target, name: name, revision: drag.graphRevision)
            }
        }

        @discardableResult
        private func copyWithConfirmation(from source: SlotAddress, to target: SlotAddress, name: String, revision: UInt64) -> Bool {
            let targets = engine.linkedCopyOverwriteTargets(from: source, to: target)
            guard let first = targets.first else {
                return engine.copySlot(from: source, to: target, allowOverwrite: false)
            }
            let message: String
            if targets.count == 1 {
                message = "Replace \"\(first.pluginName)\" on \"\(first.chainName)\" with a copy of \"\(name)\"?"
            } else {
                let channels = targets.map(\.chainName).joined(separator: ", ")
                message = "Replace existing plugins at slot \(target.index + 1) on \(channels) with a copy of \"\(name)\"?"
            }
            let controller = engine
            let linkGroup = source.chain == target.chain ? controller.linkGroup(for: target.chain) : nil
            DispatchQueue.main.async {
                guard !controller.showMode, controller.graphRevision == revision, confirmReplacement(message),
                      !controller.showMode, controller.graphRevision == revision,
                      source.chain != target.chain || controller.linkGroup(for: target.chain) == linkGroup else { return }
                controller.copySlot(from: source, to: target, allowOverwrite: true)
            }
            return true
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
                add("Bypass (Keep PDC)", #selector(bypass)).state = slot.bypassed && !slot.deactivated ? .on : .off
                let power = add("Power Off (Zero Latency)", #selector(powerOff))
                power.state = slot.deactivated ? .on : .off
                power.isEnabled = !engine.showMode
                if !engine.showMode {
                    _ = add("Duplicate", #selector(duplicateSlot))
                    menu.addItem(.separator())
                    _ = add("Remove", #selector(removeSlot))
                }
            } else if isMissing {
                add("Replace Plugin…", #selector(addPlugin)).isEnabled = !engine.showMode
                add("Remove Missing Plugin", #selector(removeMissingSlot)).isEnabled = !engine.showMode
            } else if !engine.showMode {
                _ = add("Add Plugin…", #selector(addPlugin))
            } else {
                return nil
            }
            return menu
        }
        @objc private func addPlugin() { if !engine.showMode { engine.picking = address } }
        @objc private func removeMissingSlot() { engine.clearMissingSlot(chain, index: owner.index) }
        @objc private func toggleEditor() { engine.toggleEditor(address, chain: chain) }
        @objc private func removeSlot() { engine.unload(address, chain: chain) }
        @objc private func bypass() {
            if let slot { engine.setSlotBypass(address, chain: chain, bypassed: !slot.bypassed) }
        }
        @objc private func powerOff() {
            if let slot { engine.setSlotDeactivated(address, chain: chain, deactivated: !slot.deactivated) }
        }
        @objc private func duplicateSlot() {
            guard !engine.showMode, let slot else { return }
            let count = chain.slots.count
            for offset in 1..<count {
                let index = (owner.index + offset) % count
                let target = SlotAddress(chain: chain.id, index: Int32(index))
                if chain.slots[index] == nil && chain.missingSlots[index] == nil && engine.loadingSlots[target] == nil {
                    copyWithConfirmation(from: address, to: target, name: slot.name, revision: engine.graphRevision)
                    return
                }
            }
            engine.error = "All \(count) insert slots on \"\(chain.name)\" are full."
        }
    }
}
