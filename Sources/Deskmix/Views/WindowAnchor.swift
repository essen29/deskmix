import AppKit
import SwiftUI

/// Keeps the MenuBarExtra window glued to the menu bar when its content height changes
/// (switching tabs, expanding cards). AppKit resizes windows around their bottom-left
/// corner, so without this a shorter tab "drops" to the middle of the screen.
struct MenuBarWindowAnchor: NSViewRepresentable {
    /// Called each time the menu opens.
    var onOpen: () -> Void = {}

    func makeNSView(context: Context) -> AnchorView { AnchorView() }
    func updateNSView(_ nsView: AnchorView, context: Context) { nsView.onOpen = onOpen }

    final class AnchorView: NSView {
        var onOpen: () -> Void = {}
        private var observers: [NSObjectProtocol] = []
        /// Gap between the menu bar and the window's top, measured when the menu opens.
        private var gapBelowMenuBar: CGFloat = 0
        private var adjusting = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers.removeAll()
            guard let window else { return }

            let center = NotificationCenter.default
            // Each time the menu opens AppKit places the window correctly: measure the gap.
            observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) {
                [weak self] note in
                guard let window = note.object as? NSWindow, let screen = window.screen else { return }
                self?.onOpen()
                Self.refreshShadow(window)
                let gap = screen.visibleFrame.maxY - window.frame.maxY
                if (0...24).contains(gap) { self?.gapBelowMenuBar = gap }
            })
            // SwiftUI may also move the window after a resize, so re-pin on both.
            for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) {
                    [weak self] note in
                    guard let window = note.object as? NSWindow, window.isVisible else { return }
                    self?.pin(window)
                    Self.refreshShadow(window)
                })
            }
        }

        /// A transparent window's shadow is computed from its old shape and is not redrawn
        /// after a resize, which leaves a "glow" next to the window. Recompute it once the
        /// new content has been drawn.
        private static func refreshShadow(_ window: NSWindow) {
            DispatchQueue.main.async {
                window.displayIfNeeded()
                window.invalidateShadow()
            }
        }

        private func pin(_ window: NSWindow) {
            guard !adjusting, let screen = window.screen else { return }
            let top = screen.visibleFrame.maxY - gapBelowMenuBar
            guard abs(window.frame.maxY - top) > 0.5 else { return }
            adjusting = true
            window.setFrameOrigin(NSPoint(x: window.frame.minX, y: top - window.frame.height))
            adjusting = false
        }

        deinit {
            observers.forEach { NotificationCenter.default.removeObserver($0) }
        }
    }
}
