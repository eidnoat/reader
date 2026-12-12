import SwiftUI

/// Compact slider row in the style of Apple Books' reading settings: a small icon and a
/// small label, the slider itself, and the current value at the end.
///
/// Rows in these panels used to be full-width steppers with a body-size label, which made
/// a page of settings read like a form. A slider plus a caption-size label keeps the whole
/// set scannable, and the label no longer competes with the control for attention.
struct IconSliderRow: View {
    let systemImage: String
    let title: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 0.01

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(width: 16)
                Text(title)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer(minLength: 8)
                Text(valueText)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
            }
            Slider(value: $value, in: range, step: step)
                .controlSize(.small)
                .tint(.secondary)
        }
        .padding(.vertical, 2)
    }
}

/// One theme swatch drawn as a mini page: an "Aa" sample over the theme's own colours.
///
/// A grid of these communicates a theme far faster than a list of names, which is how
/// Apple Books presents its themes.
struct ThemeSwatch: View {
    let name: String
    let bgHex: String
    let fgHex: String
    let isSelected: Bool
    var isCustom: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack(alignment: .topTrailing) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(hex: bgHex, fallback: .white))
                        .frame(height: 58)
                        .overlay(
                            Text("Aa")
                                .font(.system(size: 19, weight: .medium))
                                .foregroundColor(Color(hex: fgHex, fallback: .black))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(
                                    isSelected ? Color.accentColor : Color.secondary.opacity(0.25),
                                    lineWidth: isSelected ? 2 : 1
                                )
                        )

                    if isCustom {
                        Image(systemName: "sparkle")
                            .font(.system(size: 8))
                            .foregroundColor(.secondary)
                            .padding(4)
                    }
                }
                Text(name)
                    .font(.caption2)
                    .foregroundColor(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .buttonStyle(.plain)
    }
}

/// A labelled group of rows inside a compact settings card.
struct CompactSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.leading, 4)
            VStack(alignment: .leading, spacing: 10) {
                content()
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.secondary.opacity(0.10))
            )
        }
    }
}

/// A single switch row with an icon and a caption label, for the compact panels.
struct CompactToggleRow: View {
    let systemImage: String
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(width: 16)
            Text(title)
                .font(.subheadline)
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
    }
}

/// A row whose value is chosen from a short menu, shown as icon + label + current value.
struct CompactMenuRow<Option: Hashable>: View {
    let systemImage: String
    let title: String
    let options: [(value: Option, label: String)]
    @Binding var selection: Option

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(width: 16)
            Text(title)
                .font(.subheadline)
            Spacer(minLength: 8)
            Picker("", selection: $selection) {
                ForEach(options, id: \.value) { option in
                    Text(option.label).tag(option.value)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
    }
}
