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
                PanelTitle(L10n.string("settings_sheet_title"))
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
            #if os(iOS)
            // Compact scrolling cards in the style of Apple Books' reading settings,
            // rather than a grouped Form: the panels below use their own small-type
            // cards with sliders and a theme grid, which a Form row cannot express.
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if isGlobalDefaultMode && !showInlineHeader {
                        Text(L10n.string(isTablet ? "settings_global_banner_tablet" : "settings_global_banner_phone"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    iosReadingSections
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            #else
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if isGlobalDefaultMode && !showInlineHeader {
                        Text(L10n.string(isTablet ? "settings_global_banner_tablet" : "settings_global_banner_phone"))
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }

                    readingSections
                }
                .padding(.horizontal, PanelLayout.inset)
                .padding(.top, 8)
                .padding(.bottom, 20)
            }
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

    @ViewBuilder
    private var themeGroup: some View {
        FoldSection(
            L10n.string("settings_themes"),
            isExpanded: $showThemes,
            // The summary follows the active colour mode: under Dark it is misleading to
            // report the light theme, which the reader is not seeing.
            summary: themeSummary
        ) {
                themeModeRow(
                    title: L10n.string("settings_light_theme"),
                    isDarkMode: false,
                    selectedPresetId: settings.lightThemePreset,
                    selectedCustomId: settings.lightCustomThemeId,
                    onSelectBuiltin: { presetId in
                        onUpdateSettings {
                            $0.lightThemePreset = presetId
                            $0.lightCustomThemeId = nil
                        }
                    },
                    onSelectCustom: { customId in
                        onUpdateSettings {
                            $0.lightThemePreset = "custom"
                            $0.lightCustomThemeId = customId
                        }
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
                        onUpdateSettings {
                            $0.darkThemePreset = presetId
                            $0.darkCustomThemeId = nil
                        }
                    },
                    onSelectCustom: { customId in
                        onUpdateSettings {
                            $0.darkThemePreset = "custom"
                            $0.darkCustomThemeId = customId
                        }
                    },
                    onNewTheme: {
                        customThemeCreatorIsDark = true
                        showCustomThemeCreator = true
                    }
                )
        }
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
                    Label(L10n.string("settings_theme_new"), systemImage: "plus.circle")
                        .font(.caption)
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
        .padding(.vertical, 2)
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
                            selected ? Color.accentColor : Color.gray.opacity(0.35),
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

    /// Which margins differ from the defaults, e.g. "Top/Bottom 16/16 · Sides 28/28".
    /// Four bare numbers said nothing about which edge each one belonged to.
    private var marginSummary: String {
        let d = ViewSettingsState()
        var parts: [String] = []
        if settings.marginTopDp != d.marginTopDp || settings.marginBottomDp != d.marginBottomDp {
            parts.append("\(L10n.string("settings_summary_top_bottom")) \(settings.marginTopDp)/\(settings.marginBottomDp)")
        }
        if settings.marginLeftDp != d.marginLeftDp || settings.marginRightDp != d.marginRightDp {
            parts.append("\(L10n.string("settings_summary_sides")) \(settings.marginLeftDp)/\(settings.marginRightDp)")
        }
        return parts.isEmpty ? L10n.string("settings_summary_default") : parts.joined(separator: " · ")
    }

    /// Reports which parts of the page furniture are on, since the size alone says
    /// nothing about whether anything is shown.
    private var headerFooterSummary: String {
        switch (settings.showHeader, settings.showFooter) {
        case (true, true): return L10n.string("settings_summary_header_footer")
        case (true, false): return L10n.string("settings_summary_header_only")
        case (false, true): return L10n.string("settings_summary_footer_only")
        case (false, false): return L10n.string("settings_summary_off")
        }
    }

    /// Reading: everything about how the text flows.
    ///
    /// Laid out like the Android sheet: a second-level heading owns the rows directly
    /// beneath it, and the rarer controls fold away inside that group.
    @ViewBuilder
    private var readingSections: some View {
        if !isGlobalDefaultMode && isPdf {
            Text(L10n.string("settings_pdf_fixed_layout_note"))
                .font(.footnote)
                .foregroundColor(.secondary)

            SectionHeading(L10n.string("settings_reading_flow"))
            Toggle(L10n.string("settings_pdf_fit_width"), isOn: Binding(get: { pdfFitWidth }, set: { _ in onTogglePdfFitWidth() }))
            Toggle(L10n.string("settings_pdf_cover_solo"), isOn: Binding(get: { pdfKeepCoverSpread }, set: { _ in onTogglePdfKeepCover() }))
        } else {
            // Colour mode leads: it sits directly under the panel title and colours
            // everything below it.
            SectionHeading(L10n.string("settings_color_mode"))
            Picker(
                L10n.string("settings_color_mode"),
                selection: Binding(
                    get: { settings.colorMode },
                    set: { k in onUpdateSettings { $0.colorMode = k } }
                )
            ) {
                Text(L10n.string("settings_color_system")).tag("system")
                Text(L10n.string("settings_color_light")).tag("light")
                Text(L10n.string("settings_color_dark")).tag("dark")
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            // The theme fold leads the folds: it is the one a reader is most likely to
            // revisit, and it sits under the colour mode it refines.
            themeGroup

            // Type: only the three most-reached settings stay out here.
            SectionHeading(L10n.string("settings_font_section"))
            SettingsRow(L10n.string("settings_font_section")) {
                Picker(
                    "",
                    selection: Binding<String>(
                        get: { settings.fontFamily },
                        set: { sel in
                            onUpdateSettings { $0.customFontId = nil; $0.fontFamily = sel }
                        }
                    )
                ) {
                    Text(L10n.string("settings_font_wenkai")).tag("lxgw-wenkai")
                    Text(L10n.string("settings_font_serif")).tag("serif")
                    Text(L10n.string("settings_font_sans")).tag("sans-serif")
                    Text(L10n.string("settings_font_mono")).tag("monospace")
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }

            labeledStepper(L10n.string("settings_font_size"), value: Int(settings.fontSizeSp.rounded()), range: 12...40, step: 1, suffix: "pt") { v in
                onUpdateSettings { $0.fontSizeSp = Double(v) }
            }

            labeledStepper(L10n.string("settings_font_weight"), value: settings.fontWeight, range: 300...700, step: 100, suffix: "") { v in
                onUpdateSettings { $0.fontWeight = v }
            }

            // One heading carries every fold beneath it.
            SectionHeading(L10n.string("settings_more_options"))

            FoldSection(
                L10n.string("settings_page_margins_short"),
                isExpanded: $showMargins,
                summary: marginSummary
            ) {
                labeledStepper(L10n.string("settings_margin_top"), value: settings.marginTopDp, range: 0...72, carded: false) { v in
                    onUpdateSettings { $0.marginTopDp = v }
                }
                labeledStepper(L10n.string("settings_margin_bottom"), value: settings.marginBottomDp, range: 0...72, carded: false) { v in
                    onUpdateSettings { $0.marginBottomDp = v }
                }
                labeledStepper(L10n.string("settings_margin_left"), value: settings.marginLeftDp, range: 8...72, carded: false) { v in
                    onUpdateSettings { $0.marginLeftDp = v }
                }
                labeledStepper(L10n.string("settings_margin_right"), value: settings.marginRightDp, range: 8...72, carded: false) { v in
                    onUpdateSettings { $0.marginRightDp = v }
                }
            }

            FoldSection(
                L10n.string("settings_more_spacing"),
                isExpanded: $showMoreSpacing,
                summary: String(format: L10n.string("settings_line_height_summary_fmt"), settings.lineHeight)
            ) {
                // Line height lives here: rarer than alignment for most readers.
                labeledStepper(L10n.string("settings_line_height"), value: settings.lineHeight, range: 1.1...2.4, step: 0.05, decimals: 2, carded: false) { v in
                    onUpdateSettings { $0.lineHeight = v }
                }

                labeledStepper(L10n.string("settings_para_spacing"), value: settings.paragraphSpacingEm, range: 0.0...2.0, step: 0.1, decimals: 1, suffix: " em", carded: false) { v in
                    onUpdateSettings { $0.paragraphSpacingEm = v }
                }

                labeledStepper(L10n.string("settings_letter_spacing"), value: settings.letterSpacingPx, range: -0.5...4.0, step: 0.1, decimals: 1, suffix: " px", carded: false) { v in
                    onUpdateSettings { $0.letterSpacingPx = v }
                }

                labeledStepper(L10n.string("settings_first_indent"), value: settings.textIndentEm, range: 0...3, step: 1, suffix: "em", carded: false) { v in
                    onUpdateSettings { $0.textIndentEm = v }
                }

                // Segmented controls and switches sit against the right edge at their
                // natural width; full-bleed they read as bars, not controls.
                SettingsRow(L10n.string("settings_alignment"), carded: false) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { settings.textAlignment },
                            set: { align in onUpdateSettings { $0.textAlignment = align } }
                        )
                    ) {
                        Text(L10n.string("settings_align_justify")).tag("justify")
                        Text(L10n.string("settings_align_left")).tag("left")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 190)
                }

                SettingsRow(L10n.string("settings_hyphenation"), carded: false) {
                    Toggle("", isOn: Binding(
                        get: { settings.hyphenation },
                        set: { v in onUpdateSettings { $0.hyphenation = v } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            FoldSection(
                L10n.string("settings_zh_conv"),
                isExpanded: $showMoreTypography,
                // Always show a summary, including the default: an empty right side on
                // the default setting made the row look broken next to the others.
                summary: L10n.string("settings_zh_\(settings.chineseConversion)")
            ) {
                Picker(
                    L10n.string("settings_zh_conv"),
                    selection: Binding(
                        get: { settings.chineseConversion },
                        set: { k in onUpdateSettings { $0.chineseConversion = k } }
                    )
                ) {
                    Text(L10n.string("settings_zh_none")).tag("none")
                    Text(L10n.string("settings_zh_t2s")).tag("t2s")
                    Text(L10n.string("settings_zh_s2t")).tag("s2t")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            FoldSection(
                L10n.string("settings_page_numbering"),
                isExpanded: $showPageNumbering,
                summary: headerFooterSummary
            ) {
                SettingsRow(L10n.string("settings_show_header"), carded: false) {
                    Toggle("", isOn: Binding(get: { settings.showHeader }, set: { v in onUpdateSettings { $0.showHeader = v } }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                SettingsRow(L10n.string("settings_show_footer"), carded: false) {
                    Toggle("", isOn: Binding(get: { settings.showFooter }, set: { v in onUpdateSettings { $0.showFooter = v } }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                labeledStepper(L10n.string("settings_hf_font_size"), value: Int(settings.headerFooterFontSizeSp.rounded()), range: 10...18, step: 1, suffix: "pt", carded: false) { v in
                    onUpdateSettings { $0.headerFooterFontSizeSp = Double(v) }
                }
            }

            FoldSection(
                L10n.string("settings_columns_writing"),
                isExpanded: $showColumns,
                summary: L10n.string("settings_col_\(settings.columnMode)")
            ) {
                Picker(
                    L10n.string("settings_columns_writing"),
                    selection: Binding(
                        get: { settings.columnMode },
                        set: { k in onUpdateSettings { $0.columnMode = k } }
                    )
                ) {
                    Text(L10n.string("settings_col_auto")).tag("auto")
                    Text(L10n.string("settings_col_single")).tag("single")
                    Text(L10n.string("settings_col_double")).tag("double")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            // Chapter splitting is a TXT-only concern; the encoding picker is gone
            // because the format crate detects encoding per file.
            if isTxt {
                FoldSection(L10n.string("settings_txt_chapter_split"), isExpanded: $showChapterSplit) {
                    TextField(
                        L10n.string("settings_txt_regex_label"),
                        text: $regexInput,
                        prompt: Text(L10n.string("settings_txt_regex_label"))
                    )
                    .textFieldStyle(.roundedBorder)

                    Button(L10n.string("settings_txt_reindex_btn")) {
                        onTxtReindexRegex(regexInput)
                    }
                }
            }
        }
    }

    /// iOS layout: native grouped Form with Sections and DisclosureGroups.
    ///
    /// Kept separate from `readingSections` rather than sharing one tree with `#if`
    /// sprinkled through it: the two platforms want genuinely different grouping
    /// primitives (Form Sections vs custom cards), and interleaving them made both
    /// harder to read.
    @ViewBuilder
    private var iosReadingSections: some View {
        if !isGlobalDefaultMode && isPdf {
            CompactSection(L10n.string("settings_reading_flow")) {
                Text(L10n.string("settings_pdf_fixed_layout_note"))
                    .font(.caption)
                    .foregroundColor(.secondary)

                CompactToggleRow(
                    systemImage: "arrow.left.and.right",
                    title: L10n.string("settings_pdf_fit_width"),
                    isOn: Binding(get: { pdfFitWidth }, set: { _ in onTogglePdfFitWidth() })
                )
                CompactToggleRow(
                    systemImage: "rectangle.split.2x1",
                    title: L10n.string("settings_pdf_cover_solo"),
                    isOn: Binding(get: { pdfKeepCoverSpread }, set: { _ in onTogglePdfKeepCover() })
                )
            }
        } else {
            iosAppearanceSection
            iosFontSection
            iosLayoutSection
            if isTxt {
                iosChapterSplitSection
            }
        }
    }

    /// Appearance: colour mode as a compact segmented control, then the theme grid.
    ///
    /// A grid of page swatches shows what a theme looks like at a glance, which a list of
    /// names could not; this is the layout Apple Books uses for the same reason.
    private var iosAppearanceSection: some View {
        CompactSection(L10n.string("settings_color_mode")) {
            Picker("", selection: Binding(
                get: { settings.colorMode },
                set: { k in onUpdateSettings { $0.colorMode = k } }
            )) {
                Text(L10n.string("settings_color_system")).tag("system")
                Text(L10n.string("settings_color_light")).tag("light")
                Text(L10n.string("settings_color_dark")).tag("dark")
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            let isDarkGroup = resolvesDark
            let builtins = BUILTIN_THEME_PRESETS.filter { $0.isDark == isDarkGroup }
            let customs = settings.customThemes.filter { $0.isDark == isDarkGroup }
            let activePreset = isDarkGroup ? settings.darkThemePreset : settings.lightThemePreset
            let activeCustom = isDarkGroup ? settings.darkCustomThemeId : settings.lightCustomThemeId

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 12) {
                ForEach(builtins, id: \.id) { preset in
                    ThemeSwatch(
                        name: themePresetLabel(preset.id),
                        bgHex: preset.bgHex,
                        fgHex: preset.fgHex,
                        isSelected: activePreset == preset.id,
                        action: {
                            onUpdateSettings {
                                if isDarkGroup {
                                    $0.darkThemePreset = preset.id
                                    $0.darkCustomThemeId = nil
                                } else {
                                    $0.lightThemePreset = preset.id
                                    $0.lightCustomThemeId = nil
                                }
                            }
                        }
                    )
                }
                ForEach(customs) { ct in
                    ThemeSwatch(
                        name: ct.name,
                        bgHex: ct.backgroundHex,
                        fgHex: ct.textHex,
                        isSelected: activePreset == "custom" && activeCustom == ct.id,
                        isCustom: true,
                        action: {
                            onUpdateSettings {
                                if isDarkGroup {
                                    $0.darkThemePreset = "custom"
                                    $0.darkCustomThemeId = ct.id
                                } else {
                                    $0.lightThemePreset = "custom"
                                    $0.lightCustomThemeId = ct.id
                                }
                            }
                        }
                    )
                }

                // The tile that opens the custom-theme creator, matching Apple Books'
                // "Custom" entry rather than hiding it behind a menu.
                Button {
                    customThemeCreatorIsDark = isDarkGroup
                    showCustomThemeCreator = true
                } label: {
                    VStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .frame(height: 58)
                            .overlay(
                                Image(systemName: "plus")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundColor(.secondary)
                            )
                        Text(L10n.string("settings_theme_new"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
    }

    private var iosFontSection: some View {
        CompactSection(L10n.string("settings_font_section")) {
            CompactMenuRow(
                systemImage: "textformat",
                title: L10n.string("settings_font_section"),
                options: [
                    (value: "lxgw-wenkai", label: L10n.string("settings_font_wenkai")),
                    (value: "serif", label: L10n.string("settings_font_serif")),
                    (value: "sans-serif", label: L10n.string("settings_font_sans")),
                    (value: "monospace", label: L10n.string("settings_font_mono")),
                ],
                selection: Binding<String>(
                    get: { settings.fontFamily },
                    set: { sel in onUpdateSettings { $0.customFontId = nil; $0.fontFamily = sel } }
                )
            )

            IconSliderRow(
                systemImage: "textformat.size",
                title: L10n.string("settings_font_size"),
                valueText: "\(Int(settings.fontSizeSp.rounded())) pt",
                value: Binding(
                    get: { settings.fontSizeSp },
                    set: { v in onUpdateSettings { $0.fontSizeSp = v.rounded() } }
                ),
                range: 12...40,
                step: 1
            )

            IconSliderRow(
                systemImage: "bold",
                title: L10n.string("settings_font_weight"),
                valueText: "\(settings.fontWeight)",
                value: Binding(
                    get: { Double(settings.fontWeight) },
                    set: { v in onUpdateSettings { $0.fontWeight = Int((v / 100).rounded()) * 100 } }
                ),
                range: 300...700,
                step: 100
            )
        }
    }

    private var iosLayoutSection: some View {
        CompactSection(L10n.string("settings_more_options")) {
            IconSliderRow(
                systemImage: "line.3.horizontal",
                title: L10n.string("settings_line_height"),
                valueText: String(format: "%.2f", settings.lineHeight),
                value: Binding(
                    get: { settings.lineHeight },
                    set: { v in onUpdateSettings { $0.lineHeight = (v * 100).rounded() / 100 } }
                ),
                range: 1.1...2.4,
                step: 0.05
            )

            IconSliderRow(
                systemImage: "text.alignleft",
                title: L10n.string("settings_para_spacing"),
                valueText: String(format: "%.1f em", settings.paragraphSpacingEm),
                value: Binding(
                    get: { settings.paragraphSpacingEm },
                    set: { v in onUpdateSettings { $0.paragraphSpacingEm = (v * 10).rounded() / 10 } }
                ),
                range: 0...2,
                step: 0.1
            )

            IconSliderRow(
                systemImage: "textformat.characters",
                title: L10n.string("settings_letter_spacing"),
                valueText: String(format: "%.1f px", settings.letterSpacingPx),
                value: Binding(
                    get: { settings.letterSpacingPx },
                    set: { v in onUpdateSettings { $0.letterSpacingPx = (v * 10).rounded() / 10 } }
                ),
                range: -0.5...4,
                step: 0.1
            )

            IconSliderRow(
                systemImage: "arrow.right.to.line",
                title: L10n.string("settings_first_indent"),
                valueText: "\(settings.textIndentEm) em",
                value: Binding(
                    get: { Double(settings.textIndentEm) },
                    set: { v in onUpdateSettings { $0.textIndentEm = Int(v.rounded()) } }
                ),
                range: 0...3,
                step: 1
            )

            IconSliderRow(
                systemImage: "arrow.left.and.right",
                title: L10n.string("settings_margin_left"),
                valueText: "\(settings.marginLeftDp) pt",
                value: Binding(
                    get: { Double(settings.marginLeftDp) },
                    set: { v in onUpdateSettings { $0.marginLeftDp = Int(v.rounded()) } }
                ),
                range: 8...72,
                step: 4
            )

            CompactMenuRow(
                systemImage: "text.aligncenter",
                title: L10n.string("settings_alignment"),
                options: [
                    (value: "justify", label: L10n.string("settings_align_justify")),
                    (value: "left", label: L10n.string("settings_align_left")),
                ],
                selection: Binding(
                    get: { settings.textAlignment },
                    set: { align in onUpdateSettings { $0.textAlignment = align } }
                )
            )

            CompactMenuRow(
                systemImage: "character",
                title: L10n.string("settings_zh_conv"),
                options: [
                    (value: "none", label: L10n.string("settings_zh_none")),
                    (value: "t2s", label: L10n.string("settings_zh_t2s")),
                    (value: "s2t", label: L10n.string("settings_zh_s2t")),
                ],
                selection: Binding(
                    get: { settings.chineseConversion },
                    set: { k in onUpdateSettings { $0.chineseConversion = k } }
                )
            )

            CompactMenuRow(
                systemImage: "rectangle.split.2x1",
                title: L10n.string("settings_columns_writing"),
                options: [
                    (value: "auto", label: L10n.string("settings_col_auto")),
                    (value: "single", label: L10n.string("settings_col_single")),
                    (value: "double", label: L10n.string("settings_col_double")),
                ],
                selection: Binding(
                    get: { settings.columnMode },
                    set: { k in onUpdateSettings { $0.columnMode = k } }
                )
            )

            CompactToggleRow(
                systemImage: "textformat",
                title: L10n.string("settings_hyphenation"),
                isOn: Binding(
                    get: { settings.hyphenation },
                    set: { v in onUpdateSettings { $0.hyphenation = v } }
                )
            )

            CompactToggleRow(
                systemImage: "text.alignleft",
                title: L10n.string("settings_show_header"),
                isOn: Binding(get: { settings.showHeader }, set: { v in onUpdateSettings { $0.showHeader = v } })
            )

            CompactToggleRow(
                systemImage: "number",
                title: L10n.string("settings_show_footer"),
                isOn: Binding(get: { settings.showFooter }, set: { v in onUpdateSettings { $0.showFooter = v } })
            )
        }
    }

    private var iosChapterSplitSection: some View {
        CompactSection(L10n.string("settings_txt_chapter_split")) {
            TextField(
                L10n.string("settings_txt_regex_label"),
                text: $regexInput,
                prompt: Text(L10n.string("settings_txt_regex_label"))
            )
            .font(.caption.monospaced())
            .textFieldStyle(.roundedBorder)

            Button(L10n.string("settings_txt_reindex_btn")) {
                onTxtReindexRegex(regexInput)
            }
            .font(.caption)
        }
    }

    /// The theme summary shown on the macOS fold, following the active colour mode so
    /// it reports the theme the reader is actually looking at.
    private var themeSummary: String {
        L10n.string(resolvesDark ? "settings_dark_theme" : "settings_light_theme")
            + ": " + themePresetLabel(resolvesDark ? settings.darkThemePreset : settings.lightThemePreset)
    }

    /// Integer stepper: discrete values such as margins and font size.
    private func labeledStepper(
        _ title: String,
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
        canDec: Bool,
        canInc: Bool,
        carded: Bool = true,
        onDec: @escaping () -> Void,
        onInc: @escaping () -> Void
    ) -> some View {
        SettingsRow(title, carded: carded) {
            HStack(spacing: 8) {
                stepperButton("minus", enabled: canDec, action: onDec)
                // Centred, not trailing: a fixed trailing-aligned box left the minus
                // button stranded far from its value, which read as misaligned.
                Text(valueText)
                    .font(.body)
                    .monospacedDigit()
                    .frame(minWidth: 58)
                    .multilineTextAlignment(.center)
                stepperButton("plus", enabled: canInc, action: onInc)
            }
        }
    }

    private func stepperButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .frame(width: 26, height: 26)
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
                                    selected ? Color.accentColor : Color.gray.opacity(0.35),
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
    }
}

