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
    var onResetToDefaults: (() -> Void)? = nil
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
                HStack {
                    Text(L10n.string("settings_sheet_title"))
                        .font(.headline)
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 2)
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

            Form {
                if isGlobalDefaultMode && !showInlineHeader {
                    Section {
                        Text(L10n.string(isTablet ? "settings_global_banner_tablet" : "settings_global_banner_phone"))
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }

                // The theme fold leads the folds: it is the one a reader is most
                // likely to revisit, and it sits under the colour mode it refines.
                readingSections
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

    /// A disclosure row whose whole header is tappable.
    ///
    /// macOS's DisclosureGroup only toggles from the chevron, so clicking the title
    /// did nothing, and .formStyle(.grouped) draws every DisclosureGroup as its own
    /// card, splitting one Section into a stack of boxes. Drawing the header here and
    /// animating the content keeps both platforms consistent.
    ///
    /// [summary] shows the current value while collapsed, so a folded row still tells
    /// you what it is set to instead of being an opaque label.
    private func foldSection<Content: View>(
        _ title: String,
        isExpanded: Binding<Bool>,
        summary: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                isExpanded.wrappedValue.toggle()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                        .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
                        .frame(width: 12)
                    Text(title)
                        .font(.body)
                        .foregroundColor(.primary)
                    Spacer(minLength: 8)
                    if !isExpanded.wrappedValue, let summary, !summary.isEmpty {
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

            if isExpanded.wrappedValue {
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
        .animation(.easeInOut(duration: 0.18), value: isExpanded.wrappedValue)
    }

    @ViewBuilder
    private var themeGroup: some View {
        foldSection(
            L10n.string("settings_themes"),
            isExpanded: $showThemes,
            summary: L10n.string("settings_light_theme") + ": " + themePresetLabel(settings.lightThemePreset)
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

    /// Reading: everything about how the text flows.
    @ViewBuilder
    private var readingSections: some View {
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
            EmptyView()
        } else {
            // Colour mode and its themes answer one question, so they share a block.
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

                themeGroup
            }

            Section {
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

                labeledStepper(L10n.string("settings_font_size"), value: Int(settings.fontSizeSp.rounded()), range: 12...40, step: 1, suffix: "pt") { v in
                    onUpdateSettings { $0.fontSizeSp = Double(v) }
                }

                labeledStepper(L10n.string("settings_font_weight"), value: settings.fontWeight, range: 300...700, step: 100, suffix: "") { v in
                    onUpdateSettings { $0.fontWeight = v }
                }
            }

            // One block carries the heading and every fold beneath it.
            Section(L10n.string("settings_more_options")) {
                foldSection(
                    L10n.string("settings_page_margins_short"),
                    isExpanded: $showMargins,
                    summary: "\(settings.marginTopDp)/\(settings.marginBottomDp)/\(settings.marginLeftDp)/\(settings.marginRightDp) pt"
                ) {
                    labeledStepper(L10n.string("settings_margin_top"), value: settings.marginTopDp, range: 0...72) { v in
                        onUpdateSettings { $0.marginTopDp = v }
                    }
                    labeledStepper(L10n.string("settings_margin_bottom"), value: settings.marginBottomDp, range: 0...72) { v in
                        onUpdateSettings { $0.marginBottomDp = v }
                    }
                    labeledStepper(L10n.string("settings_margin_left"), value: settings.marginLeftDp, range: 8...72) { v in
                        onUpdateSettings { $0.marginLeftDp = v }
                    }
                    labeledStepper(L10n.string("settings_margin_right"), value: settings.marginRightDp, range: 8...72) { v in
                        onUpdateSettings { $0.marginRightDp = v }
                    }
                }

                foldSection(
                    L10n.string("settings_more_spacing"),
                    isExpanded: $showMoreSpacing,
                    summary: String(format: "%.2f", settings.lineHeight)
                ) {
                    // Line height lives here: rarer than alignment for most readers.
                    labeledStepper(L10n.string("settings_line_height"), value: settings.lineHeight, range: 1.1...2.4, step: 0.05, decimals: 2) { v in
                        onUpdateSettings { $0.lineHeight = v }
                    }

                    labeledStepper(L10n.string("settings_para_spacing"), value: settings.paragraphSpacingEm, range: 0.0...2.0, step: 0.1, decimals: 1, suffix: " em") { v in
                        onUpdateSettings { $0.paragraphSpacingEm = v }
                    }

                    labeledStepper(L10n.string("settings_letter_spacing"), value: settings.letterSpacingPx, range: -0.5...4.0, step: 0.1, decimals: 1, suffix: " px") { v in
                        onUpdateSettings { $0.letterSpacingPx = v }
                    }

                    labeledStepper(L10n.string("settings_first_indent"), value: settings.textIndentEm, range: 0...3, step: 1, suffix: "em") { v in
                        onUpdateSettings { $0.textIndentEm = v }
                    }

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

                foldSection(
                    L10n.string("settings_zh_conv"),
                    isExpanded: $showMoreTypography,
                    summary: settings.chineseConversion == "none" ? nil : L10n.string("settings_zh_\(settings.chineseConversion)")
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
                }

                foldSection(
                    L10n.string("settings_page_numbering"),
                    isExpanded: $showPageNumbering,
                    summary: String(format: "%dpt", Int(settings.headerFooterFontSizeSp.rounded()))
                ) {
                    Toggle(L10n.string("settings_show_header"), isOn: Binding(get: { settings.showHeader }, set: { v in onUpdateSettings { $0.showHeader = v } }))
                    Toggle(L10n.string("settings_show_footer"), isOn: Binding(get: { settings.showFooter }, set: { v in onUpdateSettings { $0.showFooter = v } }))
                    labeledStepper(L10n.string("settings_hf_font_size"), value: Int(settings.headerFooterFontSizeSp.rounded()), range: 10...18, step: 1, suffix: "pt") { v in
                        onUpdateSettings { $0.headerFooterFontSizeSp = Double(v) }
                    }
                }

                foldSection(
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
                foldSection(L10n.string("settings_txt_chapter_split"), isExpanded: $showChapterSplit) {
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
    }

    /// Integer stepper: discrete values such as margins and font size.
    private func labeledStepper(
        _ title: String,
        value: Int,
        range: ClosedRange<Int>,
        step: Int = 4,
        suffix: String = "pt",
        onChange: @escaping (Int) -> Void
    ) -> some View {
        stepperRow(
            title,
            "\(value) \(suffix)",
            canDec: value > range.lowerBound,
            canInc: value < range.upperBound,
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
        onChange: @escaping (Double) -> Void
    ) -> some View {
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        return stepperRow(
            title,
            String(format: "%.\(decimals)f", clamped) + suffix,
            canDec: clamped > range.lowerBound,
            canInc: clamped < range.upperBound,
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
        onDec: @escaping () -> Void,
        onInc: @escaping () -> Void
    ) -> some View {
        HStack {
            // .body, not .subheadline: Form renders its other rows at body size, so a
            // smaller face made these four rows look like a different control.
            Text(title)
                .font(.body)
            Spacer()
            HStack(spacing: 10) {
                stepperButton("minus", enabled: canDec, action: onDec)
                Text(valueText)
                    .font(.body)
                    .monospacedDigit()
                    .frame(minWidth: 62, alignment: .trailing)
                stepperButton("plus", enabled: canInc, action: onInc)
            }
        }
        .padding(.vertical, 3)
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

