import AppKit
import SwiftUI

struct AudioSection: View {
    @EnvironmentObject var audio: AudioManager
    @EnvironmentObject var displays: DisplayManager
    @State private var showDevices = true

    var body: some View {
        Card {
            HStack {
                Image(systemName: "hifispeaker.2.fill")
                Text("Audio")
                    .font(.headline)
                Spacer()
                Button {
                    audio.reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh device list")
            }

            volumeRow

            if let device = audio.currentDevice, !audio.isHardware {
                if AudioManager.softwareAvailable {
                    modePicker
                }
                if audio.preferSoftware && audio.softwareFailed {
                    Text("Could not start software volume – using the monitor's DDC instead.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !audio.preferSoftware || audio.softwareFailed {
                    mappingPicker(for: device)
                }
            }

            Divider()

            Button {
                withAnimation(.easeInOut(duration: 0.15)) { showDevices.toggle() }
            } label: {
                HStack {
                    Text("Output: \(audio.currentDevice?.name ?? "none")")
                        .font(.callout)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: showDevices ? "chevron.up" : "chevron.down")
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showDevices {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(audio.devices) { device in
                        deviceRow(device)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var volumeRow: some View {
        switch audio.control {
        case .hardware:
            SliderRow(
                title: "Volume (hardware)",
                icon: volumeSymbol(audio.hwVolume, muted: audio.hwMuted),
                value: Binding(get: { audio.hwVolume }, set: { audio.setVolume($0) }),
                muted: audio.hwMuted,
                onIconTap: { audio.setMuted(!audio.hwMuted) }
            )
        case .software:
            SliderRow(
                title: "Volume (software)",
                icon: volumeSymbol(audio.softVolume, muted: audio.softMuted),
                value: Binding(get: { audio.softVolume }, set: { audio.setVolume($0) }),
                muted: audio.softMuted,
                onIconTap: { audio.setMuted(!audio.softMuted) }
            )
            VStack(alignment: .leading, spacing: 4) {
                Text("100% is the level set on the monitor (\"Monitor volume\" slider below). No sound? Grant the system audio recording permission.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open permission settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.link)
                .font(.caption2)
            }
        case .ddc(let item):
            DDCVolumeRow(item: item, title: "Volume – via monitor (DDC)")
        case .none:
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "speaker.slash")
                    .foregroundStyle(.secondary)
                Text("This output has no volume control. If it is a monitor, pick it below (requires DDC/CI).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var modePicker: some View {
        Picker(selection: $audio.preferSoftware) {
            Text("Software").tag(true)
            Text("Monitor (DDC)").tag(false)
        } label: {
            Text("Control")
                .font(.caption)
        }
        .pickerStyle(.segmented)
        .controlSize(.small)
    }

    private func mappingPicker(for device: AudioDevice) -> some View {
        let ddcDisplays = displays.items.filter { $0.ddc != nil }
        return Picker(selection: Binding(
            get: { audio.mappedDisplayKey(for: device) ?? "auto" },
            set: { audio.setMapping(for: device, displayKey: $0 == "auto" ? nil : $0) }
        )) {
            Text("Automatic").tag("auto")
            ForEach(ddcDisplays) { item in
                Text(item.name).tag(item.persistentKey)
            }
        } label: {
            Text("Control via monitor")
                .font(.caption)
        }
        .pickerStyle(.menu)
        .controlSize(.small)
    }

    private func deviceRow(_ device: AudioDevice) -> some View {
        Button {
            audio.select(device)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: device.symbol)
                    .frame(width: 20)
                Text(device.name)
                    .lineLimit(1)
                Spacer()
                if device.id == audio.currentID {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.vertical, 3)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(device.id == audio.currentID ? Color.accentColor.opacity(0.12) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Volume row bound to a monitor's DDC volume (observes the display directly).
struct DDCVolumeRow: View {
    @ObservedObject var item: DisplayItem
    let title: String

    var body: some View {
        SliderRow(
            title: title,
            icon: volumeSymbol(item.volume, muted: item.muted),
            value: Binding(get: { item.volume }, set: { item.setVolume($0) }),
            muted: item.muted,
            onIconTap: { item.setMuted(!item.muted) }
        )
    }
}
