import SwiftUI

struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
    }
}

struct SliderRow: View {
    let title: String
    let icon: String
    @Binding var value: Double
    var muted: Bool = false
    var onIconTap: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(muted ? "muted" : "\(Int((value * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Button {
                    onIconTap?()
                } label: {
                    Image(systemName: icon)
                        .frame(width: 18)
                }
                .buttonStyle(.borderless)
                .disabled(onIconTap == nil)
                .help(onIconTap == nil ? "" : "Mute / unmute")

                Slider(value: $value, in: 0...1)
                    .controlSize(.small)
            }
        }
    }
}

struct MenuRow<Trailing: View>: View {
    let title: String
    let icon: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .frame(width: 18)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.callout)
            Spacer(minLength: 8)
            trailing
        }
    }
}
