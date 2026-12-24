import AppKit
import SwiftUI

private struct ChainReorderPayload: Codable {
    static let pasteboardType = NSPasteboard.PasteboardType("org.stageinsert.chain-reorder")

    let sessionUUID: UUID
    let sourceChainID: Int32
    let graphRevision: UInt64
}

private enum ChainReorderDragState {
    @MainActor static var active: NSDraggingSession?
}

struct ChainReorderDragSource: NSViewRepresentable {
    let chain: Chain
    let position: Int
    let engine: EngineController
    let enabled: Bool
    var showHandCursor = true
    let onSelect: (NSEvent.ModifierFlags) -> Void
    var onDoubleClick: (() -> Void)? = nil

    func makeNSView(context: Context) -> DragSurface { DragSurface(self) }

    func updateNSView(_ view: DragSurface, context: Context) {
        let usesHandCursor = enabled && showHandCursor && !engine.showMode
        let cursorChanged = view.usesHandCursor != usesHandCursor
        view.usesHandCursor = usesHandCursor
        view.owner = self
        view.toolTip = onDoubleClick == nil ? nil : chain.name
        if cursorChanged { view.window?.invalidateCursorRects(for: view) }
    }

    final class DragSurface: NSView, NSDraggingSource {
        var owner: ChainReorderDragSource
        var usesHandCursor: Bool
        private var startPoint: NSPoint?

        init(_ owner: ChainReorderDragSource) {
            self.owner = owner
            usesHandCursor = owner.enabled && owner.showHandCursor && !owner.engine.showMode
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? {
            owner.enabled ? super.hitTest(point) : nil
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            if usesHandCursor { addCursorRect(bounds, cursor: .openHand) }
        }

        override func mouseDown(with event: NSEvent) {
            if let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor {
                _ = window?.makeFirstResponder(nil)
            }

            startPoint = nil
            if event.clickCount == 2, let rename = owner.onDoubleClick {
                rename()
            } else {
                startPoint = event.locationInWindow
            }
        }

        override func mouseUp(with event: NSEvent) {
            let wasClick = startPoint != nil
            startPoint = nil
            if owner.enabled, wasClick, event.clickCount == 1,
               bounds.contains(convert(event.locationInWindow, from: nil)) {
                owner.onSelect(event.modifierFlags)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard !owner.engine.showMode, owner.enabled, let startPoint else { return }
            let point = event.locationInWindow
            guard hypot(startPoint.x - point.x, startPoint.y - point.y) >= 5 else { return }
            self.startPoint = nil

            let payload = ChainReorderPayload(sessionUUID: owner.engine.sessionUUID, sourceChainID: owner.chain.id,
                                              graphRevision: owner.engine.graphRevision)
            let pasteboardItem = NSPasteboardItem()
            guard let data = try? JSONEncoder().encode(payload),
                  pasteboardItem.setData(data, forType: ChainReorderPayload.pasteboardType) else { return }

            let badge = dragBadge("#\(owner.position) \(owner.chain.name)")
            let location = convert(point, from: nil)
            let item = NSDraggingItem(pasteboardWriter: pasteboardItem)
            item.setDraggingFrame(NSRect(x: location.x + 6, y: location.y - badge.size.height / 2,
                                        width: badge.size.width, height: badge.size.height), contents: badge)
            ChainReorderDragState.active = beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? .move : []
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            if ChainReorderDragState.active === session { ChainReorderDragState.active = nil }
        }

        private func dragBadge(_ label: String) -> NSImage {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let text = NSAttributedString(string: label, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor(Desk.text),
                .paragraphStyle: paragraph
            ])
            let size = NSSize(width: min(200, ceil(text.size().width) + 16), height: 24)
            let background = NSColor(Desk.control)
            let border = NSColor(Desk.blue)
            return NSImage(size: size, flipped: false) { rect in
                background.setFill()
                rect.fill()
                border.setStroke()
                NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5)).stroke()
                let textRect = NSRect(x: 8, y: floor((rect.height - text.size().height) / 2),
                                      width: rect.width - 16, height: text.size().height)
                text.draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                return true
            }
        }
    }
}

struct ChainReorderDropOverlay: NSViewRepresentable {
    let chain: Chain
    let engine: EngineController
    let axis: Axis
    @Binding var isDropTarget: Bool

    func makeNSView(context: Context) -> DropReceiver { DropReceiver(self) }
    func updateNSView(_ view: DropReceiver, context: Context) { view.owner = self }

    final class DropReceiver: NSView {
        var owner: ChainReorderDropOverlay
        private var insertAfter: Bool? {
            didSet {
                if oldValue != insertAfter { needsDisplay = true }
                if (oldValue == nil) != (insertAfter == nil) {
                    owner.isDropTarget = insertAfter != nil
                }
            }
        }

        // Match SwiftUI's top-to-bottom row coordinates.
        override var isFlipped: Bool { true }

        init(_ owner: ChainReorderDropOverlay) {
            self.owner = owner
            super.init(frame: .zero)
            registerForDraggedTypes([ChainReorderPayload.pasteboardType])
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? {
            owner.engine.showMode || ChainReorderDragState.active == nil ? nil : super.hitTest(point)
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            guard let insertAfter else { return }
            let thickness: CGFloat = 2
            let bar: NSRect
            switch owner.axis {
            case .horizontal:
                bar = NSRect(x: insertAfter ? bounds.maxX - thickness : bounds.minX, y: bounds.minY,
                             width: thickness, height: bounds.height)
            case .vertical:
                bar = NSRect(x: bounds.minX, y: insertAfter ? bounds.maxY - thickness : bounds.minY,
                             width: bounds.width, height: thickness)
            }
            NSColor(Desk.blue).setFill()
            bar.fill()
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard resolveSource(sender) != nil else {
                insertAfter = nil
                return []
            }
            insertAfter = isAfterMidpoint(sender)
            return .move
        }

        override func draggingExited(_ sender: NSDraggingInfo?) { insertAfter = nil }

        override func draggingEnded(_ sender: NSDraggingInfo) { insertAfter = nil }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            insertAfter = nil
            guard let sourceID = resolveSource(sender) else { return false }
            return owner.engine.moveChain(sourceID: sourceID, targetID: owner.chain.id, insertAfter: isAfterMidpoint(sender))
        }

        private func isAfterMidpoint(_ sender: NSDraggingInfo) -> Bool {
            let point = convert(sender.draggingLocation, from: nil)
            return owner.axis == .horizontal ? point.x >= bounds.midX : point.y >= bounds.midY
        }

        private func resolveSource(_ sender: NSDraggingInfo) -> Int32? {
            guard !owner.engine.showMode, ChainReorderDragState.active != nil,
                  let data = sender.draggingPasteboard.data(forType: ChainReorderPayload.pasteboardType),
                  let payload = try? JSONDecoder().decode(ChainReorderPayload.self, from: data),
                  payload.sessionUUID == owner.engine.sessionUUID,
                  payload.graphRevision == owner.engine.graphRevision,
                  payload.sourceChainID != owner.chain.id,
                  owner.engine.chains.contains(where: { $0.id == payload.sourceChainID }) else { return nil }
            return payload.sourceChainID
        }
    }
}
