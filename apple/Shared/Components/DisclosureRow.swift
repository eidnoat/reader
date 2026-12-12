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
    let systemImage: String?
    @Binding var isExpanded: Bool
    var summary: String? = nil
    @ViewBuilder let content: () -> Content

    init(
        _ title: String,
        systemImage: String? = nil,
        isExpanded: Binding<Bool>,
        summary: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.systemImage = systemImage
        self._isExpanded = isExpanded
        self.summary = summary
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 10)

                    // Glyph before the label, matching the other rows in these panels.
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                            .frame(width: 18)
                    }

                    Text(title)
                        .font(.body)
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
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    content()
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
                .transition(.opacity)
            }
        }
    }
}
