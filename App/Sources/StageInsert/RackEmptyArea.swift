import SwiftUI

struct RackEmptyArea: NSViewRepresentable {
    let focus: RackFocus
    let occupied: CGRect
    let clearSelection: () -> Void
    let add: () -> Void

    final class Background: NSView {
        override var isFlipped: Bool { true }
        var occupied = CGRect.zero
        var add: (() -> Void)?
        var clearSelection: (() -> Void)?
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

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            let local = convert(event.locationInWindow, from: nil)
            guard !occupied.contains(local) else { return }
            let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control, .function])
            if event.clickCount == 1 {
                window?.makeFirstResponder(nil)
                clearSelection?()
            } else if event.clickCount == 2, modifiers.isEmpty {
                add?()
            }
        }
    }

    func makeNSView(context: Context) -> Background {
        let view = Background()
        view.focus = focus
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: Background, context: Context) {
        view.occupied = occupied
        view.clearSelection = clearSelection
        view.add = add
    }
}
