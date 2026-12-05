import AppKit
import ApplicationServices
import SwiftUI

@main
struct DeskmixApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuView()
                .environmentObject(appDelegate.settings)
                .environmentObject(appDelegate.displays)
                .environmentObject(appDelegate.audio)
                .environmentObject(appDelegate.audio.mixer)
        } label: {
            MenuBarLabel(settings: appDelegate.settings, audio: appDelegate.audio)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let settings: AppSettings
    let displays: DisplayManager
    let audio: AudioManager

    private let keys = MediaKeyTap()
    private var accessibilityTimer: Timer?
    private var refreshWork: DispatchWorkItem?

    override init() {
        let displayManager = DisplayManager()
        settings = AppSettings()
        displays = displayManager
        audio = AudioManager(displays: displayManager)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        displays.refresh()
        HUD.shared.settings = settings
        SettingsWindowController.shared.configure(settings: settings, audio: audio, displays: displays)

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.scheduleRefresh(after: 1)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.scheduleRefresh(after: 3)
            }
        }

        keys.handler = { [weak self] key, modifiers in
            self?.handleKey(key, modifiers: modifiers) ?? false
        }
        startKeyTap()
    }

    func applicationWillTerminate(_ notification: Notification) {
        audio.shutdown()
        CGDisplayRestoreColorSyncSettings()
    }

    // MARK: Refresh

    func scheduleRefresh(after seconds: Double) {
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.displays.refresh()
            self?.audio.reload()
        }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: Media keys

    private func startKeyTap() {
        if keys.start() {
            settings.accessibilityGranted = true
            return
        }
        // No Accessibility permission yet: ask once, then poll until granted.
        settings.requestAccessibility()
        accessibilityTimer?.invalidate()
        accessibilityTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            if AXIsProcessTrusted(), self.keys.start() {
                self.settings.accessibilityGranted = true
                timer.invalidate()
            }
        }
    }

    private func handleKey(_ key: MediaKey, modifiers: NSEvent.ModifierFlags) -> Bool {
        let fine = modifiers.contains(.option) && modifiers.contains(.shift)

        func stepped(_ value: Double, up: Bool, step: Double) -> Double {
            let snapped = (value / step).rounded() * step
            return min(1, max(0, snapped + (up ? step : -step)))
        }

        switch key {
        case .volumeUp, .volumeDown, .mute:
            // Hardware-volume outputs are left to macOS (native OSD).
            guard settings.volumeKeys else { return false }
            let title: String
            switch audio.control {
            case .software: title = audio.currentDevice?.name ?? "Volume"
            case .ddc(let item): title = item.name
            case .hardware, .none: return false
            }
            let step = fine ? 0.01 : settings.volumeStep
            switch key {
            case .mute: audio.setMuted(!audio.isMuted)
            case .volumeUp: audio.setVolume(stepped(audio.volume, up: true, step: step))
            default: audio.setVolume(stepped(audio.volume, up: false, step: step))
            }
            if settings.showHUD {
                HUD.shared.show(symbol: volumeSymbol(audio.volume, muted: audio.isMuted),
                                value: audio.isMuted ? 0 : audio.volume,
                                title: title, target: .volume)
            }
            if settings.feedbackSound, key != .mute, !audio.isMuted {
                FeedbackSound.play()
            }
            return true

        case .brightnessUp, .brightnessDown:
            guard settings.brightnessKeys else { return false }
            let chosen: [DisplayItem]
            switch settings.brightnessTarget {
            case .cursor: chosen = displays.itemUnderMouse().map { [$0] } ?? []
            case .main: chosen = displays.items.first(where: \.isMain).map { [$0] } ?? []
            case .all: chosen = displays.items
            }
            // Displays with native brightness (MacBook panel, Studio Display…) are macOS's job.
            let targets = chosen.filter { !$0.hasNativeBrightness }
            let leaveToMacOS = targets.count < chosen.count
            // The display the HUD reports: under the cursor when it is one of the targets.
            guard let lead = targets.first(where: { $0.id == displays.itemUnderMouse()?.id }) ?? targets.first else {
                return false
            }
            let step = fine ? 1.0 / 64 : settings.brightnessStep
            let current = lead.ddc != nil ? lead.brightness : lead.softwareBrightness
            let value = stepped(current, up: key == .brightnessUp, step: step)
            for item in targets { item.setBrightness(value) }
            // "All displays" with a native one among them: let the key through as well, so macOS
            // changes that display and shows its own indicator.
            if leaveToMacOS { return false }
            if settings.showHUD {
                let title = targets.count > 1 ? "All displays" : lead.name
                HUD.shared.show(symbol: "sun.max.fill", value: lead.brightness, title: title,
                                target: .display(lead.id))
            }
            return true
        }
    }
}

/// Menu bar icon, optionally with the current volume.
struct MenuBarLabel: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var audio: AudioManager

    var body: some View {
        if settings.menuBarShowVolume, let text = volumeText {
            Image(nsImage: Self.render(symbol: settings.menuBarIcon, text: text))
        } else {
            Image(systemName: settings.menuBarIcon)
        }
    }

    private var volumeText: String? {
        switch audio.control {
        case .none: return nil
        default: return audio.isMuted ? "–" : "\(Int((audio.volume * 100).rounded()))%"
        }
    }

    /// MenuBarExtra labels show only one image, so icon and text are drawn into one template image.
    private static func render(symbol: String, text: String) -> NSImage {
        let font = NSFont.menuBarFont(ofSize: 0)
        let config = NSImage.SymbolConfiguration(pointSize: font.pointSize, weight: .regular)
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) ?? NSImage()
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black])
        let textSize = string.size()
        let height = max(icon.size.height, ceil(textSize.height))
        let size = NSSize(width: ceil(icon.size.width + 4 + textSize.width), height: height)
        let image = NSImage(size: size, flipped: false) { _ in
            icon.draw(in: NSRect(x: 0, y: (height - icon.size.height) / 2, width: icon.size.width, height: icon.size.height))
            string.draw(at: NSPoint(x: icon.size.width + 4, y: (height - textSize.height) / 2))
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// The macOS volume-change sound, played on the current output.
enum FeedbackSound {
    private static let sound: NSSound? =
        NSSound(contentsOfFile: "/System/Library/LoginPlugins/BezelServices.loginPlugin/Contents/Resources/volume.aiff",
                byReference: true) ?? NSSound(named: "Pop")

    static func play() {
        guard let sound else { return }
        sound.stop()
        sound.play()
    }
}
