import AppKit
import SwiftUI

func volumeSymbol(_ value: Double, muted: Bool) -> String {
    if muted || value <= 0.001 { return "speaker.slash.fill" }
    if value < 0.34 { return "speaker.wave.1.fill" }
    if value < 0.67 { return "speaker.wave.2.fill" }
    return "speaker.wave.3.fill"
}

struct HUDView: View {
    let symbol: String
    let value: Double
    let title: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .medium))
            Text(title)
                .font(.caption)
                .lineLimit(1)
            ProgressView(value: min(1, max(0, value)))
                .progressViewStyle(.linear)
        }
        .padding(16)
        .frame(width: 220, height: 110)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Small non-activating overlay shown when media keys change a level.
final class HUD {
    static let shared = HUD()

    private var panel: NSPanel?
    private var generation = 0
    private let size = NSSize(width: 220, height: 110)

    func show(symbol: String, value: Double, title: String) {
        let panel = self.panel ?? makePanel()
        self.panel = panel

        let host = NSHostingView(rootView: HUDView(symbol: symbol, value: value, title: title))
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.minY + 80))
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        generation += 1
        let current = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { [weak self] in
            guard let self, self.generation == current else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.3
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                guard let self, self.generation == current else { return }
                panel.orderOut(nil)
            })
        }
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered,
                        defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        return p
    }
}
