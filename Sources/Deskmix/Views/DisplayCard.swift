import SwiftUI

struct DisplayCard: View {
    @ObservedObject var item: DisplayItem
    @EnvironmentObject var displays: DisplayManager
    @EnvironmentObject var settings: AppSettings
    @State private var expanded = false

    var body: some View {
        Card {
            header

            SliderRow(
                title: brightnessTitle,
                icon: "sun.max",
                value: Binding(get: { item.brightness }, set: { item.setBrightness($0) })
            )

            if item.ddc != nil && settings.showMonitorVolume {
                DDCVolumeRow(item: item, title: "Monitor volume (DDC)")
            }

            if expanded {
                details
            }

            if settings.showDDCStatus {
                Text(item.ddcStatus.label)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var brightnessTitle: String {
        if item.hasNativeBrightness { return "Brightness" }
        return item.ddc != nil ? "Brightness (DDC)" : "Brightness (software)"
    }

    private var header: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "display")
                Text(item.name)
                    .font(.headline)
                    .lineLimit(1)
                if item.isMain {
                    Text("main")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.secondary.opacity(0.2)))
                }
                Spacer()
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var details: some View {
        if item.ddc != nil {
            SliderRow(
                title: "Contrast (DDC)",
                icon: "circle.lefthalf.filled",
                value: Binding(get: { item.contrast }, set: { item.setContrast($0) })
            )
        }

        Divider()

        MenuRow(title: "Resolution", icon: "aspectratio") {
            Menu(item.currentMode?.label ?? "—") {
                ForEach(item.modes) { mode in
                    Button {
                        displays.setMode(item, mode)
                    } label: {
                        if mode.id == item.currentModeID {
                            Label(mode.label, systemImage: "checkmark")
                        } else {
                            Text(mode.label)
                        }
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }

        if item.ddc != nil {
            MenuRow(title: "Input source", icon: "rectangle.connected.to.line.below") {
                Menu(InputSource.name(for: item.inputSource)) {
                    ForEach(InputSource.all) { source in
                        Button {
                            item.setInput(source.code)
                        } label: {
                            if source.code == item.inputSource {
                                Label(source.name, systemImage: "checkmark")
                            } else {
                                Text(source.name)
                            }
                        }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }

        let others = displays.items.filter { $0.id != item.id }
        if !others.isEmpty {
            MenuRow(title: "Mirror", icon: "rectangle.on.rectangle") {
                Menu(mirrorLabel(others)) {
                    Button("Off") { displays.mirror(item, of: nil) }
                    ForEach(others) { other in
                        Button("Mirror \(other.name)") { displays.mirror(item, of: other) }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }

        HStack {
            Button("Set as main display") { displays.makeMain(item) }
                .disabled(item.isMain)
            Spacer()
            if item.ddc != nil {
                Button("Read DDC") { item.readDDC() }
            }
        }
        .controlSize(.small)
    }

    private func mirrorLabel(_ others: [DisplayItem]) -> String {
        let master = item.mirrorMaster
        guard master != nullDisplayID else { return "Off" }
        return others.first { $0.id == master }?.name ?? "On"
    }
}
