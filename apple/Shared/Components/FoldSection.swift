import SwiftUI

/// A disclosure row whose whole header is tappable.
///
/// macOS's DisclosureGroup only toggles from the chevron, so clicking the title did
/// nothing, and .formStyle(.grouped) draws every DisclosureGroup as its own card,
/// splitting one Section into a stack of boxes. Drawing the header here keeps both
/// platforms consistent, and lets the row carry a summary of its current value.
///
/// - Parameter summary: shown while collapsed, so a folded row still says what it is
///   set to instead of being an opaque label.
struct FoldSection<Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    let summary: String?
    @ViewBuilder let content: () -> Content

    init(
        _ title: String,
        isExpanded: Binding<Bool>,
        summary: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self._isExpanded = isExpanded
        self.summary = summary
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 12)
                    Text(title)
                        .font(.body)
                        .foregroundColor(.primary)
                    Spacer(minLength: 8)
                    if !isExpanded, let summary, !summary.isEmpty {
                        Text(summary)
                            .font(.body)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                // The whole row is the hit target, not just the chevron.
                .contentShape(Rectangle())
                .padding(.vertical, 9)
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 9) {
                    content()
                }
                .padding(.leading, 22)
                .padding(.top, 4)
                .padding(.bottom, 10)
                // No .move transition: sliding from .top pushed the content up over
                // the header while collapsing. Fading in place cannot escape the row.
                .transition(.opacity)
            }
        }
        // clipped() belongs on the container: on the content it would clip itself,
        // while here it bounds any interpolation to the fold's own box.
        .clipped()
        .animation(.easeInOut(duration: 0.18), value: isExpanded)
    }
}
