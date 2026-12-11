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
                withAnimation(.easeInOut(duration: 0.22)) {
                    isExpanded.toggle()
                }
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
                    // Faded with the row instead of swapped in one frame, which made
                    // the text jump as the fold toggled.
                    Text(summary ?? "")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .opacity(isExpanded || (summary?.isEmpty ?? true) ? 0 : 1)
                }
                // The whole row is the hit target, not just the chevron.
                .contentShape(Rectangle())
                // Trailing inset keeps the summary off the rounded edge it was
                // previously running into.
                .padding(.leading, 12)
                .padding(.trailing, 14)
                .padding(.vertical, 9)
                // Fill the row so the whole band is tappable and the fold keeps the same
                // width as the rows around it, rather than shrinking to its title.
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            // The content stays laid out at its natural size and only the height it may
            // occupy animates. Inserting it conditionally made the height change and the
            // insertion separate animations, so for a frame it drew over the header.
            CollapsibleBox(isExpanded: isExpanded) {
                VStack(alignment: .leading, spacing: 9) {
                    content()
                }
                .padding(.horizontal, 12)
                .padding(.top, 2)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // One surface for the whole fold, drawn behind both halves. Painting header and
        // content separately left a lighter seam between them, because the two fills
        // were composited at different opacities over the panel background.
        .background(
            RoundedRectangle(cornerRadius: SettingsSurface.corner, style: .continuous)
                .fill(Color.secondary.opacity(isExpanded ? 0.06 : 0.10))
        )
    }
}

/// Animates its height between zero and the content's natural height.
///
/// The content is measured at its natural height via .fixedSize, then clipped down to
/// the animated extent, so nothing can draw outside the fold mid-transition. The
/// measurement lives in a background that sits outside the clipping frame; measuring
/// the clipped view instead would report 0 when collapsed and break the next expand.
private struct CollapsibleBox<Content: View>: View {
    let isExpanded: Bool
    let content: Content

    @State private var fullHeight: CGFloat?

    init(isExpanded: Bool, @ViewBuilder content: () -> Content) {
        self.isExpanded = isExpanded
        self.content = content()
    }

    private var measured: CGFloat { fullHeight ?? 0 }

    var body: some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { fullHeight = proxy.size.height }
                        .onChange(of: proxy.size.height) { newHeight in
                            // Ignore the zero the clip reports while collapsed.
                            if newHeight > 0 { fullHeight = newHeight }
                        }
                }
                // No frame here: this background sees the natural, unclipped height.
            )
            .frame(height: isExpanded ? measured : 0, alignment: .top)
            .clipped()
            .opacity(isExpanded && measured > 0 ? 1 : 0)
            .allowsHitTesting(isExpanded)
    }
}
