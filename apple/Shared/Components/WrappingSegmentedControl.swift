import SwiftUI

/// A single-choice control that wraps onto as many lines as it needs.
///
/// `.pickerStyle(.segmented)` splits the available width evenly and truncates labels,
/// so five sleep-timer options in an iPhone-wide sheet cut off "End of Chapter". This
/// lays the options out as chips instead: one row when they fit, more when they do not,
/// and every label always complete.
///
/// Sizing comes from the real subviews via the Layout protocol rather than a character
/// count, so a translated label or a larger Dynamic Type size wraps correctly.
struct WrappingSegmentedControl<Option: Hashable>: View {
    let options: [Option]
    let label: (Option) -> String
    @Binding var selection: Option

    var body: some View {
        WrappingRow(spacing: 8) {
            ForEach(options, id: \.self) { option in
                chip(for: option)
            }
        }
    }

    private func chip(for option: Option) -> some View {
        let selected = option == selection
        return Button {
            selection = option
        } label: {
            Text(label(option))
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .foregroundColor(selected ? .primary : .secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(
                    RoundedRectangle(cornerRadius: SettingsSurface.corner, style: .continuous)
                        .fill(Color.secondary.opacity(selected ? 0.18 : 0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: SettingsSurface.corner, style: .continuous)
                        .stroke(Color.accentColor.opacity(selected ? 0.9 : 0), lineWidth: 1.5)
                )
        }
        .buttonStyle(.plain)
    }
}

/// Lays children out left to right, starting a new line whenever the next one would not
/// fit. Used by WrappingSegmentedControl.
private struct WrappingRow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let lines = layoutLines(subviews: subviews, maxWidth: maxWidth)
        let height = lines.reduce(CGFloat(0)) { total, line in
            total + (line.height ?? 0)
        } + CGFloat(max(0, lines.count - 1)) * spacing
        let width = lines.map(\.width).max() ?? 0
        return CGSize(width: min(width, maxWidth), height: height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        var y = bounds.minY
        for line in layoutLines(subviews: subviews, maxWidth: bounds.width) {
            let lineHeight = line.height ?? 0
            var x = bounds.minX
            for index in line.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (lineHeight - size.height) / 2),
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += lineHeight + spacing
        }
    }

    private struct Line {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat?
    }

    private func layoutLines(subviews: Subviews, maxWidth: CGFloat) -> [Line] {
        var lines: [Line] = []
        var current = Line()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > maxWidth, !current.indices.isEmpty {
                lines.append(current)
                current = Line()
                current.indices = [index]
                current.width = size.width
                current.height = size.height
            } else {
                current.indices.append(index)
                current.width = needed
                current.height = max(current.height ?? 0, size.height)
            }
        }
        if !current.indices.isEmpty { lines.append(current) }
        return lines
    }
}
