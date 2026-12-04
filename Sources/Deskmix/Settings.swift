import ApplicationServices
import Foundation
import ServiceManagement

final class AppSettings: ObservableObject {
    @Published var volumeKeys: Bool {
        didSet { UserDefaults.standard.set(volumeKeys, forKey: "volumeKeys") }
    }
    @Published var brightnessKeys: Bool {
        didSet { UserDefaults.standard.set(brightnessKeys, forKey: "brightnessKeys") }
    }
    @Published var showHUD: Bool {
        didSet { UserDefaults.standard.set(showHUD, forKey: "showHUD") }
    }
    @Published private(set) var launchAtLogin: Bool
    @Published var accessibilityGranted: Bool

    init() {
        let d = UserDefaults.standard
        volumeKeys = d.object(forKey: "volumeKeys") as? Bool ?? true
        brightnessKeys = d.object(forKey: "brightnessKeys") as? Bool ?? true
        showHUD = d.object(forKey: "showHUD") as? Bool ?? true
        launchAtLogin = SMAppService.mainApp.status == .enabled
        accessibilityGranted = AXIsProcessTrusted()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("[MAC] launch at login error: %@", error.localizedDescription)
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    /// Shows the system Accessibility prompt if not yet granted.
    func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        accessibilityGranted = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }
}
