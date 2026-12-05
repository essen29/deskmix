import AppKit
import SwiftUI

struct MenuView: View {
    @EnvironmentObject var audio: AudioManager
    @EnvironmentObject var displays: DisplayManager
    @EnvironmentObject var settings: AppSettings

    @AppStorage("menuTab") private var tab: MenuTab = .devices

    enum MenuTab: String {
        case devices, mixer
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if AudioManager.softwareAvailable {
                Picker("", selection: $tab) {
                    Text("Audio & Displays").tag(MenuTab.devices)
                    Text("Mixer").tag(MenuTab.mixer)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            // Both tabs stay in the layout (the hidden one invisible), so the window keeps the
            // height of the taller tab and does not resize when switching.
            ZStack(alignment: .top) {
                tabPage(.devices) { devicesTab }
                if AudioManager.softwareAvailable {
                    tabPage(.mixer) { MixerSection() }
                }
            }

            Divider()
            bottomBar
        }
        .padding(12)
        .frame(width: 340)
        .background(MenuBarWindowAnchor())
    }

    private func tabPage<Content: View>(_ page: MenuTab, @ViewBuilder content: () -> Content) -> some View {
        let visible = tab == page || (page == .devices && !AudioManager.softwareAvailable)
        return VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .accessibilityHidden(!visible)
    }

    @ViewBuilder
    private var devicesTab: some View {
        AudioSection()

        if displays.items.isEmpty {
            Text("No displays detected.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        ForEach(displays.items) { item in
            DisplayCard(item: item)
        }

        Divider()
        footer
    }

    private var bottomBar: some View {
        HStack {
            Button("Refresh") {
                displays.refresh()
                audio.reload()
            }
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .controlSize(.small)
        .font(.caption)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Volume keys also work for HDMI/DP", isOn: $settings.volumeKeys)
            Toggle("Brightness keys control the display under the cursor", isOn: $settings.brightnessKeys)
            Toggle("Switch to headphones when they connect", isOn: $audio.autoSwitch)
            Toggle("Show level indicator (HUD)", isOn: $settings.showHUD)
            Toggle("Launch at login", isOn: Binding(
                get: { settings.launchAtLogin },
                set: { settings.setLaunchAtLogin($0) }
            ))

            if !settings.accessibilityGranted && (settings.volumeKeys || settings.brightnessKeys) {
                Button {
                    settings.requestAccessibility()
                } label: {
                    Label("Grant Accessibility permission (for keys)", systemImage: "exclamationmark.triangle")
                }
                .buttonStyle(.link)
                Text("If the app is already in the Accessibility list but keys do not work: remove it (−) and add it again. This can happen after a rebuild.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

        }
        .toggleStyle(.switch)
        .controlSize(.mini)
        .font(.caption)
    }
}
