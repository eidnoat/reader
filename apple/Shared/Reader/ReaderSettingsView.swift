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
    var hasBookOverride: Bool = false
    var isTxt: Bool = false
    var isPdf: Bool = false
    var txtEncoding: String = "UTF-8"
    var txtCustomRegex: String? = nil
    var pdfFitWidth: Bool = true
    var pdfKeepCoverSpread: Bool = true
    var showInlineHeader: Bool = true

    var onUpdateSettings: (_ transform: (inout ViewSettingsState) -> Void) -> Void
    var onResetToDefaults: (() -> Void)? = nil
    var onTxtEncodingChange: (String) -> Void = { _ in }
    var onTxtReindexRegex: (String?) -> Void = { _ in }
    var onTogglePdfFitWidth: () -> Void = {}
    var onTogglePdfKeepCover: () -> Void = {}
    var onDismiss: (() -> Void)? = nil

    @State private var selectedTab = 0
    @State private var showCustomThemeCreator = false
    @State private var customThemeCreatorIsDark = false
    @State private var regexInput: String = ""
    @State private var advancedLayoutExpanded = false

    private var tabKeys: [String] {
        if isGlobalDefaultMode {
            return ["settings_tab_typography", "settings_tab_style", "settings_tab_layout"]
        }
        return ["settings_tab_typography", "settings_tab_style", "settings_tab_layout", "settings_tab_theme"]
    }

    var body: some View {
        VStack(spacing: 0) {
            if showInlineHeader {
                HStack(spacing: 10) {
                    if isGlobalDefaultMode {
                        Text(L10n.string(isTablet ? "settings_global_banner_tablet" : "settings_global_banner_phone"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text(L10n.string(hasBookOverride ? "settings_scope_book_custom" : "settings_scope_book_following_default"))
                            .font(.headline)
                        Spacer()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 8)
            }

            Picker("", selection: $selectedTab) {
                ForEach(Array(tabKeys.enumerated()), id: \.offset) { idx, key in
                    Text(L10n.string(key)).tag(idx)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            if !isGlobalDefaultMode && !isPdf && selectedTab <= 1 {
                stylePreviewStrip
            }

            Form {
                if isGlobalDefaultMode && !showInlineHeader {
                    Section {
                        Text(L10n.string(isTablet ? "settings_global_banner_tablet" : "settings_global_banner_phone"))
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }

                switch min(selectedTab, tabKeys.count - 1) {
                case 0: typographySections
                case 1: styleSections
                case 2: layoutSections
                default: themeAndBookSections
                }
            }
            #if os(macOS)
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
        }
        .onAppear {
            regexInput = txtCustomRegex ?? ""
        }
        .onChange(of: txtCustomRegex) { newVal in
            regexInput = newVal ?? ""
        }
    }

    /// A sample paragraph rendered with the live settings, so sliders are not blind.
    @ViewBuilder
    private var stylePreviewStrip: some View {
        let scaled = min(max(settings.fontSizeSp * 0.62, 11), 20)
        VStack(alignment: .leading, spacing: 2) {
            Text(L10n.string("settings_preview_heading"))
                .font(.caption2)
                .foregroundColor(.secondary)
            Text(L10n.string("settings_preview_sample"))
                .font(.system(size: scaled, weight: previewFontWeight))
                .lineSpacing(max(settings.lineHeight - 1.0, 0) * scaled * 0.5)
                .kerning(settings.letterSpacingPx)
                .multilineTextAlignment(settings.textAlignment == "justify" ? .leading : .leading)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.secondary.opacity(0.08))
        )
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }

    private var previewFontWeight: Font.Weight {
        switch settings.fontWeight {
        case ..<400: return .light
        case 400..<500: return .regular
        case 500..<600: return .medium
        case 600..<700: return .semibold
        default: return .bold
        }
    }

    @ViewBuilder
    private var typographySections: some View {
        if !isGlobalDefaultMode && isPdf {
            Section {
                Text(L10n.string("settings_pdf_fixed_layout_note"))
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        } else {
            Section(L10n.string("settings_font_section")) {
                Picker(
                    L10n.string("settings_font_section"),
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

                labeledSlider(L10n.string("settings_font_size"), "\(Int(settings.fontSizeSp.rounded())) pt", value: settings.fontSizeSp, range: 12...40) { v in
                    onUpdateSettings { $0.fontSizeSp = v.rounded() }
                }

                Picker(
                    L10n.string("settings_font_weight"),
                    selection: Binding(
                        get: { settings.fontWeight },
                        set: { w in onUpdateSettings { $0.fontWeight = w } }
                    )
                ) {
                    ForEach([300, 400, 500, 600, 700], id: \.self) { w in
                        Text("\(w)").tag(w)
                    }
                }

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
            }
        }
    }

    @ViewBuilder
    private var styleSections: some View {
        if isPdf {
            Section {
                Text(L10n.string("settings_pdf_fixed_layout_note"))
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        } else {
            Section(L10n.string("settings_readability")) {
                labeledSlider(L10n.string("settings_line_height"), String(format: "%.2f", settings.lineHeight), value: settings.lineHeight, range: 1.1...2.4) { v in
                    onUpdateSettings { $0.lineHeight = (v * 20).rounded() / 20 }
                }

                labeledSlider(L10n.string("settings_para_spacing"), String(format: "%.1f em", settings.paragraphSpacingEm), value: settings.paragraphSpacingEm, range: 0.0...2.0) { v in
                    onUpdateSettings { $0.paragraphSpacingEm = (v * 10).rounded() / 10 }
                }

                labeledSlider(L10n.string("settings_letter_spacing"), String(format: "%.1f px", settings.letterSpacingPx), value: settings.letterSpacingPx, range: -0.5...4.0) { v in
                    onUpdateSettings { $0.letterSpacingPx = (v * 10).rounded() / 10 }
                }
            }

            Section {
                Picker(
                    L10n.string("settings_first_indent"),
                    selection: Binding(
                        get: { settings.textIndentEm },
                        set: { em in onUpdateSettings { $0.textIndentEm = em } }
                    )
                ) {
                    ForEach(0...3, id: \.self) { em in
                        Text("\(em)em").tag(em)
                    }
                }
                .pickerStyle(.segmented)

                Picker(
                    L10n.string("settings_alignment"),
                    selection: Binding(
                        get: { settings.textAlignment },
                        set: { align in onUpdateSettings { $0.textAlignment = align } }
                    )
                ) {
                    Text(L10n.string("settings_align_justify")).tag("justify")
                    Text(L10n.string("settings_align_left")).tag("left")
                }
                .pickerStyle(.segmented)

                Toggle(L10n.string("settings_hyphenation"), isOn: Binding(
                    get: { settings.hyphenation },
                    set: { v in onUpdateSettings { $0.hyphenation = v } }
                ))
            }
        }
    }

    /// Theme picks a paint job; TXT encoding / chapter regex / EPUB overrides change what is
    /// displayed, not how it looks. They live together in their own tab on book-scoped panels.
    @ViewBuilder
    private var themeAndBookSections: some View {
        themeSections

        if !isGlobalDefaultMode {
            Section(L10n.string("settings_content_ops")) {
                Text(L10n.string("settings_book_ops_desc"))
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            if !isTxt {
                Section(L10n.string("settings_epub_overrides")) {
                    Toggle(L10n.string("settings_override_font"), isOn: Binding(
                        get: { settings.overrideBookFont },
                        set: { v in onUpdateSettings { $0.overrideBookFont = v } }
                    ))
                    Toggle(L10n.string("settings_override_layout"), isOn: Binding(
                        get: { settings.overrideBookLayout },
                        set: { v in onUpdateSettings { $0.overrideBookLayout = v } }
                    ))
                    Toggle(L10n.string("settings_override_color"), isOn: Binding(
                        get: { settings.overrideBookColor },
                        set: { v in onUpdateSettings { $0.overrideBookColor = v } }
                    ))
                }
            }

            if isTxt {
                Section(L10n.format("settings_txt_encoding_fmt", txtEncoding)) {
                    Picker(
                        L10n.format("settings_txt_encoding_fmt", txtEncoding),
                        selection: Binding(
                            get: { txtEncoding },
                            set: { onTxtEncodingChange($0) }
                        )
                    ) {
                        ForEach(["UTF-8", "GB18030", "Big5", "Shift_JIS", "UTF-16LE"], id: \.self) { enc in
                            Text(enc).tag(enc)
                        }
                    }

                    #if os(macOS)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(L10n.string("settings_txt_regex_label"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("", text: $regexInput, prompt: Text(L10n.string("settings_txt_regex_label")))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                    }
                    #else
                    TextField(L10n.string("settings_txt_regex_label"), text: $regexInput)
                    #endif
                    Button(L10n.string("settings_txt_reindex_btn")) {
                        onTxtReindexRegex(regexInput)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var themeSections: some View {
        Section {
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

        Section {
            Toggle(L10n.string("settings_dim_images"), isOn: Binding(
                get: { settings.dimImagesInDark },
                set: { v in onUpdateSettings { $0.dimImagesInDark = v } }
            ))
            Toggle(L10n.string("settings_invert_transparent"), isOn: Binding(
                get: { settings.invertTransparentImagesInDark },
                set: { v in onUpdateSettings { $0.invertTransparentImagesInDark = v } }
            ))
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

    private var currentMarginPreset: String {
        if settings.marginTopDp == 4 && settings.marginBottomDp == 8 && settings.marginLeftDp == 12 && settings.marginRightDp == 12 {
            return "compact"
        }
        if settings.marginTopDp == 12 && settings.marginBottomDp == 14 && settings.marginLeftDp == 18 && settings.marginRightDp == 18 {
            return "standard"
        }
        if settings.marginTopDp == 28 && settings.marginBottomDp == 24 && settings.marginLeftDp == 32 && settings.marginRightDp == 32 {
            return "wide"
        }
        return "custom"
    }

    @ViewBuilder
    private var layoutSections: some View {
        if !isGlobalDefaultMode && isPdf {
            // PDF is fixed-layout: no columns/margins/typography, just page-turn behaviour.
            Section(L10n.string("settings_reading_flow")) {
                Toggle(L10n.string("settings_pdf_fit_width"), isOn: Binding(get: { pdfFitWidth }, set: { _ in onTogglePdfFitWidth() }))
                Toggle(L10n.string("settings_pdf_cover_solo"), isOn: Binding(get: { pdfKeepCoverSpread }, set: { _ in onTogglePdfKeepCover() }))
            }
        } else {
            Section(L10n.string("settings_columns_writing")) {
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

            Section(L10n.string("settings_margins")) {
                Picker(
                    L10n.string("settings_margins"),
                    selection: Binding(
                        get: { currentMarginPreset },
                        set: { preset in
                            switch preset {
                            case "compact":
                                onUpdateSettings { $0.marginTopDp = 4; $0.marginBottomDp = 8; $0.marginLeftDp = 12; $0.marginRightDp = 12 }
                            case "standard":
                                onUpdateSettings { $0.marginTopDp = 12; $0.marginBottomDp = 14; $0.marginLeftDp = 18; $0.marginRightDp = 18 }
                            case "wide":
                                onUpdateSettings { $0.marginTopDp = 28; $0.marginBottomDp = 24; $0.marginLeftDp = 32; $0.marginRightDp = 32 }
                            default:
                                break
                            }
                        }
                    )
                ) {
                    Text(L10n.string("settings_margin_compact")).tag("compact")
                    Text(L10n.string("settings_margin_standard")).tag("standard")
                    Text(L10n.string("settings_margin_wide")).tag("wide")
                    if currentMarginPreset == "custom" {
                        Text(L10n.string("settings_margin_custom")).tag("custom")
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Section {
                DisclosureGroup(isExpanded: $advancedLayoutExpanded) {
                    labeledSlider(L10n.string("settings_margin_top"), "\(settings.marginTopDp) pt", value: Double(settings.marginTopDp), range: 0...72) { v in
                        onUpdateSettings { $0.marginTopDp = Int(v.rounded()) }
                    }
                    labeledSlider(L10n.string("settings_margin_bottom"), "\(settings.marginBottomDp) pt", value: Double(settings.marginBottomDp), range: 0...72) { v in
                        onUpdateSettings { $0.marginBottomDp = Int(v.rounded()) }
                    }
                    labeledSlider(L10n.string("settings_margin_left"), "\(settings.marginLeftDp) pt", value: Double(settings.marginLeftDp), range: 8...72) { v in
                        onUpdateSettings { $0.marginLeftDp = Int(v.rounded()) }
                    }
                    labeledSlider(L10n.string("settings_margin_right"), "\(settings.marginRightDp) pt", value: Double(settings.marginRightDp), range: 8...72) { v in
                        onUpdateSettings { $0.marginRightDp = Int(v.rounded()) }
                    }

                    Toggle(L10n.string("settings_show_header"), isOn: Binding(get: { settings.showHeader }, set: { v in onUpdateSettings { $0.showHeader = v } }))
                    Toggle(L10n.string("settings_show_footer"), isOn: Binding(get: { settings.showFooter }, set: { v in onUpdateSettings { $0.showFooter = v } }))
                    labeledSlider(L10n.string("settings_hf_font_size"), "\(Int(settings.headerFooterFontSizeSp.rounded())) pt", value: settings.headerFooterFontSizeSp, range: 10...18) { v in
                        onUpdateSettings { $0.headerFooterFontSizeSp = v.rounded() }
                    }
                } label: {
                    Text(L10n.string("settings_advanced_label"))
                        .font(.subheadline.weight(.medium))
                }
            } header: {
                Text(L10n.string("settings_page_numbering"))
            }
        }
    }

    @ViewBuilder
    private func labeledSlider(_ title: String, _ valueText: String, value: Double, range: ClosedRange<Double>, onChange: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.subheadline)
                Spacer()
                Text(valueText)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.secondary)
                    .monospacedDigit()
            }
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: onChange), in: range)
        }
        .padding(.vertical, 2)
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

