import SwiftUI

struct RackEmptyArea: NSViewRepresentable {
    let focus: RackFocus
    let occupied: CGRect
    let add: () -> Void

    final class Background: NSView {
        override var isFlipped: Bool { true }
        var occupied = CGRect.zero
        var add: (() -> Void)?
        weak var focus: RackFocus?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            focus?.rack = window
            DispatchQueue.main.async { [weak focus] in focus?.update() }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard !occupied.contains(convert(point, from: superview)),
                  let event = NSApp.currentEvent, event.type == .leftMouseDown,
                  event.clickCount == 2, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty
            else { return nil }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            guard event.type == .leftMouseDown, event.clickCount == 2,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty else { return }
            add?()
        }
    }

    func makeNSView(context: Context) -> Background {
        let view = Background()
        view.focus = focus
        return view
    }

    func updateNSView(_ view: Background, context: Context) { view.add = add }
}
