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
        VStack(spacing: 0) {
            // Centred, with a hairline beneath, the way Apple Books titles its panels:
            // a left-aligned title read like another row, and the rule separates the
            // panel's name from its content.
            Text(text)
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, PanelLayout.inset)
                .padding(.top, 14)
                .padding(.bottom, 10)

            Divider()
                .padding(.horizontal, PanelLayout.inset)
        }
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
    let systemImage: String?
    let carded: Bool
    @ViewBuilder let content: () -> Content

    init(
        _ title: String,
        systemImage: String? = nil,
        carded: Bool = true,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.systemImage = systemImage
        self.carded = carded
        self.content = content
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                // A small glyph ahead of the label, so a column of rows can be scanned
                // by shape instead of read word by word.
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                        .frame(width: RowLayout.glyph)
                }
                Text(title)
                    .font(.body)
                    // The label never wraps to make room for a wide control.
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            content()
                .fixedSize(horizontal: true, vertical: false)
        }
        // Fill the column. Without this the row sized itself to its contents, so rows
        // with short values ended left of the panel's right edge and the cards above and
        // below them did not share one width.
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, carded ? 8 : 0)
        .padding(.horizontal, carded ? 12 : RowLayout.inset)
        .background(
            RoundedRectangle(cornerRadius: SettingsSurface.corner, style: .continuous)
                .fill(Color.secondary.opacity(carded ? 0.10 : 0))
        )
    }
}

/// Shared row metrics.
enum RowLayout {
    /// Leading inset inside a Form row, shared by SettingsRow and DisclosureRow so a
    /// fold title and a stepper label start on the same x.
    static let inset = 2.0
    /// Width of the glyph slot in front of every label, including the fold chevron.
    static let glyph = 18.0
    /// Gap between a glyph and its label.
    static let gap = 8.0
}

/// Shared surface metrics, so headers, rows and folds line up on the same radius.
enum SettingsSurface {
    static let corner = 10.0
}
