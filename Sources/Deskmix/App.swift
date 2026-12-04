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
            Image(systemName: "speaker.wave.2.circle")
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
        let isVolume = key == .volumeUp || key == .volumeDown || key == .mute
        // Volume: 5% per press (1% with Option+Shift). Brightness: macOS-like 1/16 (1/64).
        let step = isVolume ? (fine ? 0.01 : 0.05) : (fine ? 1.0 / 64 : 1.0 / 16)

        func stepped(_ value: Double, up: Bool) -> Double {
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
            switch key {
            case .mute: audio.setMuted(!audio.isMuted)
            case .volumeUp: audio.setVolume(stepped(audio.volume, up: true))
            default: audio.setVolume(stepped(audio.volume, up: false))
            }
            if settings.showHUD {
                HUD.shared.show(symbol: volumeSymbol(audio.volume, muted: audio.isMuted),
                                value: audio.isMuted ? 0 : audio.volume,
                                title: title)
            }
            return true

        case .brightnessUp, .brightnessDown:
            guard settings.brightnessKeys, let item = displays.itemUnderMouse() else { return false }
            let current = item.ddc != nil ? item.brightness : item.softwareBrightness
            item.setBrightness(stepped(current, up: key == .brightnessUp))
            if settings.showHUD {
                HUD.shared.show(symbol: "sun.max.fill", value: item.brightness, title: item.name)
            }
            return true
        }
    }
}
