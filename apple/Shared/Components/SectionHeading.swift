import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Opaque background colours matching the grouped and plain list/form surfaces so scrolled
/// rows never show dimly behind inline headers on iOS.
enum PanelSurface {
    #if os(iOS)
    static let grouped = Color(uiColor: .systemGroupedBackground)
    static let plain = Color(uiColor: .systemBackground)
    #else
    static let grouped = Color.clear
    static let plain = Color.clear
    #endif
}

private struct DisclosureChildIndentKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var disclosureChildIndent: CGFloat {
        get { self[DisclosureChildIndentKey.self] }
        set { self[DisclosureChildIndentKey.self] = newValue }
    }
}

/// Icon-free panel title used at the top of the reading-settings and read-aloud panels.
///
/// Both panels drew this inline and drifted apart: one was inset 20pt outside the
/// scrolling column, the other 16pt inside it, so the same title sat at two different
/// x positions depending on which panel you opened.
struct PanelTitle: View {
    let text: String
    var background: Color = .clear

    init(_ text: String, background: Color = .clear) {
        self.text = text
        self.background = background
    }

    var body: some View {
        VStack(spacing: 0) {
            // Centred, with a hairline beneath, the way Apple Books titles its panels:
            // a left-aligned title read like another row, and the rule separates the
            // panel's name from its content.
            Text(text)
                .font(.headline)
                .foregroundColor(.primary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, PanelLayout.inset)
                #if os(iOS)
                .padding(.top, 20)
                .padding(.bottom, 12)
                #else
                .padding(.top, 14)
                .padding(.bottom, 10)
                #endif

            Divider()
        }
        .background(background)
        .zIndex(1)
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
    @Environment(\.disclosureChildIndent) private var childIndent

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
        HStack(spacing: 8) {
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
        .padding(.leading, carded ? 0 : childIndent)
        .padding(.horizontal, carded ? 12 : RowLayout.inset)
        .background(
            RoundedRectangle(cornerRadius: SettingsSurface.corner, style: .continuous)
                .fill(Color.secondary.opacity(carded ? 0.10 : 0))
        )
    }
}

/// Monochrome radio option row used inside expanded disclosure groups (replacing `.inline`
/// `Picker` which draws large accent-tinted icons and checkmarks on iOS).
struct RadioOptionRow: View {
    let title: String
    let systemImage: String
    let isSelected: Bool
    let action: () -> Void
    @Environment(\.disclosureChildIndent) private var childIndent

    var body: some View {
        Button(action: action) {
            HStack(spacing: RowLayout.gap) {
                Image(systemName: systemImage)
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .frame(width: RowLayout.glyph)

                Text(title)
                    .font(.body)
                    .foregroundColor(.primary)

                Spacer(minLength: 8)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.primary)
                }
            }
            .contentShape(Rectangle())
            .padding(.leading, childIndent)
            .padding(.horizontal, RowLayout.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
    }
}

extension View {
    @ViewBuilder
    func noTopScrollBleed(enabled: Bool = true) -> some View {
        #if os(iOS)
        if enabled {
            if #available(iOS 26.0, *) {
                self
                    .clipped()
                    .scrollEdgeEffectHidden(true, for: .top)
            } else {
                self.clipped()
            }
        } else {
            self
        }
        #else
        self
        #endif
    }

    #if os(iOS)
    @ViewBuilder
    func opaqueNavigationBar(grouped: Bool = true) -> some View {
        let base = self
            .toolbarBackground(Color(uiColor: grouped ? .systemGroupedBackground : .systemBackground), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        if #available(iOS 26.0, *) {
            base.scrollEdgeEffectHidden(true, for: .top)
        } else {
            base
        }
    }

    @ViewBuilder
    func readerSheetAppearance(
        isDark: Bool,
        grouped: Bool = true,
        interactiveThroughHalf: Bool = false
    ) -> some View {
        let styled = self
            .preferredColorScheme(isDark ? .dark : .light)
            .environment(\.colorScheme, isDark ? .dark : .light)
            .background(SheetAppearanceSynchronizer(isDark: isDark).frame(width: 0, height: 0))
        if #available(iOS 16.4, *) {
            let surface = Color(uiColor: grouped ? .systemGroupedBackground : .systemBackground)
            if interactiveThroughHalf {
                styled
                    .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.65)))
                    .presentationBackground(surface)
            } else {
                styled.presentationBackground(surface)
            }
        } else {
            styled
        }
    }
    #endif
}

#if os(iOS)
private struct SheetAppearanceSynchronizer: UIViewControllerRepresentable {
    let isDark: Bool

    func makeUIViewController(context: Context) -> SyncController {
        let vc = SyncController()
        vc.isDark = isDark
        return vc
    }

    func updateUIViewController(_ uiViewController: SyncController, context: Context) {
        uiViewController.isDark = isDark
        uiViewController.applyToSheetHierarchy()
    }

    final class SyncController: UIViewController {
        var isDark: Bool = false

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            applyToSheetHierarchy()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            applyToSheetHierarchy()
        }

        func applyToSheetHierarchy() {
            let style: UIUserInterfaceStyle = isDark ? .dark : .light
            var root: UIViewController = self
            while let parent = root.parent {
                root = parent
            }
            if root.overrideUserInterfaceStyle != style {
                root.overrideUserInterfaceStyle = style
            }
        }
    }
}
#endif

/// Shared row metrics.
enum RowLayout {
    /// Leading inset inside a Form row, shared by SettingsRow and DisclosureRow so a
    /// fold title and a stepper label start on the same x.
    static let inset = 2.0
    /// Extra leading indent applied to child rows emitted inside a DisclosureRow.
    static let childIndent = 8.0
    /// Width of the glyph slot in front of every label, including the fold chevron.
    static let glyph = 18.0
    /// Gap between a glyph and its label.
    static let gap = 8.0
}

/// Shared surface metrics, so headers, rows and folds line up on the same radius.
enum SettingsSurface {
    static let corner = 10.0
}
