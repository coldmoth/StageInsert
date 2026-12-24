import AppKit
import SwiftUI

private struct ChainReorderPayload: Codable {
    static let pasteboardType = NSPasteboard.PasteboardType("org.stageinsert.chain-reorder")

    let sessionUUID: UUID
    let sourceChainID: Int32
    let graphRevision: UInt64
}

@MainActor
final class ChainReorderDragState: ObservableObject {
    static let shared = ChainReorderDragState()

    var active: NSDraggingSession?
    @Published var draggingChainID: Int32?

    private var ghostPanel: NSPanel?
    private var ghostGrabOffset: NSPoint = .zero

    private struct WeakCardView {
        weak var view: NSView?
    }

    private var cardViews: [Int32: WeakCardView] = [:]

    private init() {}

    func showGhost(image: NSImage, cardScreenRect: NSRect, startMouseScreen: NSPoint, hostWindow: NSWindow) {
        hideGhost()
        ghostGrabOffset = NSPoint(x: startMouseScreen.x - cardScreenRect.minX,
                                  y: startMouseScreen.y - cardScreenRect.minY)
        let mouse = NSEvent.mouseLocation
        let initialRect = NSRect(x: mouse.x - ghostGrabOffset.x,
                                 y: mouse.y - ghostGrabOffset.y,
                                 width: cardScreenRect.width,
                                 height: cardScreenRect.height)

        let panel = NSPanel(contentRect: initialRect,
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0.86
        panel.collectionBehavior = [.transient, .ignoresCycle]
        panel.level = NSWindow.Level(rawValue: max(hostWindow.level.rawValue + 1, NSWindow.Level.floating.rawValue))

        let imageView = NSImageView(frame: NSRect(origin: .zero, size: cardScreenRect.size))
        imageView.image = image
        imageView.imageScaling = .scaleAxesIndependently
        panel.contentView = imageView
        panel.orderFront(nil)
        ghostPanel = panel
    }

    func moveGhost(toMouseLocation mouse: NSPoint) {
        guard let panel = ghostPanel else { return }
        panel.setFrameOrigin(NSPoint(x: mouse.x - ghostGrabOffset.x,
                                     y: mouse.y - ghostGrabOffset.y))
    }

    func hideGhost() {
        ghostPanel?.orderOut(nil)
        ghostPanel = nil
    }

    func endDrag() {
        hideGhost()
        active = nil
        draggingChainID = nil
    }

    func registerCardView(_ view: NSView, for chainID: Int32) {
        cardViews[chainID] = WeakCardView(view: view)
    }

    func unregisterCardView(_ view: NSView, for chainID: Int32) {
        if cardViews[chainID]?.view === view {
            cardViews.removeValue(forKey: chainID)
        }
    }

    func cardView(for chainID: Int32) -> NSView? {
        cardViews[chainID]?.view
    }
}

struct ChainReorderDragSource: NSViewRepresentable {
    let chain: Chain
    let position: Int
    let engine: EngineController
    let enabled: Bool
    let axis: Axis
    let ghostSize: CGSize
    var isSelected = false
    var showHandCursor = true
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
        private var startEvent: NSEvent?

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

            startEvent = nil
            if event.clickCount == 2, let rename = owner.onDoubleClick {
                rename()
            } else {
                startEvent = event
            }
        }

        override func mouseUp(with event: NSEvent) {
            let wasClick = startEvent != nil
            startEvent = nil
            if owner.enabled, wasClick, event.clickCount == 1,
               bounds.contains(convert(event.locationInWindow, from: nil)) {
                owner.engine.selectChain(owner.chain, modifiers: event.modifierFlags)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            let dragState = ChainReorderDragState.shared
            guard !owner.engine.showMode, owner.enabled, dragState.active == nil,
                  let window, let startEvent else { return }
            let startPoint = startEvent.locationInWindow
            let point = event.locationInWindow
            guard hypot(startPoint.x - point.x, startPoint.y - point.y) >= 5 else { return }
            self.startEvent = nil

            let payload = ChainReorderPayload(sessionUUID: owner.engine.sessionUUID, sourceChainID: owner.chain.id,
                                              graphRevision: owner.engine.graphRevision)
            let pasteboardItem = NSPasteboardItem()
            guard let data = try? JSONEncoder().encode(payload),
                  pasteboardItem.setData(data, forType: ChainReorderPayload.pasteboardType) else { return }

            let item = NSDraggingItem(pasteboardWriter: pasteboardItem)
            let sessionEvent: NSEvent
            if let (ghost, cardScreenRect) = liveGhost(in: window, chainID: payload.sourceChainID) {
                // macOS CoreDrag automatically scales down tall/wide NSDraggingItem images (> ~400 pt).
                // Render the 1:1 full-size ghost in a borderless non-interactive overlay panel instead.
                let transparent = NSImage(size: NSSize(width: 1, height: 1), flipped: false) { _ in true }
                let grab = convert(startPoint, from: nil)
                item.setDraggingFrame(NSRect(origin: grab, size: transparent.size), contents: transparent)
                let startMouseScreen = window.convertPoint(toScreen: startPoint)
                dragState.showGhost(image: ghost, cardScreenRect: cardScreenRect,
                                    startMouseScreen: startMouseScreen, hostWindow: window)
                sessionEvent = startEvent
            } else {
                guard let ghost = ChainDragGhost(source: owner).image(scale: window.backingScaleFactor) else { return }
                let location = convert(point, from: nil)
                let size = ghost.size
                let anchor = owner.axis == .horizontal
                    ? NSPoint(x: size.width / 2, y: size.height - 24)
                    : NSPoint(x: min(80, size.width * 0.25), y: size.height / 2)
                item.setDraggingFrame(NSRect(x: location.x - anchor.x, y: location.y - anchor.y,
                                            width: size.width, height: size.height), contents: ghost)
                sessionEvent = event
            }

            let session = beginDraggingSession(with: [item], event: sessionEvent, source: self)
            session.animatesToStartingPositionsOnCancelOrFail = false
            dragState.active = session
            dragState.draggingChainID = payload.sourceChainID
        }

        private func liveGhost(in window: NSWindow, chainID: Int32) -> (NSImage, NSRect)? {
            guard let cardView = ChainReorderDragState.shared.cardView(for: chainID),
                  cardView.window === window, let contentView = window.contentView else { return nil }
            // macOS 14+ NSView.clipsToBounds defaults to false, so raw visibleRect expands to the enclosing ScrollView.
            let visibleInCard = cardView.visibleRect.intersection(cardView.bounds)
            guard !visibleInCard.isEmpty else { return nil }
            let contentBounds = contentView.bounds
            let captureRect = contentView.convert(visibleInCard, from: cardView).intersection(contentBounds)
            // Layer-backed hosting views can scale the entire content into a subrect capture.
            guard captureRect.width >= 20, captureRect.height >= 20,
                  let fullRep = contentView.bitmapImageRepForCachingDisplay(in: contentBounds) else { return nil }
            contentView.cacheDisplay(in: contentBounds, to: fullRep)
            guard let fullCG = fullRep.cgImage else { return nil }

            let scaleX = CGFloat(fullCG.width) / contentBounds.width
            let scaleY = CGFloat(fullCG.height) / contentBounds.height
            let cropX = (captureRect.minX - contentBounds.minX) * scaleX
            let cropY = contentView.isFlipped
                ? (captureRect.minY - contentBounds.minY) * scaleY
                : (contentBounds.maxY - captureRect.maxY) * scaleY
            let cropRect = CGRect(x: cropX, y: cropY, width: captureRect.width * scaleX,
                                  height: captureRect.height * scaleY).integral
                .intersection(CGRect(x: 0, y: 0, width: fullCG.width, height: fullCG.height))
            guard cropRect.width >= 10, cropRect.height >= 10,
                  let croppedCG = fullCG.cropping(to: cropRect) else { return nil }

            let size = captureRect.size
            let bounds = NSRect(origin: .zero, size: size)
            let pixelsWide = Int(ceil(size.width * window.backingScaleFactor))
            let pixelsHigh = Int(ceil(size.height * window.backingScaleFactor))
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixelsWide, pixelsHigh: pixelsHigh,
                                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }

            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = graphics
            let context = graphics.cgContext
            context.scaleBy(x: CGFloat(pixelsWide) / size.width, y: CGFloat(pixelsHigh) / size.height)
            context.clear(bounds)

            let radius = Desk.Radius.card
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).addClip()
            context.draw(croppedCG, in: bounds)
            NSGraphicsContext.restoreGraphicsState()

            NSColor(Desk.blue).withAlphaComponent(0.75).setStroke()
            let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                      xRadius: radius - 0.5, yRadius: radius - 0.5)
            border.lineWidth = 1
            border.stroke()

            bitmap.size = size
            let ghost = NSImage(size: size)
            ghost.addRepresentation(bitmap)
            let cardWindowRect = contentView.convert(captureRect, to: nil)
            return (ghost, window.convertToScreen(cardWindowRect))
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? .move : []
        }

        func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
            ChainReorderDragState.shared.moveGhost(toMouseLocation: NSEvent.mouseLocation)
        }

        func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
            ChainReorderDragState.shared.moveGhost(toMouseLocation: NSEvent.mouseLocation)
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            let dragState = ChainReorderDragState.shared
            guard dragState.active === session else { return }
            dragState.endDrag()
        }

    }
}

@MainActor
private struct ChainDragGhost {
    let source: ChainReorderDragSource

    private var chain: Chain { source.chain }
    private var isStrip: Bool { source.axis == .horizontal }
    private var size: CGSize {
        let proposed = source.ghostSize
        if isStrip {
            return CGSize(width: min(max(proposed.width, 168), 240), height: min(max(proposed.height, 180), 260))
        }
        return CGSize(width: min(max(proposed.width, 320), 460), height: min(max(proposed.height, 64), 84))
    }

    func image(scale: CGFloat) -> NSImage? {
        let size = size
        let bounds = CGRect(origin: .zero, size: size)
        let pixelsWide = Int(ceil(size.width * scale))
        let pixelsHigh = Int(ceil(size.height * scale))
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixelsWide, pixelsHigh: pixelsHigh,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        let context = graphics.cgContext
        context.clear(CGRect(x: 0, y: 0, width: pixelsWide, height: pixelsHigh))
        context.scaleBy(x: CGFloat(pixelsWide) / size.width, y: CGFloat(pixelsHigh) / size.height)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        let radius = Desk.Radius.card
        let outline = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        fill(bounds, color: Desk.surface, opacity: 0.78)
        if source.isSelected { fill(bounds, color: Desk.blue, opacity: 0.09) }
        let stripe = isStrip ? rect(0, top: 0, width: size.width, height: 4)
                             : rect(0, top: 0, width: 4, height: size.height)
        fill(stripe, color: chain.accent, opacity: 0.85)
        if isStrip { drawStrip() } else { drawRow() }
        NSGraphicsContext.restoreGraphicsState()

        NSColor(Desk.blue).withAlphaComponent(0.70).setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
            .stroke()

        // Multiply the finished bitmap's alpha so overlapping controls retain the same ghost opacity.
        context.setBlendMode(.destinationIn)
        context.setFillColor(NSColor.white.withAlphaComponent(0.76).cgColor)
        context.fill(bounds)
        NSGraphicsContext.restoreGraphicsState()

        bitmap.size = size
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        return image
    }

    private func drawStrip() {
        let width = size.width - 20
        drawIdentity(rect(10, top: 12, width: width, height: 23))
        fill(rect(10, top: 41, width: width, height: 1), color: Desk.border)

        let count = size.height >= 210 ? 5 : 4
        let slotHeight = min(28, (size.height - 88) / CGFloat(count) - 4)
        for index in 0..<count {
            let frame = rect(10, top: 48 + CGFloat(index) * (slotHeight + 4), width: width, height: slotHeight)
            let slot = index < chain.slots.count ? chain.slots[index] : nil
            drawSlot(slot, missing: chain.missingSlots[index], in: frame)
        }

        let bay = rect(10, top: size.height - 33, width: width, height: 24)
        fill(bay, color: Desk.bay, radius: Desk.Radius.slot)
        drawText("TRIM", in: CGRect(x: bay.minX + 6, y: bay.minY, width: 29, height: bay.height),
                 size: 9, color: Desk.secondary)
        drawStates(x: bay.maxX - 100, top: size.height - 30, showInactive: true)
    }

    private func drawRow() {
        let leftWidth = floor(size.width * 0.38)
        let headerTop = (size.height - 44) / 2
        drawIdentity(rect(12, top: headerTop, width: leftWidth - 12, height: 23))
        drawStates(x: 12, top: headerTop + 26)

        let gap: CGFloat = 4
        let start = leftWidth + 8
        let width = (size.width - start - 10 - 3 * gap) / 4
        for index in 0..<4 {
            let frame = rect(start + CGFloat(index) * (width + gap), top: (size.height - 25) / 2,
                             width: width, height: 25)
            let slot = index < chain.slots.count ? chain.slots[index] : nil
            drawSlot(slot, missing: chain.missingSlots[index], in: frame)
        }
    }

    private func drawIdentity(_ frame: CGRect) {
        let number = "#\(source.position)"
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        let numberWidth = ceil((number as NSString).size(withAttributes: [.font: font]).width)
        drawText(number, in: CGRect(x: frame.minX, y: frame.minY, width: numberWidth + 1, height: frame.height),
                 size: 10, color: Desk.secondary)

        let badgeWidth: CGFloat = chain.isBus ? 28 : 21
        let badge = CGRect(x: frame.maxX - badgeWidth, y: frame.midY - 8, width: badgeWidth, height: 16)
        drawPill(chain.isBus ? "BUS" : chain.stereo ? "ST" : "M", in: badge,
                 color: chain.isBus ? Desk.amber : Desk.secondary)
        let nameX = frame.minX + numberWidth + 6
        drawText(chain.name, in: CGRect(x: nameX, y: frame.minY, width: badge.minX - nameX - 5, height: frame.height),
                 size: isStrip ? 13 : 14, color: Desk.text)
    }

    private func drawStates(x: CGFloat, top: CGFloat, showInactive: Bool = false) {
        let states = [("BYP", chain.bypassed, Desk.amber), ("MUTE", chain.muted, Desk.red), ("PFL", chain.pfl, Desk.blue)]
        var x = x
        for (label, active, color) in states where active || showInactive {
            let width: CGFloat = label == "MUTE" ? 33 : 27
            drawPill(label, in: rect(x, top: top, width: width, height: 18), color: active ? color : Desk.muted)
            x += width + 4
        }
    }

    private func drawSlot(_ slot: Slot?, missing: SessionSlot?, in frame: CGRect) {
        fill(frame, color: slot == nil ? Desk.bay : Desk.control, radius: Desk.Radius.slot)
        guard let slot else {
            if let missing {
                drawText(missing.pluginName, in: frame.insetBy(dx: 5, dy: 0), size: 10, color: Desk.amber)
                return
            }
            fill(CGRect(x: frame.minX + 7, y: frame.midY - 1, width: min(24, frame.width - 14), height: 2),
                 color: Desk.border, radius: 1)
            return
        }
        fill(CGRect(x: frame.minX + 5, y: frame.midY - 2, width: 4, height: 4),
             color: slot.deactivated ? Desk.muted : slot.bypassed ? Desk.amber : Desk.green, radius: 2)
        drawText(slot.name, in: CGRect(x: frame.minX + 13, y: frame.minY, width: frame.width - 17, height: frame.height),
                 size: 10, color: slot.deactivated ? Desk.muted : Desk.text)
    }

    private func drawPill(_ label: String, in frame: CGRect, color: Color) {
        fill(frame, color: color, opacity: 0.14, radius: Desk.Radius.slot)
        drawText(label, in: frame, size: 9, color: color, alignment: .center)
    }

    private func drawText(_ label: String, in frame: CGRect, size: CGFloat, color: Color,
                          alignment: NSTextAlignment = .left) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: label, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold),
            .foregroundColor: NSColor(color),
            .paragraphStyle: paragraph
        ])
        let height = ceil(text.size().height)
        let line = CGRect(x: frame.minX, y: frame.midY - height / 2, width: frame.width, height: height)
        text.draw(with: line, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func rect(_ x: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(x: x, y: size.height - top - height, width: width, height: height)
    }

    private func fill(_ frame: CGRect, color: Color, opacity: CGFloat = 1, radius: CGFloat = 0) {
        NSColor(color).withAlphaComponent(opacity).setFill()
        NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).fill()
    }
}

struct ChainReorderDropOverlay: NSViewRepresentable {
    let chain: Chain
    let engine: EngineController
    let axis: Axis
    @Binding var isDropTarget: Bool

    func makeNSView(context: Context) -> DropReceiver { DropReceiver(self) }
    func updateNSView(_ view: DropReceiver, context: Context) { view.updateOwner(self) }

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
            clipsToBounds = true
            registerForDraggedTypes([ChainReorderPayload.pasteboardType])
            ChainReorderDragState.shared.registerCardView(self, for: owner.chain.id)
        }

        required init?(coder: NSCoder) { nil }

        func updateOwner(_ owner: ChainReorderDropOverlay) {
            let dragState = ChainReorderDragState.shared
            if self.owner.chain.id != owner.chain.id {
                dragState.unregisterCardView(self, for: self.owner.chain.id)
            }
            self.owner = owner
            if window != nil {
                dragState.registerCardView(self, for: owner.chain.id)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                ChainReorderDragState.shared.registerCardView(self, for: owner.chain.id)
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                ChainReorderDragState.shared.unregisterCardView(self, for: owner.chain.id)
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            owner.engine.showMode || ChainReorderDragState.shared.active == nil ? nil : super.hitTest(point)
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
            guard !owner.engine.showMode, ChainReorderDragState.shared.active != nil,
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
