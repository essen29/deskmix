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
    let title: String?
    let percent: Bool
    let scale: CGFloat

    var body: some View {
        VStack(spacing: 10 * scale) {
            Image(systemName: symbol)
                .font(.system(size: 30 * scale, weight: .medium))
            if let title {
                Text(title)
                    .font(.system(size: 11 * scale))
                    .lineLimit(1)
            }
            HStack(spacing: 8 * scale) {
                ProgressView(value: min(1, max(0, value)))
                    .progressViewStyle(.linear)
                if percent {
                    Text("\(Int((value * 100).rounded()))%")
                        .font(.system(size: 11 * scale).monospacedDigit())
                        .frame(width: 34 * scale, alignment: .trailing)
                }
            }
        }
        .padding(16 * scale)
        .frame(width: 220 * scale)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18 * scale, style: .continuous))
    }
}

/// Small non-activating overlay shown when media keys change a level.
final class HUD {
    static let shared = HUD()

    /// What the level belongs to, which decides the display the HUD appears on.
    enum Target {
        /// Volume: display chosen in Settings (main display by default).
        case volume
        /// A display's brightness: shown on that display.
        case display(CGDirectDisplayID)
    }

    weak var settings: AppSettings?

    private var panel: NSPanel?
    private var generation = 0

    func show(symbol: String, value: Double, title: String, target: Target) {
        let panel = self.panel ?? makePanel()
        self.panel = panel

        let style = settings
        let view = HUDView(symbol: symbol,
                           value: value,
                           title: style?.hudShowTitle == false ? nil : title,
                           percent: style?.hudShowPercent ?? false,
                           scale: style?.hudSize.scale ?? 1)
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        panel.setContentSize(size)

        if let frame = screen(for: target)?.visibleFrame {
            let x = frame.midX - size.width / 2
            let y: CGFloat
            switch style?.hudPosition ?? .bottom {
            case .bottom: y = frame.minY + 80
            case .center: y = frame.midY - size.height / 2
            case .top: y = frame.maxY - size.height - 40
            }
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        generation += 1
        let current = generation
        let duration = style?.hudDuration ?? 1.3
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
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

    private func screen(for target: Target) -> NSScreen? {
        func underCursor() -> NSScreen? {
            let mouse = NSEvent.mouseLocation
            return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
        }
        switch target {
        case .display(let id):
            return NSScreen.screens.first { $0.displayID == id } ?? underCursor()
        case .volume:
            switch settings?.hudScreen ?? .main {
            // screens[0] is the display with the menu bar; NSScreen.main follows keyboard focus.
            case .main: return NSScreen.screens.first
            case .cursor: return underCursor() ?? NSScreen.screens.first
            case .focus: return NSScreen.main ?? NSScreen.screens.first
            }
        }
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 110),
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

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
