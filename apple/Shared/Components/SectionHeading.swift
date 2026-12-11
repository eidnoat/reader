import SwiftUI

/// Icon-free panel title used at the top of the reading-settings and read-aloud panels.
///
/// Both panels drew this inline and drifted apart: one was inset 20pt outside the
/// scrolling column, the other 16pt inside it, so the same title sat at two different
/// x positions depending on which panel you opened.
struct PanelTitle: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.headline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, PanelLayout.inset)
            .padding(.top, 14)
            .padding(.bottom, 2)
    }
}

/// Second-level heading inside a settings panel: "Fonts", "Layout Details", "Playback".
///
/// Mirrors the Android `SectionHeading`: semibold and accent-tinted, sized a step above
/// body text so it clearly outranks the rows it groups. `.headline` rather than
/// `.subheadline`: at the old size a heading sat too close to the body rows it labelled.
struct SectionHeading: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.headline.weight(.semibold))
            .foregroundColor(.accentColor)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 12)
            .padding(.bottom, 2)
    }
}

/// Shared page metrics for both panels.
enum PanelLayout {
    /// Horizontal inset for titles and the scrolling column, so a title lines up with the
    /// rows beneath it.
    static let inset = 16.0
}

/// A row with a label on the left and its value or control on the right.
///
/// `Form` supplied this chrome before; these panels are plain scroll views now, so the
/// row draws its own surface. Rows nested inside a fold pass `carded: false`, since the
/// fold already provides the surrounding box.
///
/// Controls are not allowed to expand: a `.segmented` picker or a `.menu` picker placed
/// directly in a row stretches to the panel's full width, which made the font menu and
/// the toggle groups read as bars rather than controls.
struct SettingsRow<Content: View>: View {
    let title: String
    let carded: Bool
    @ViewBuilder let content: () -> Content

    init(_ title: String, carded: Bool = true, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.carded = carded
        self.content = content
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.body)
                // The label never wraps to make room for a wide control.
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            content()
                .fixedSize(horizontal: true, vertical: false)
        }
        // Fill the column. Without this the row sized itself to its contents, so rows
        // with short values ended left of the panel's right edge and the cards above and
        // below them did not share one width.
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, carded ? 8 : 0)
        .padding(.horizontal, carded ? 12 : 2)
        .background(
            RoundedRectangle(cornerRadius: SettingsSurface.corner, style: .continuous)
                .fill(Color.secondary.opacity(carded ? 0.10 : 0))
        )
    }
}

/// A tinted, rounded container for a self-contained block such as the TTS status card.
struct SectionCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: SettingsSurface.corner, style: .continuous)
                    .fill(Color.secondary.opacity(0.10))
            )
    }
}

/// Shared surface metrics, so headers, rows and folds line up on the same radius.
enum SettingsSurface {
    static let corner = 10.0
}
