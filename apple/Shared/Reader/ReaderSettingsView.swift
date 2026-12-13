import SwiftUI

func themePresetLabel(_ presetId: String) -> String {
    switch presetId {
    case "white": return L10n.string("theme_white")
    case "sepia": return L10n.string("theme_sepia")
    case "grass": return L10n.string("theme_grass")
    case "gray": return L10n.string("theme_gray")
    case "darkgray": return L10n.string("theme_darkgray")
    case "oledblack": return L10n.string("theme_oledblack")
    default: return presetId
    }
}

struct ViewSettingsEditor: View {
    @Environment(\.colorScheme) private var colorScheme
    let settings: ViewSettingsState
    let isGlobalDefaultMode: Bool
    let isTablet: Bool
    var isTxt: Bool = false
    var isPdf: Bool = false
    var txtEncoding: String = "UTF-8"
    var txtCustomRegex: String? = nil
    var pdfFitWidth: Bool = true
    var pdfKeepCoverSpread: Bool = true
    var showInlineHeader: Bool = true

    var onUpdateSettings: (_ transform: (inout ViewSettingsState) -> Void) -> Void
    var onTxtEncodingChange: (String) -> Void = { _ in }
    var onTxtReindexRegex: (String?) -> Void = { _ in }
    var onTogglePdfFitWidth: () -> Void = {}
    var onTogglePdfKeepCover: () -> Void = {}
    var onDismiss: (() -> Void)? = nil

    @State private var showCustomThemeCreator = false
    @State private var customThemeCreatorIsDark = false
    @State private var showMoreTypography = false
    @State private var showMoreSpacing = false
    @State private var showMargins = false
    @State private var showPageNumbering = false
    @State private var showColumns = false
    @State private var showChapterSplit = false
    @State private var showThemes = false
    @State private var regexInput: String = ""

    var body: some View {
        VStack(spacing: 0) {
            // A stable title, matching the TOC and Notes panels. The old book-scope
            // title flipped between "Using Default Layout"
            // and "Book Custom Layout" as soon as a slider moved. It carried no decision
            // information, so only the global-defaults banner remains.
            if showInlineHeader {
                PanelTitle(L10n.string("settings_sheet_title"), background: PanelSurface.grouped)
            }

            if showInlineHeader && isGlobalDefaultMode {
                HStack(spacing: 10) {
                    Text(L10n.string(isTablet ? "settings_global_banner_tablet" : "settings_global_banner_phone"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 8)
            }

            // A plain scrolling column rather than a Form. On macOS a grouped Form
            // draws every Section as its own card, so second-level headings could not
            // group the rows beneath them the way the Android sheet does: heading-then-
            // rows was impossible without each part landing in a separate box.
            // One layout for both platforms now: a native inset-grouped Form with real
            // Sections and DisclosureGroups. macOS used custom cards because a grouped
            // Form drawings each Section as its own box, but the resulting sheet was
            // inconsistent with iOS, and the platform's own grouping is what users of
            // both actually expect.
            Form {
                if isGlobalDefaultMode && !showInlineHeader {
                    Section {
                        Text(L10n.string(isTablet ? "settings_global_banner_tablet" : "settings_global_banner_phone"))
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }
                panelReadingSections
            }
            // Each platform needs its own grouping style, and neither one defaults to a
            // grouped look: iOS wants .insetGrouped (which does not exist on macOS), and
            // macOS needs .formStyle(.grouped) or the Form renders as a bare list with no
            // card surfaces, no row separators and no insets.
            #if os(iOS)
            .listStyle(.insetGrouped)
            .noTopScrollBleed()
            #else
            .formStyle(.grouped)
            #endif
        }
        .sheet(isPresented: $showCustomThemeCreator) {
            CustomThemeCreatorSheet(
                initialIsDark: customThemeCreatorIsDark,
                onCreate: { item in
                    showCustomThemeCreator = false
                    onUpdateSettings {
                        $0.customThemes.append(item)
                        if item.isDark {
                            $0.darkThemePreset = "custom"
                            $0.darkCustomThemeId = item.id
                        } else {
                            $0.lightThemePreset = "custom"
                            $0.lightCustomThemeId = item.id
                        }
                    }
                },
                onDismiss: { showCustomThemeCreator = false }
            )
            #if os(iOS)
            .readerSheetAppearance(isDark: colorScheme == .dark, grouped: true)
            #endif
        }
        .onAppear {
            regexInput = txtCustomRegex ?? ""
            // Match the fold-open rule: do not hide a customised theme behind a closed row.
            showThemes = settings.lightThemePreset != "white" || settings.darkThemePreset != "darkgray"
        }
        .onChange(of: txtCustomRegex) { newVal in
            regexInput = newVal ?? ""
        }
    }

    /// A sample paragraph rendered with the live settings, so sliders are not blind.
    private var previewFontWeight: Font.Weight {
        switch settings.fontWeight {
        case ..<400: return .light
        case 400..<500: return .regular
        case 500..<600: return .medium
        case 600..<700: return .semibold
        default: return .bold
        }
    }

    /// Whether the dark theme is the one currently in effect, so summaries can report
    /// the theme the reader is actually looking at.
    private var resolvesDark: Bool {
        switch settings.colorMode {
        case "dark": return true
        case "light": return false
        default: return colorScheme == .dark
        }
    }

    /// One short value per folded group, shown on its collapsed row.
    ///
    /// Each reports the single setting that best identifies the group's state, never a
    /// list of everything inside: the row has room for a handful of characters before it
    /// truncates, and a wall of values defeats the point of folding.
    private var marginsSummary: String {
        let d = ViewSettingsState()
        if settings.marginTopDp == d.marginTopDp, settings.marginBottomDp == d.marginBottomDp,
           settings.marginLeftDp == d.marginLeftDp, settings.marginRightDp == d.marginRightDp {
            return L10n.string("settings_summary_default")
        }
        return "\(settings.marginTopDp)/\(settings.marginBottomDp) · \(settings.marginLeftDp)/\(settings.marginRightDp)"
    }

    /// Line height stands in for the spacing group: it is the setting most readers touch.
    private var spacingSummary: String {
        String(format: "%.2f", settings.lineHeight)
    }

    private var chineseConversionSummary: String {
        L10n.string("settings_zh_\(settings.chineseConversion)")
    }

    private var pageNumberingSummary: String {
        switch (settings.showHeader, settings.showFooter) {
        case (true, true): return L10n.string("settings_summary_header_footer")
        case (true, false): return L10n.string("settings_summary_header_only")
        case (false, true): return L10n.string("settings_summary_footer_only")
        case (false, false): return L10n.string("settings_summary_off")
        }
    }

    private var columnsSummary: String {
        L10n.string("settings_col_\(settings.columnMode)")
    }

    private var chapterSplitSummary: String {
        let custom = (txtCustomRegex ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return L10n.string(custom.isEmpty ? "settings_summary_default" : "settings_summary_custom")
    }

    @ViewBuilder
    private func themeModeRow(
        title: String,
        isDarkMode: Bool,
        selectedPresetId: String,
        selectedCustomId: String?,
        onSelectBuiltin: @escaping (String) -> Void,
        onSelectCustom: @escaping (String) -> Void,
        onNewTheme: @escaping () -> Void
    ) -> some View {
        let builtins = BUILTIN_THEME_PRESETS.filter { $0.isDark == isDarkMode }
        let customs = settings.customThemes.filter { $0.isDark == isDarkMode }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button(action: onNewTheme) {
                    HStack(spacing: 4) {
                        Image(systemName: "plus.circle")
                            .font(.system(size: 12))
                        Text(L10n.string("settings_theme_new"))
                            .font(.caption)
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(builtins, id: \.id) { preset in
                        let selected = selectedPresetId == preset.id
                        themeCircleButton(
                            label: themePresetLabel(preset.id),
                            bgHex: preset.bgHex,
                            fgHex: preset.fgHex,
                            selected: selected,
                            action: { onSelectBuiltin(preset.id) }
                        )
                    }
                    ForEach(customs) { ct in
                        let selected = selectedPresetId == "custom" && selectedCustomId == ct.id
                        themeCircleButton(
                            label: ct.name,
                            bgHex: ct.backgroundHex,
                            fgHex: ct.textHex,
                            selected: selected,
                            action: { onSelectCustom(ct.id) }
                        )
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 6)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, RowLayout.inset)
    }

    @ViewBuilder
    private func themeCircleButton(
        label: String,
        bgHex: String,
        fgHex: String,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Text("Aa")
                    .font(.caption.weight(selected ? .bold : .regular))
                    .foregroundColor(Color(hex: fgHex))
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Color(hex: bgHex)))
                    .overlay(
                        Circle().stroke(
                            selected ? Color.primary : Color.gray.opacity(0.35),
                            lineWidth: selected ? 2.5 : 1
                        )
                    )
                Text(label)
                    .font(.caption2.weight(selected ? .semibold : .regular))
                    .foregroundColor(selected ? .primary : .secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
    }

    /// The panel's content: native grouped Form with Sections and DisclosureGroups,
    /// shared by macOS and iOS.
    @ViewBuilder
    private var panelReadingSections: some View {
        if !isGlobalDefaultMode && isPdf {
            Section {
                Text(L10n.string("settings_pdf_fixed_layout_note"))
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            Section(L10n.string("settings_reading_flow")) {
                Toggle(L10n.string("settings_pdf_fit_width"), isOn: Binding(get: { pdfFitWidth }, set: { _ in onTogglePdfFitWidth() }))
                Toggle(L10n.string("settings_pdf_cover_solo"), isOn: Binding(get: { pdfKeepCoverSpread }, set: { _ in onTogglePdfKeepCover() }))
            }
        } else {
            Section(L10n.string("settings_color_mode")) {
                // Icons rather than words: the three choices are a visual preference,
                // and the glyphs read at a glance without pulling the eye the way a
                // row of text labels does. Each keeps its label as an accessibility
                // description so the meaning is not lost to VoiceOver.
                Picker(
                    L10n.string("settings_color_mode"),
                    selection: Binding(
                        get: { settings.colorMode },
                        set: { k in onUpdateSettings { $0.colorMode = k } }
                    )
                ) {
                    // Label with .iconOnly, not a bare Image: a segmented Picker lays its
                    // options out as labels, and this keeps the title available to
                    // VoiceOver while showing only the glyph.
                    Label(L10n.string("settings_color_system"), systemImage: "circle.lefthalf.filled")
                        .labelStyle(.iconOnly)
                        .tag("system")
                    Label(L10n.string("settings_color_light"), systemImage: "sun.max")
                        .labelStyle(.iconOnly)
                        .tag("light")
                    Label(L10n.string("settings_color_dark"), systemImage: "moon")
                        .labelStyle(.iconOnly)
                        .tag("dark")
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                DisclosureRow(
                    L10n.string("settings_themes"),
                    isExpanded: $showThemes,
                    summary: themeSummary,
                    indentChildren: false
                ) {
                    themeModeRow(
                        title: L10n.string("settings_light_theme"),
                        isDarkMode: false,
                        selectedPresetId: settings.lightThemePreset,
                        selectedCustomId: settings.lightCustomThemeId,
                        onSelectBuiltin: { presetId in
                            onUpdateSettings { $0.lightThemePreset = presetId; $0.lightCustomThemeId = nil }
                        },
                        onSelectCustom: { customId in
                            onUpdateSettings { $0.lightThemePreset = "custom"; $0.lightCustomThemeId = customId }
                        },
                        onNewTheme: {
                            customThemeCreatorIsDark = false
                            showCustomThemeCreator = true
                        }
                    )

                    themeModeRow(
                        title: L10n.string("settings_dark_theme"),
                        isDarkMode: true,
                        selectedPresetId: settings.darkThemePreset,
                        selectedCustomId: settings.darkCustomThemeId,
                        onSelectBuiltin: { presetId in
                            onUpdateSettings { $0.darkThemePreset = presetId; $0.darkCustomThemeId = nil }
                        },
                        onSelectCustom: { customId in
                            onUpdateSettings { $0.darkThemePreset = "custom"; $0.darkCustomThemeId = customId }
                        },
                        onNewTheme: {
                            customThemeCreatorIsDark = true
                            showCustomThemeCreator = true
                        }
                    )
                }
            }

            Section(L10n.string("settings_font_section")) {
                // Through SettingsRow, not a Picker with a Label: the system gives a
                // Picker's own label a wider glyph column, so this row's icon and title
                // sat further right than the two steppers beneath it.
                SettingsRow(
                    L10n.string("settings_font_section"),
                    systemImage: "textformat",
                    carded: false
                ) {
                    Picker("", selection: Binding<String>(
                        get: { settings.fontFamily },
                        set: { sel in onUpdateSettings { $0.customFontId = nil; $0.fontFamily = sel } }
                    )) {
                        Text(L10n.string("settings_font_wenkai")).tag("lxgw-wenkai")
                        Text(L10n.string("settings_font_serif")).tag("serif")
                        Text(L10n.string("settings_font_sans")).tag("sans-serif")
                        Text(L10n.string("settings_font_mono")).tag("monospace")
                    }
                    .labelsHidden()
                    #if os(iOS)
                    .tint(.secondary)
                    #endif
                }

                labeledStepper(L10n.string("settings_font_size"), systemImage: "textformat.size", value: Int(settings.fontSizeSp.rounded()), range: 12...40, step: 1, suffix: "pt", carded: false) { v in
                    onUpdateSettings { $0.fontSizeSp = Double(v) }
                }

                labeledStepper(L10n.string("settings_font_weight"), systemImage: "bold", value: settings.fontWeight, range: 300...700, step: 100, suffix: "", carded: false) { v in
                    onUpdateSettings { $0.fontWeight = v }
                }
            }

            Section(L10n.string("settings_more_options")) {
                DisclosureRow(
                    L10n.string("settings_page_margins_short"),
                    isExpanded: $showMargins,
                    summary: marginsSummary
                ) {
                    labeledStepper(L10n.string("settings_margin_top"), systemImage: "arrow.up.to.line", value: settings.marginTopDp, range: 0...72, carded: false) { v in
                        onUpdateSettings { $0.marginTopDp = v }
                    }
                    labeledStepper(L10n.string("settings_margin_bottom"), systemImage: "arrow.down.to.line", value: settings.marginBottomDp, range: 0...72, carded: false) { v in
                        onUpdateSettings { $0.marginBottomDp = v }
                    }
                    labeledStepper(L10n.string("settings_margin_left"), systemImage: "arrow.left.to.line", value: settings.marginLeftDp, range: 8...72, carded: false) { v in
                        onUpdateSettings { $0.marginLeftDp = v }
                    }
                    labeledStepper(L10n.string("settings_margin_right"), systemImage: "arrow.right.to.line", value: settings.marginRightDp, range: 8...72, carded: false) { v in
                        onUpdateSettings { $0.marginRightDp = v }
                    }
                }

                DisclosureRow(
                    L10n.string("settings_more_spacing"),
                    isExpanded: $showMoreSpacing,
                    summary: spacingSummary
                ) {
                    labeledStepper(L10n.string("settings_line_height"), systemImage: "line.3.horizontal", value: settings.lineHeight, range: 1.1...2.4, step: 0.05, decimals: 2, carded: false) { v in
                        onUpdateSettings { $0.lineHeight = v }
                    }
                    labeledStepper(L10n.string("settings_para_spacing"), systemImage: "text.alignleft", value: settings.paragraphSpacingEm, range: 0.0...2.0, step: 0.1, decimals: 1, suffix: " em", carded: false) { v in
                        onUpdateSettings { $0.paragraphSpacingEm = v }
                    }
                    labeledStepper(L10n.string("settings_letter_spacing"), systemImage: "textformat.characters", value: settings.letterSpacingPx, range: -0.5...4.0, step: 0.1, decimals: 1, suffix: " px", carded: false) { v in
                        onUpdateSettings { $0.letterSpacingPx = v }
                    }
                    labeledStepper(L10n.string("settings_first_indent"), systemImage: "arrow.right.to.line", value: settings.textIndentEm, range: 0...3, step: 1, suffix: "em", carded: false) { v in
                        onUpdateSettings { $0.textIndentEm = v }
                    }
                    // SettingsRow supplies the glyph column, so these line up with the
                    // steppers above them; a Label inside the native control indents its
                    // own icon differently.
                    SettingsRow(
                        L10n.string("settings_alignment"),
                        systemImage: "text.alignleft",
                        carded: false
                    ) {
                        Picker("", selection: Binding(
                            get: { settings.textAlignment },
                            set: { align in onUpdateSettings { $0.textAlignment = align } }
                        )) {
                            Text(L10n.string("settings_align_justify")).tag("justify")
                            Text(L10n.string("settings_align_left")).tag("left")
                        }
                        .labelsHidden()
                        #if os(iOS)
                        .tint(.secondary)
                        #else
                        .pickerStyle(.menu)
                        #endif
                    }

                    SettingsRow(
                        L10n.string("settings_hyphenation"),
                        systemImage: "textformat",
                        carded: false
                    ) {
                        Toggle("", isOn: Binding(
                            get: { settings.hyphenation },
                            set: { v in onUpdateSettings { $0.hyphenation = v } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                }

                DisclosureRow(
                    L10n.string("settings_zh_conv"),
                    isExpanded: $showMoreTypography,
                    summary: chineseConversionSummary
                ) {
                    RadioOptionRow(
                        title: L10n.string("settings_zh_none"),
                        systemImage: "textformat",
                        isSelected: settings.chineseConversion == "none"
                    ) {
                        onUpdateSettings { $0.chineseConversion = "none" }
                    }
                    RadioOptionRow(
                        title: L10n.string("settings_zh_t2s"),
                        systemImage: "arrow.right.to.line",
                        isSelected: settings.chineseConversion == "t2s"
                    ) {
                        onUpdateSettings { $0.chineseConversion = "t2s" }
                    }
                    RadioOptionRow(
                        title: L10n.string("settings_zh_s2t"),
                        systemImage: "arrow.left.to.line",
                        isSelected: settings.chineseConversion == "s2t"
                    ) {
                        onUpdateSettings { $0.chineseConversion = "s2t" }
                    }
                }

                DisclosureRow(
                    L10n.string("settings_page_numbering"),
                    isExpanded: $showPageNumbering,
                    summary: pageNumberingSummary
                ) {
                    SettingsRow(
                        L10n.string("settings_show_header"),
                        systemImage: "textformat.size.smaller",
                        carded: false
                    ) {
                        Toggle("", isOn: Binding(get: { settings.showHeader }, set: { v in onUpdateSettings { $0.showHeader = v } }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }

                    SettingsRow(
                        L10n.string("settings_show_footer"),
                        systemImage: "textformat.size.larger",
                        carded: false
                    ) {
                        Toggle("", isOn: Binding(get: { settings.showFooter }, set: { v in onUpdateSettings { $0.showFooter = v } }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    labeledStepper(L10n.string("settings_hf_font_size"), systemImage: "textformat.size", value: Int(settings.headerFooterFontSizeSp.rounded()), range: 10...18, step: 1, suffix: "pt", carded: false) { v in
                        onUpdateSettings { $0.headerFooterFontSizeSp = Double(v) }
                    }
                }

                DisclosureRow(
                    L10n.string("settings_columns_writing"),
                    isExpanded: $showColumns,
                    summary: columnsSummary
                ) {
                    RadioOptionRow(
                        title: L10n.string("settings_col_auto"),
                        systemImage: "wand.and.stars",
                        isSelected: settings.columnMode == "auto"
                    ) {
                        onUpdateSettings { $0.columnMode = "auto" }
                    }
                    RadioOptionRow(
                        title: L10n.string("settings_col_single"),
                        systemImage: "rectangle",
                        isSelected: settings.columnMode == "single"
                    ) {
                        onUpdateSettings { $0.columnMode = "single" }
                    }
                    RadioOptionRow(
                        title: L10n.string("settings_col_double"),
                        systemImage: "rectangle.split.2x1",
                        isSelected: settings.columnMode == "double"
                    ) {
                        onUpdateSettings { $0.columnMode = "double" }
                    }
                }

                if isTxt {
                    DisclosureRow(
                        L10n.string("settings_txt_chapter_split"),
                        isExpanded: $showChapterSplit,
                        summary: chapterSplitSummary
                    ) {
                        TextField(
                            L10n.string("settings_txt_regex_label"),
                            text: $regexInput,
                            prompt: Text(L10n.string("settings_txt_regex_label"))
                        )
                        Button(L10n.string("settings_txt_reindex_btn")) {
                            onTxtReindexRegex(regexInput)
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }
        }
    }

    /// The theme summary, shared by both layouts.
    private var themeSummary: String {
        L10n.string(resolvesDark ? "settings_dark_theme" : "settings_light_theme")
            + ": " + themePresetLabel(resolvesDark ? settings.darkThemePreset : settings.lightThemePreset)
    }

    /// Integer stepper: discrete values such as margins and font size.
    private func labeledStepper(
        _ title: String,
        systemImage: String? = nil,
        value: Int,
        range: ClosedRange<Int>,
        step: Int = 4,
        suffix: String = "pt",
        carded: Bool = true,
        onChange: @escaping (Int) -> Void
    ) -> some View {
        stepperRow(
            title,
            "\(value) \(suffix)",
            systemImage: systemImage,
            canDec: value > range.lowerBound,
            canInc: value < range.upperBound,
            carded: carded,
            onDec: { onChange(max(value - step, range.lowerBound)) },
            onInc: { onChange(min(value + step, range.upperBound)) }
        )
    }

    /// Stepper for values with decimals.
    private func labeledStepper(
        _ title: String,
        systemImage: String? = nil,
        value: Double,
        range: ClosedRange<Double>,
        step: Double,
        decimals: Int,
        suffix: String = "",
        carded: Bool = true,
        onChange: @escaping (Double) -> Void
    ) -> some View {
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        return stepperRow(
            title,
            String(format: "%.\(decimals)f", clamped) + suffix,
            systemImage: systemImage,
            canDec: clamped > range.lowerBound,
            canInc: clamped < range.upperBound,
            carded: carded,
            onDec: { onChange(max(clamped - step, range.lowerBound)) },
            onInc: { onChange(min(clamped + step, range.upperBound)) }
        )
    }

    /// The macOS Stepper draws two small chevrons stacked in a column, which is fiddly
    /// to hit and reads as clutter beside a column of values. Buttons either side of the
    /// number match the Android sheet and are large enough to click.
    private func stepperRow(
        _ title: String,
        _ valueText: String,
        systemImage: String? = nil,
        canDec: Bool,
        canInc: Bool,
        carded: Bool = true,
        onDec: @escaping () -> Void,
        onInc: @escaping () -> Void
    ) -> some View {
        SettingsRow(title, systemImage: systemImage, carded: carded) {
            HStack(spacing: 8) {
                stepperButton("minus", enabled: canDec, action: onDec)
                // Centred, not trailing: a fixed trailing-aligned box left the minus
                // button stranded far from its value, which read as misaligned.
                Text(valueText)
                    .font(.body)
                    .monospacedDigit()
                    .frame(minWidth: 52)
                    .multilineTextAlignment(.center)
                stepperButton("plus", enabled: canInc, action: onInc)
            }
        }
    }

    private func stepperButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.primary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.secondary.opacity(0.14)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.32)
    }
}

private struct CustomThemeCreatorSheet: View {
    let initialIsDark: Bool
    @State private var name = L10n.string("custom_theme_default_name")
    @State private var bgHex: String
    @State private var fgHex: String
    @State private var accentHex: String
    @State private var isDark: Bool

    var onCreate: (CustomThemeItem) -> Void
    var onDismiss: () -> Void

    init(initialIsDark: Bool, onCreate: @escaping (CustomThemeItem) -> Void, onDismiss: @escaping () -> Void) {
        self.initialIsDark = initialIsDark
        self.onCreate = onCreate
        self.onDismiss = onDismiss
        _isDark = State(initialValue: initialIsDark)
        _bgHex = State(initialValue: initialIsDark ? "#181A1F" : "#F2EAD8")
        _fgHex = State(initialValue: initialIsDark ? "#D6DAE0" : "#2E261E")
        _accentHex = State(initialValue: initialIsDark ? "#EAECEF" : "#1A1A1A")
    }

    /// Picking a swatch beats typing `#RRGGBB` by hand; the field stays for exact values.
    @ViewBuilder
    private func themeColorRow(_ title: String, hex: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                Text(hex.wrappedValue.uppercased())
                    .font(.caption.monospaced())
                    .foregroundColor(.secondary)
            }
            HStack(spacing: 8) {
                ForEach(Self.swatches, id: \.self) { swatch in
                    let selected = hex.wrappedValue.caseInsensitiveCompare(swatch) == .orderedSame
                    Button {
                        hex.wrappedValue = swatch
                    } label: {
                        Circle()
                            .fill(Color(hex: swatch, fallback: .white))
                            .frame(width: 26, height: 26)
                            .overlay(
                                Circle().stroke(
                                    selected ? Color.primary : Color.gray.opacity(0.35),
                                    lineWidth: selected ? 2.5 : 1
                                )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            #if os(macOS)
            ColorPicker("", selection: Binding(
                get: { Color(hex: hex.wrappedValue, fallback: .white) },
                set: { hex.wrappedValue = $0.hexString }
            ), supportsOpacity: false)
            .labelsHidden()
            #else
            ColorPicker(L10n.string("custom_theme_pick"), selection: Binding(
                get: { Color(hex: hex.wrappedValue, fallback: .white) },
                set: { hex.wrappedValue = $0.hexString }
            ), supportsOpacity: false)
            #endif
            TextField("#RRGGBB", text: hex)
                .font(.system(.caption, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                #if os(iOS)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled(true)
                #endif
        }
        .padding(.vertical, 2)
    }

    private static let swatches = [
        "#FFFFFF", "#F2EAD8", "#E8F0E4", "#F0F0F0",
        "#181A1F", "#000000", "#2E261E", "#D6DAE0",
    ]

    var body: some View {
        NavigationStack {
            Form {
                TextField(L10n.string("custom_theme_name_label"), text: $name)
                themeColorRow(L10n.string("custom_theme_bg_label"), hex: $bgHex)
                themeColorRow(L10n.string("custom_theme_fg_label"), hex: $fgHex)
                themeColorRow(L10n.string("custom_theme_accent_label"), hex: $accentHex)
                Toggle(L10n.string("custom_theme_dark_switch"), isOn: $isDark)
            }
            .navigationTitle(L10n.string("custom_theme_title"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .opaqueNavigationBar(grouped: true)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.string("action_cancel"), action: onDismiss)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("action_save")) {
                        onCreate(CustomThemeItem(
                            id: String(UUID().uuidString.prefix(8)),
                            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? L10n.string("custom_theme_default_name") : name,
                            backgroundHex: bgHex.trimmingCharacters(in: .whitespacesAndNewlines),
                            textHex: fgHex.trimmingCharacters(in: .whitespacesAndNewlines),
                            accentHex: accentHex.trimmingCharacters(in: .whitespacesAndNewlines),
                            isDark: isDark
                        ))
                    }
                }
            }
        }
        #if os(iOS)
        .tint(.primary)
        #endif
    }
}

