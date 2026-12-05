import AppKit
import SwiftUI

/// Owns the Settings window (an accessory app has no Settings scene menu item to open it).
final class SettingsWindowController {
    static let shared = SettingsWindowController()

    private var window: NSWindow?
    private weak var settings: AppSettings?
    private weak var audio: AudioManager?
    private weak var displays: DisplayManager?

    func configure(settings: AppSettings, audio: AudioManager, displays: DisplayManager) {
        self.settings = settings
        self.audio = audio
        self.displays = displays
    }

    func show() {
        if window == nil, let settings, let audio, let displays {
            let root = SettingsView()
                .environmentObject(settings)
                .environmentObject(audio)
                .environmentObject(audio.mixer)
                .environmentObject(displays)
            let window = NSWindow(contentViewController: NSHostingController(rootView: root))
            window.title = "Deskmix Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 680, height: 500))
            window.center()
            self.window = window
        }
        if #available(macOS 14, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        window?.makeKeyAndOrderFront(nil)
    }
}

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, keys, hud, audio, mixer, displays
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .keys: return "Keyboard"
        case .hud: return "Level indicator"
        case .audio: return "Audio"
        case .mixer: return "Mixer"
        case .displays: return "Displays"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .keys: return "keyboard"
        case .hud: return "rectangle.inset.filled"
        case .audio: return "hifispeaker"
        case .mixer: return "slider.horizontal.3"
        case .displays: return "display.2"
        }
    }

    static var visible: [SettingsPane] {
        allCases.filter { $0 != .mixer || AudioManager.softwareAvailable }
    }
}

struct SettingsView: View {
    @State private var pane: SettingsPane = .general

    var body: some View {
        HStack(spacing: 0) {
            List(SettingsPane.visible, selection: $pane) { pane in
                Label(pane.title, systemImage: pane.symbol)
                    .tag(pane)
            }
            .listStyle(.sidebar)
            .frame(width: 180)

            Divider()

            Group {
                switch pane {
                case .general: GeneralPane()
                case .keys: KeysPane()
                case .hud: HUDPane()
                case .audio: AudioPane()
                case .mixer: MixerPane()
                case .displays: DisplaysPane()
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 680, height: 500)
    }
}

// MARK: Panes

private struct GeneralPane: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: Binding(
                    get: { settings.launchAtLogin },
                    set: { settings.setLaunchAtLogin($0) }
                ))
            }
            Section("Menu bar") {
                LabeledContent("Icon") {
                    HStack(spacing: 4) {
                        ForEach(AppSettings.menuBarIcons, id: \.self) { symbol in
                            Button {
                                settings.menuBarIcon = symbol
                            } label: {
                                Image(systemName: symbol)
                                    .frame(width: 26, height: 22)
                                    .background(
                                        RoundedRectangle(cornerRadius: 5)
                                            .fill(settings.menuBarIcon == symbol ? Color.accentColor.opacity(0.25) : Color.clear)
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Toggle("Show volume next to the icon", isOn: $settings.menuBarShowVolume)
            }
            Section("Menu") {
                Picker("Open on tab", selection: $settings.startTab) {
                    ForEach(StartTab.allCases) { Text($0.label).tag($0) }
                }
                Picker("Width", selection: $settings.menuWidth) {
                    ForEach(MenuWidth.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        }
    }
}

private struct KeysPane: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Toggle("Volume keys and knobs also work for HDMI/DP", isOn: $settings.volumeKeys)
                Picker("Volume step", selection: $settings.volumeStep) {
                    ForEach(AppSettings.volumeSteps, id: \.0) { Text($0.1).tag($0.0) }
                }
                .disabled(!settings.volumeKeys)
                Toggle("Play a sound when the volume changes", isOn: $settings.feedbackSound)
                    .disabled(!settings.volumeKeys)
            } header: {
                Text("Volume")
            } footer: {
                Text("Outputs with their own volume (Bluetooth, USB, built-in) are left to macOS. Option+Shift changes by 1%.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Brightness keys control external displays", isOn: $settings.brightnessKeys)
                Picker("Brightness step", selection: $settings.brightnessStep) {
                    ForEach(AppSettings.brightnessSteps, id: \.0) { Text($0.1).tag($0.0) }
                }
                .disabled(!settings.brightnessKeys)
                Picker("Change", selection: $settings.brightnessTarget) {
                    ForEach(BrightnessTarget.allCases) { Text($0.label).tag($0) }
                }
                .disabled(!settings.brightnessKeys)
            } header: {
                Text("Brightness")
            } footer: {
                Text("Option+Shift changes by a quarter step.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Permission") {
                if settings.accessibilityGranted {
                    Label("Accessibility permission granted", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Label("Keys need the Accessibility permission", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Button("Grant permission…") { settings.requestAccessibility() }
                }
            }
        }
    }
}

private struct HUDPane: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Toggle("Show the level indicator", isOn: $settings.showHUD)
            } footer: {
                Text("Shown when keys change the volume or brightness and macOS does not show its own.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Look") {
                Picker("Volume indicator on", selection: $settings.hudScreen) {
                    ForEach(HUDScreen.allCases) { Text($0.label).tag($0) }
                }
                Picker("Position", selection: $settings.hudPosition) {
                    ForEach(HUDPosition.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Size", selection: $settings.hudSize) {
                    ForEach(HUDSize.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                LabeledContent("Stays visible") {
                    HStack {
                        Slider(value: $settings.hudDuration, in: 0.5...4, step: 0.25)
                            .frame(width: 180)
                        Text(String(format: "%.2g s", settings.hudDuration))
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                Toggle("Show device or display name", isOn: $settings.hudShowTitle)
                Toggle("Show percentage", isOn: $settings.hudShowPercent)
            }
            .disabled(!settings.showHUD)
            Section {
                Button("Show preview") {
                    HUD.shared.show(symbol: "speaker.wave.2.fill", value: 0.45, title: "Preview", target: .volume)
                }
                .disabled(!settings.showHUD)
            }
        }
    }
}

private struct AudioPane: View {
    @EnvironmentObject var audio: AudioManager

    var body: some View {
        Form {
            if AudioManager.softwareAvailable {
                Section {
                    Toggle("Software volume for HDMI/DisplayPort outputs", isOn: $audio.preferSoftware)
                } footer: {
                    Text("Turns the sound down inside the Mac, so the monitor does not show its on-screen menu. Off: the volume is changed in the monitor over DDC.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Headphones") {
                Toggle("Switch to headphones when they connect", isOn: $audio.autoSwitch)
                Toggle("Go back to the previous output when they disconnect", isOn: $audio.autoSwitchBack)
                    .disabled(!audio.autoSwitch)
            }
        }
    }
}

private struct MixerPane: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var mixer: AppMixer

    var body: some View {
        Form {
            Section("List") {
                Toggle("Show only apps that are playing right now", isOn: $settings.mixerOnlyPlaying)
                Picker("Order", selection: $settings.mixerSort) {
                    ForEach(MixerSort.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Section {
                if settings.hiddenMixerApps.isEmpty {
                    Text("No hidden apps. Right-click an app in the mixer to hide it.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(settings.hiddenMixerApps.sorted { $0.value < $1.value }, id: \.key) { key, name in
                        HStack {
                            Text(name)
                            Spacer()
                            Button("Show") { settings.hiddenMixerApps[key] = nil }
                        }
                    }
                }
            } header: {
                Text("Hidden apps")
            } footer: {
                Text("A hidden app keeps its saved volume and output.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Button("Reset all apps to 100% and system output", role: .destructive) {
                    mixer.resetAll()
                }
            }
        }
    }
}

private struct DisplaysPane: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        Form {
            Section("Menu") {
                Toggle("Show displays in the menu", isOn: $settings.showDisplays)
                Toggle("Show monitor volume (DDC) on display cards", isOn: $settings.showMonitorVolume)
                    .disabled(!settings.showDisplays)
                Toggle("Show DDC status line", isOn: $settings.showDDCStatus)
                    .disabled(!settings.showDisplays)
            }
        }
    }
}
