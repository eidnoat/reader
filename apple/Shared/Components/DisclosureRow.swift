import SwiftUI

/// A disclosure row whose entire row toggles it, used everywhere a panel folds content
/// away.
///
/// Native `DisclosureGroup` only responds to its chevron on macOS, so clicking the label
/// did nothing there. It also owns its own styling, which meant the folded groups sat
/// slightly differently from the rows around them. Drawing the row here keeps the hit
/// area honest on both platforms and makes every fold behave identically, so the bug
/// cannot come back in one panel while being fixed in another.
///
/// - Parameter summary: shown beside the title, so a folded row still reports its value.
struct DisclosureRow<Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    var summary: String? = nil
    var indentChildren: Bool = true
    @ViewBuilder let content: () -> Content

    init(
        _ title: String,
        isExpanded: Binding<Bool>,
        summary: String? = nil,
        indentChildren: Bool = true,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self._isExpanded = isExpanded
        self.summary = summary
        self.indentChildren = indentChildren
        self.content = content
    }

    var body: some View {
        // Emit sibling Form rows via Group rather than wrapping children inside a VStack.
        // Wrapping everything in one VStack forced the header and all children into a single
        // List cell (cramping vertical spacing, omitting separators, and glitching expand
        // animations on iOS).
        Group {
            Button {
                withAnimation(.easeInOut(duration: 0.22)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: RowLayout.gap) {
                    // The chevron occupies the same 18pt slot as the glyphs on the other
                    // rows, so every label in the panel starts at the same x. A narrower
                    // slot pulled fold titles left of their neighbours.
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: RowLayout.glyph)

                    Text(title)
                        .font(.body.weight(isExpanded ? .medium : .regular))
                        .foregroundColor(.primary)

                    Spacer(minLength: 8)

                    if let summary, !summary.isEmpty, !isExpanded {
                        Text(summary)
                            .font(.body)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                // The whole row is the hit target, not just the chevron.
                .contentShape(Rectangle())
                .padding(.horizontal, RowLayout.inset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            if isExpanded {
                content()
                    .environment(\.disclosureChildIndent, indentChildren ? RowLayout.childIndent : 0)
            }
        }
    }
}
