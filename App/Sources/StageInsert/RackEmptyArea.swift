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
            let local = convert(point, from: superview)
            guard bounds.contains(local), !occupied.contains(local) else { return nil }
            return self
        }

        override func mouseDown(with event: NSEvent) {
            let local = convert(event.locationInWindow, from: nil)
            guard !occupied.contains(local) else { return }
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard modifiers.isEmpty else { return }
            if event.clickCount == 1 {
                window?.makeFirstResponder(nil)
            } else if event.clickCount == 2 {
                add?()
            }
        }
    }

    func makeNSView(context: Context) -> Background {
        let view = Background()
        view.focus = focus
        view.occupied = occupied
        view.add = add
        return view
    }

    func updateNSView(_ view: Background, context: Context) {
        view.occupied = occupied
        view.add = add
    }
}
