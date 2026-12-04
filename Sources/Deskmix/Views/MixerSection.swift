import AppKit
import SwiftUI

/// Mixer tab: master volume of the current output plus per-app volume (macOS 14.2+).
struct MixerSection: View {
    @EnvironmentObject var mixer: AppMixer

    var body: some View {
        MasterVolumeCard()

        Card {
            HStack {
                Image(systemName: "slider.horizontal.3")
                Text("Apps")
                    .font(.headline)
            }

            if mixer.apps.isEmpty {
                Text("No app is playing audio right now.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(mixer.apps.enumerated()), id: \.element.id) { index, app in
                        if index > 0 {
                            Divider()
                                .padding(.leading, 34)
                        }
                        AppRow(app: app)
                            .padding(.vertical, 8)
                    }
                }
            }
            if mixer.appTapFailed {
                Text("Could not control some apps. Check the system audio recording permission.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Master volume of the current output, whatever controls it.
private struct MasterVolumeCard: View {
    @EnvironmentObject var audio: AudioManager

    var body: some View {
        Card {
            HStack(spacing: 6) {
                Image(systemName: audio.currentDevice?.symbol ?? "speaker.wave.2")
                Text(audio.currentDevice?.name ?? "No output")
                    .font(.headline)
                    .lineLimit(1)
            }
            switch audio.control {
            case .hardware, .software:
                SliderRow(
                    title: "Master volume (\(audio.control.label))",
                    icon: volumeSymbol(audio.volume, muted: audio.isMuted),
                    value: Binding(get: { audio.volume }, set: { audio.setVolume($0) }),
                    muted: audio.isMuted,
                    onIconTap: { audio.setMuted(!audio.isMuted) }
                )
            case .ddc(let item):
                DDCVolumeRow(item: item, title: "Master volume (monitor, DDC)")
            case .none:
                Text("This output has no volume control.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct AppRow: View {
    @EnvironmentObject var mixer: AppMixer
    let app: MixerApp

    var body: some View {
        HStack(spacing: 10) {
            icon
                .frame(width: 24, height: 24)
                .opacity(app.isPlaying ? 1 : 0.5)

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(app.name)
                        .font(.caption)
                        .lineLimit(1)
                    Spacer()
                    Text(app.muted ? "muted" : "\(Int((app.volume * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Button {
                        mixer.setMuted(app, !app.muted)
                    } label: {
                        Image(systemName: volumeSymbol(app.volume, muted: app.muted))
                            .frame(width: 16)
                    }
                    .buttonStyle(.borderless)
                    .help("Mute / unmute")

                    Slider(value: Binding(get: { app.volume }, set: { mixer.setVolume(app, $0) }), in: 0...1)
                        .controlSize(.mini)
                }
            }
        }
        .contextMenu {
            Button("Reset to 100%") { mixer.reset(app) }
        }
    }

    @ViewBuilder
    private var icon: some View {
        if let path = app.iconPath {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable()
        } else {
            Image(systemName: "app")
                .foregroundStyle(.secondary)
        }
    }
}
