import ApplicationServices
import Foundation
import ServiceManagement

/// Where the volume HUD appears.
enum HUDScreen: String, CaseIterable, Identifiable {
    case main, cursor, focus
    var id: String { rawValue }
    var label: String {
        switch self {
        case .main: return "Main display (with the menu bar)"
        case .cursor: return "Display under the cursor"
        case .focus: return "Display with the active window"
        }
    }
}

enum HUDPosition: String, CaseIterable, Identifiable {
    case bottom, center, top
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

enum HUDSize: String, CaseIterable, Identifiable {
    case small, standard, large
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var scale: CGFloat {
        switch self {
        case .small: return 0.8
        case .standard: return 1
        case .large: return 1.3
        }
    }
}

/// Which displays the brightness keys change.
enum BrightnessTarget: String, CaseIterable, Identifiable {
    case cursor, main, all
    var id: String { rawValue }
    var label: String {
        switch self {
        case .cursor: return "Display under the cursor"
        case .main: return "Main display"
        case .all: return "All displays together"
        }
    }
}

/// Tab shown when the menu opens.
enum StartTab: String, CaseIterable, Identifiable {
    case last, devices, mixer
    var id: String { rawValue }
    var label: String {
        switch self {
        case .last: return "Last used"
        case .devices: return "Audio & Displays"
        case .mixer: return "Mixer"
        }
    }
}

enum MenuWidth: String, CaseIterable, Identifiable {
    case compact, standard, wide
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var points: CGFloat {
        switch self {
        case .compact: return 310
        case .standard: return 340
        case .wide: return 400
        }
    }
}

enum MixerSort: String, CaseIterable, Identifiable {
    case name, playingFirst
    var id: String { rawValue }
    var label: String { self == .name ? "By name" : "Playing first" }
}

final class AppSettings: ObservableObject {
    private let d = UserDefaults.standard

    // MARK: Keys
    @Published var volumeKeys: Bool { didSet { d.set(volumeKeys, forKey: "volumeKeys") } }
    @Published var brightnessKeys: Bool { didSet { d.set(brightnessKeys, forKey: "brightnessKeys") } }
    /// Volume change per key press (0...1).
    @Published var volumeStep: Double { didSet { d.set(volumeStep, forKey: "volumeStep") } }
    /// Brightness change per key press (0...1).
    @Published var brightnessStep: Double { didSet { d.set(brightnessStep, forKey: "brightnessStep") } }
    @Published var brightnessTarget: BrightnessTarget { didSet { d.set(brightnessTarget.rawValue, forKey: "brightnessTarget") } }
    /// Plays the macOS volume "pop" after a volume key press.
    @Published var feedbackSound: Bool { didSet { d.set(feedbackSound, forKey: "feedbackSound") } }

    // MARK: HUD
    @Published var showHUD: Bool { didSet { d.set(showHUD, forKey: "showHUD") } }
    @Published var hudScreen: HUDScreen { didSet { d.set(hudScreen.rawValue, forKey: "hudScreen") } }
    @Published var hudPosition: HUDPosition { didSet { d.set(hudPosition.rawValue, forKey: "hudPosition") } }
    @Published var hudSize: HUDSize { didSet { d.set(hudSize.rawValue, forKey: "hudSize") } }
    /// Seconds the HUD stays fully visible.
    @Published var hudDuration: Double { didSet { d.set(hudDuration, forKey: "hudDuration") } }
    @Published var hudShowTitle: Bool { didSet { d.set(hudShowTitle, forKey: "hudShowTitle") } }
    @Published var hudShowPercent: Bool { didSet { d.set(hudShowPercent, forKey: "hudShowPercent") } }

    // MARK: Menu bar and menu
    @Published var menuBarIcon: String { didSet { d.set(menuBarIcon, forKey: "menuBarIcon") } }
    @Published var menuBarShowVolume: Bool { didSet { d.set(menuBarShowVolume, forKey: "menuBarShowVolume") } }
    @Published var startTab: StartTab { didSet { d.set(startTab.rawValue, forKey: "startTab") } }
    @Published var menuWidth: MenuWidth { didSet { d.set(menuWidth.rawValue, forKey: "menuWidth") } }

    // MARK: Displays
    @Published var showDisplays: Bool { didSet { d.set(showDisplays, forKey: "showDisplays") } }
    @Published var showMonitorVolume: Bool { didSet { d.set(showMonitorVolume, forKey: "showMonitorVolume") } }
    @Published var showDDCStatus: Bool { didSet { d.set(showDDCStatus, forKey: "showDDCStatus") } }

    // MARK: Mixer
    @Published var mixerOnlyPlaying: Bool { didSet { d.set(mixerOnlyPlaying, forKey: "mixerOnlyPlaying") } }
    @Published var mixerSort: MixerSort { didSet { d.set(mixerSort.rawValue, forKey: "mixerSort") } }
    /// Apps hidden from the mixer list: app key -> name (their saved volume still applies).
    @Published var hiddenMixerApps: [String: String] { didSet { d.set(hiddenMixerApps, forKey: "hiddenMixerApps") } }

    @Published private(set) var launchAtLogin: Bool
    @Published var accessibilityGranted: Bool

    static let volumeSteps: [(Double, String)] = [(0.01, "1%"), (0.02, "2%"), (0.05, "5%"), (1.0 / 16, "6.25% (macOS)"), (0.1, "10%")]
    static let brightnessSteps: [(Double, String)] = [(1.0 / 32, "3%"), (0.05, "5%"), (1.0 / 16, "6.25% (macOS)"), (0.1, "10%")]
    static let menuBarIcons = ["speaker.wave.2.circle", "speaker.wave.2.fill", "hifispeaker.fill",
                               "slider.horizontal.3", "dial.medium", "music.note", "headphones", "display"]

    init() {
        let d = UserDefaults.standard
        func bool(_ key: String, _ fallback: Bool) -> Bool { d.object(forKey: key) as? Bool ?? fallback }
        func double(_ key: String, _ fallback: Double) -> Double { d.object(forKey: key) as? Double ?? fallback }
        func choice<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            d.string(forKey: key).flatMap(T.init(rawValue:)) ?? fallback
        }

        volumeKeys = bool("volumeKeys", true)
        brightnessKeys = bool("brightnessKeys", true)
        volumeStep = double("volumeStep", 0.05)
        brightnessStep = double("brightnessStep", 1.0 / 16)
        brightnessTarget = choice("brightnessTarget", BrightnessTarget.cursor)
        feedbackSound = bool("feedbackSound", false)

        showHUD = bool("showHUD", true)
        hudScreen = choice("hudScreen", HUDScreen.main)
        hudPosition = choice("hudPosition", HUDPosition.bottom)
        hudSize = choice("hudSize", HUDSize.standard)
        hudDuration = double("hudDuration", 1.3)
        hudShowTitle = bool("hudShowTitle", true)
        hudShowPercent = bool("hudShowPercent", false)

        menuBarIcon = d.string(forKey: "menuBarIcon") ?? "speaker.wave.2.circle"
        menuBarShowVolume = bool("menuBarShowVolume", false)
        startTab = choice("startTab", StartTab.last)
        menuWidth = choice("menuWidth", MenuWidth.standard)

        showDisplays = bool("showDisplays", true)
        showMonitorVolume = bool("showMonitorVolume", true)
        showDDCStatus = bool("showDDCStatus", true)

        mixerOnlyPlaying = bool("mixerOnlyPlaying", false)
        mixerSort = choice("mixerSort", MixerSort.name)
        hiddenMixerApps = d.dictionary(forKey: "hiddenMixerApps") as? [String: String] ?? [:]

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
