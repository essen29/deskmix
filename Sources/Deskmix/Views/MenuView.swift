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
        .frame(width: settings.menuWidth.points)
        .background(MenuBarWindowAnchor(onOpen: menuOpened))
    }

    private func menuOpened() {
        applyStartTab()
        // Brightness of built-in/Apple displays may have changed through macOS itself.
        displays.items.forEach { $0.readNativeBrightness() }
    }

    private func applyStartTab() {
        switch settings.startTab {
        case .last: break
        case .devices: tab = .devices
        case .mixer: tab = .mixer
        }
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

        if settings.showDisplays {
            if displays.items.isEmpty {
                Text("No displays detected.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(displays.items) { item in
                DisplayCard(item: item)
            }
        }

        accessibilityHint
    }

    private var bottomBar: some View {
        HStack {
            Button("Refresh") {
                displays.refresh()
                audio.reload()
            }
            Spacer()
            Button("Settings…") { SettingsWindowController.shared.show() }
                .keyboardShortcut(",")
            Button("Quit") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .controlSize(.small)
        .font(.caption)
    }

    @ViewBuilder
    private var accessibilityHint: some View {
        if !settings.accessibilityGranted && (settings.volumeKeys || settings.brightnessKeys) {
            VStack(alignment: .leading, spacing: 6) {
                Divider()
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
            .font(.caption)
        }
    }
}
