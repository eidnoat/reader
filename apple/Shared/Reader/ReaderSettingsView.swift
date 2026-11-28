import SwiftUI
import UniformTypeIdentifiers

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

private var fontImportTypes: [UTType] {
    var types: [UTType] = [.font]
    for ext in ["ttf", "otf", "woff", "woff2"] {
        if let ut = UTType(filenameExtension: ext) { types.append(ut) }
    }
    return types
}

struct ViewSettingsEditor: View {
    @Environment(\.colorScheme) private var colorScheme
    let settings: ViewSettingsState
    let customFonts: [CustomAssetDto]
    let customTextures: [CustomAssetDto]
    let isGlobalDefaultMode: Bool
    let isTablet: Bool
    var hasBookOverride: Bool = false
    var isTxt: Bool = false
    var isPdf: Bool = false
    var txtEncoding: String = "UTF-8"
    var txtCustomRegex: String? = nil
    var pdfFitWidth: Bool = true
    var pdfKeepCoverSpread: Bool = true

    var onUpdateSettings: (_ transform: (inout ViewSettingsState) -> Void) -> Void
    var onResetToDefaults: (() -> Void)? = nil
    var onImportCustomAsset: (_ kind: String, _ url: URL) -> Void
    var onDeleteCustomAsset: (CustomAssetDto) -> Void
    var onTxtEncodingChange: (String) -> Void = { _ in }
    var onTxtReindexRegex: (String?) -> Void = { _ in }
    var onTogglePdfFitWidth: () -> Void = {}
    var onTogglePdfKeepCover: () -> Void = {}
    var onDismiss: (() -> Void)? = nil

    @State private var selectedTab = 0
    @State private var showFontPicker = false
    @State private var showTexturePicker = false
    @State private var showCustomThemeCreator = false
    @State private var regexInput: String = ""

    private let tabKeys = [
        "settings_tab_typography",
        "settings_tab_theme",
        "settings_tab_layout",
        "settings_tab_interaction",
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if isGlobalDefaultMode {
                    Text(L10n.string(isTablet ? "settings_global_banner_tablet" : "settings_global_banner_phone"))
                        .font(.caption)
                        .foregroundColor(AppTheme.onSurfaceVariant(colorScheme))
                } else {
                    Text(L10n.string(hasBookOverride ? "settings_scope_book_custom" : "settings_scope_book_following_default"))
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if hasBookOverride, let onResetToDefaults {
                        Button(L10n.string("settings_reset_default_btn"), action: onResetToDefaults)
                            .font(.caption.weight(.medium))
                    }
                }
                if let onDismiss {
                    Spacer()
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Picker("", selection: $selectedTab) {
                ForEach(0..<tabKeys.count, id: \.self) { idx in
                    Text(L10n.string(tabKeys[idx])).tag(idx)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch selectedTab {
                    case 0: typographyTab
                    case 1: themeTab
                    case 2: layoutTab
                    default: interactionTab
                    }
                }
                .padding(16)
            }
        }
        .fileImporter(isPresented: $showFontPicker, allowedContentTypes: fontImportTypes, allowsMultipleSelection: false) { res in
            if case .success(let urls) = res, let u = urls.first { onImportCustomAsset("font", u) }
        }
        .fileImporter(isPresented: $showTexturePicker, allowedContentTypes: [.image], allowsMultipleSelection: false) { res in
            if case .success(let urls) = res, let u = urls.first { onImportCustomAsset("texture", u) }
        }
        .sheet(isPresented: $showCustomThemeCreator) {
            CustomThemeCreatorSheet(
                onCreate: { item in
                    showCustomThemeCreator = false
                    onUpdateSettings {
                        $0.customThemes.append(item)
                        $0.themePreset = "custom"
                        $0.activeCustomThemeId = item.id
                        $0.colorMode = item.isDark ? "dark" : "light"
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

    @ViewBuilder
    private var typographyTab: some View {
        if !isGlobalDefaultMode && isPdf {
            Text(L10n.string("settings_pdf_fixed_layout_note"))
                .font(.caption)
                .foregroundColor(AppTheme.onSurfaceVariant(colorScheme))
        } else {
            Text(L10n.string("settings_font_section")).font(.subheadline.weight(.semibold))
            FlowWrapLayout(spacing: 8) {
                ForEach([("serif", "settings_font_serif"), ("sans-serif", "settings_font_sans"), ("monospace", "settings_font_mono")], id: \.0) { id, key in
                    chipButton(L10n.string(key), selected: settings.customFontId == nil && settings.fontFamily == id) {
                        onUpdateSettings { $0.customFontId = nil; $0.fontFamily = id }
                    }
                }
                ForEach(customFonts, id: \.assetId) { font in
                    HStack(spacing: 4) {
                        Button {
                            onUpdateSettings { $0.customFontId = font.assetId }
                        } label: {
                            Text(font.name).font(.caption.weight(settings.customFontId == font.assetId ? .bold : .regular))
                        }
                        .buttonStyle(.plain)
                        Button {
                            onDeleteCustomAsset(font)
                        } label: {
                            Image(systemName: "xmark").font(.caption2)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(settings.customFontId == font.assetId ? AppTheme.primary(colorScheme) : AppTheme.surfaceHigh(colorScheme))
                    )
                    .foregroundColor(settings.customFontId == font.assetId ? AppTheme.onPrimary(colorScheme) : AppTheme.onSurface(colorScheme))
                }
                Button {
                    showFontPicker = true
                } label: {
                    Label(L10n.string("settings_font_import"), systemImage: "plus")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
            }

            labeledSlider(L10n.string("settings_font_size"), "\(Int(settings.fontSizeSp.rounded())) pt", value: settings.fontSizeSp, range: 12...40) { v in
                onUpdateSettings { $0.fontSizeSp = v.rounded() }
            }

            Text(L10n.string("settings_font_weight")).font(.caption.weight(.medium))
            FlowWrapLayout(spacing: 6) {
                ForEach([300, 400, 500, 600, 700], id: \.self) { w in
                    chipButton("\(w)", selected: settings.fontWeight == w) {
                        onUpdateSettings { $0.fontWeight = w }
                    }
                }
            }

            labeledSlider(L10n.string("settings_line_height"), String(format: "%.2f", settings.lineHeight), value: settings.lineHeight, range: 1.1...2.4) { v in
                onUpdateSettings { $0.lineHeight = (v * 20).rounded() / 20 }
            }
            labeledSlider(L10n.string("settings_para_spacing"), String(format: "%.1f em", settings.paragraphSpacingEm), value: settings.paragraphSpacingEm, range: 0.0...2.0) { v in
                onUpdateSettings { $0.paragraphSpacingEm = (v * 10).rounded() / 10 }
            }
            labeledSlider(L10n.string("settings_letter_spacing"), String(format: "%.1f px", settings.letterSpacingPx), value: settings.letterSpacingPx, range: -0.5...4.0) { v in
                onUpdateSettings { $0.letterSpacingPx = (v * 10).rounded() / 10 }
            }

            Text(L10n.string("settings_first_indent")).font(.caption.weight(.medium))
            HStack(spacing: 8) {
                ForEach(0...3, id: \.self) { em in
                    chipButton("\(em)em", selected: settings.textIndentEm == em) {
                        onUpdateSettings { $0.textIndentEm = em }
                    }
                }
            }

            HStack(spacing: 8) {
                chipButton(L10n.string("settings_align_justify"), selected: settings.textAlignment == "justify") {
                    onUpdateSettings { $0.textAlignment = "justify" }
                }
                chipButton(L10n.string("settings_align_left"), selected: settings.textAlignment == "left") {
                    onUpdateSettings { $0.textAlignment = "left" }
                }
            }

            Toggle(L10n.string("settings_hyphenation"), isOn: Binding(
                get: { settings.hyphenation },
                set: { v in onUpdateSettings { $0.hyphenation = v } }
            ))

            Text(L10n.string("settings_zh_conv")).font(.caption.weight(.medium))
            FlowWrapLayout(spacing: 8) {
                ForEach([("none", "settings_zh_none"), ("t2s", "settings_zh_t2s"), ("s2t", "settings_zh_s2t")], id: \.0) { k, lKey in
                    chipButton(L10n.string(lKey), selected: settings.chineseConversion == k) {
                        onUpdateSettings { $0.chineseConversion = k }
                    }
                }
            }

            if isGlobalDefaultMode || !isTxt {
                Divider()
                Text(L10n.string("settings_epub_overrides")).font(.subheadline.weight(.semibold))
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

            if !isGlobalDefaultMode && isTxt {
                Divider()
                Text(L10n.format("settings_txt_encoding_fmt", txtEncoding)).font(.subheadline.weight(.semibold))
                FlowWrapLayout(spacing: 6) {
                    ForEach(["UTF-8", "GB18030", "Big5", "Shift_JIS", "UTF-16LE"], id: \.self) { enc in
                        chipButton(enc, selected: txtEncoding.caseInsensitiveCompare(enc) == .orderedSame) {
                            onTxtEncodingChange(enc)
                        }
                    }
                }
                TextField(L10n.string("settings_txt_regex_label"), text: $regexInput)
                    .textFieldStyle(.roundedBorder)
                Button(L10n.string("settings_txt_reindex_btn")) {
                    onTxtReindexRegex(regexInput)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.primary(colorScheme))
                .foregroundColor(AppTheme.onPrimary(colorScheme))
            }
        }
    }

    @ViewBuilder
    private var themeTab: some View {
        Text(L10n.string("settings_color_mode")).font(.subheadline.weight(.semibold))
        FlowWrapLayout(spacing: 8) {
            ForEach([("system", "settings_color_system"), ("light", "settings_color_light"), ("dark", "settings_color_dark"), ("oled", "settings_color_oled")], id: \.0) { k, lKey in
                chipButton(L10n.string(lKey), selected: settings.colorMode == k) {
                    onUpdateSettings { $0.colorMode = k }
                }
            }
        }

        Text(L10n.string("settings_theme_presets")).font(.subheadline.weight(.semibold))
        FlowWrapLayout(spacing: 12) {
            ForEach(BUILTIN_THEME_PRESETS, id: \.id) { preset in
                let selected = settings.themePreset == preset.id
                Button {
                    onUpdateSettings {
                        $0.themePreset = preset.id
                        $0.activeCustomThemeId = nil
                        $0.colorMode = preset.isDark ? "dark" : "light"
                    }
                } label: {
                    VStack(spacing: 4) {
                        Text("Aa")
                            .font(.caption.weight(selected ? .bold : .regular))
                            .foregroundColor(Color(hex: preset.fgHex))
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(Color(hex: preset.bgHex)))
                            .overlay(
                                Circle().stroke(selected ? AppTheme.primary(colorScheme) : Color.gray.opacity(0.5), lineWidth: selected ? 2.5 : 1)
                            )
                        Text(themePresetLabel(preset.id))
                            .font(.caption2.weight(selected ? .bold : .regular))
                    }
                }
                .buttonStyle(.plain)
            }

            ForEach(settings.customThemes) { ct in
                let selected = settings.themePreset == "custom" && settings.activeCustomThemeId == ct.id
                chipButton(ct.name, selected: selected) {
                    onUpdateSettings {
                        $0.themePreset = "custom"
                        $0.activeCustomThemeId = ct.id
                        $0.colorMode = ct.isDark ? "dark" : "light"
                    }
                }
            }

            Button {
                showCustomThemeCreator = true
            } label: {
                Label(L10n.string("settings_theme_new"), systemImage: "plus")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
        }

        Toggle(L10n.string("settings_dim_images"), isOn: Binding(
            get: { settings.dimImagesInDark },
            set: { v in onUpdateSettings { $0.dimImagesInDark = v } }
        ))
        Toggle(L10n.string("settings_invert_transparent"), isOn: Binding(
            get: { settings.invertTransparentImagesInDark },
            set: { v in onUpdateSettings { $0.invertTransparentImagesInDark = v } }
        ))

        Text(L10n.string("settings_paper_texture")).font(.subheadline.weight(.semibold))
        FlowWrapLayout(spacing: 8) {
            ForEach([("none", "settings_tex_none"), ("paper-warm", "settings_tex_warm"), ("linen", "settings_tex_linen"), ("kraft", "settings_tex_kraft")], id: \.0) { id, lKey in
                chipButton(L10n.string(lKey), selected: settings.backgroundTextureId == id) {
                    onUpdateSettings { $0.backgroundTextureId = id }
                }
            }
            ForEach(customTextures, id: \.assetId) { tex in
                chipButton(tex.name, selected: settings.backgroundTextureId == tex.assetId) {
                    onUpdateSettings { $0.backgroundTextureId = tex.assetId }
                }
            }
            Button(L10n.string("settings_tex_custom_btn")) {
                showTexturePicker = true
            }
            .buttonStyle(.bordered)
        }

        if settings.backgroundTextureId != "none" {
            labeledSlider(L10n.string("settings_tex_opacity"), "\(Int((settings.backgroundTextureOpacity * 100).rounded()))%", value: settings.backgroundTextureOpacity, range: 0.05...1.0) { v in
                onUpdateSettings { $0.backgroundTextureOpacity = v }
            }
        }
    }

    @ViewBuilder
    private var layoutTab: some View {
        Text(L10n.string("settings_reading_flow")).font(.subheadline.weight(.semibold))
        HStack(spacing: 8) {
            chipButton(L10n.string("settings_flow_paginated"), selected: settings.readingFlow == "paginated") {
                onUpdateSettings { $0.readingFlow = "paginated" }
            }
            chipButton(L10n.string("settings_flow_scrolled"), selected: settings.readingFlow == "scrolled") {
                onUpdateSettings { $0.readingFlow = "scrolled" }
            }
        }

        let activeAnim = settings.pageTurnAnimation == "none" ? "none" : "push"
        Text(L10n.string("settings_page_turn_anim")).font(.caption.weight(.medium))
        HStack(spacing: 8) {
            chipButton(L10n.string("settings_anim_push"), selected: activeAnim == "push") {
                onUpdateSettings { $0.pageTurnAnimation = "push" }
            }
            chipButton(L10n.string("settings_anim_none"), selected: activeAnim == "none") {
                onUpdateSettings { $0.pageTurnAnimation = "none" }
            }
        }

        if !isGlobalDefaultMode && isPdf {
            Toggle(L10n.string("settings_pdf_fit_width"), isOn: Binding(get: { pdfFitWidth }, set: { _ in onTogglePdfFitWidth() }))
            Toggle(L10n.string("settings_pdf_cover_solo"), isOn: Binding(get: { pdfKeepCoverSpread }, set: { _ in onTogglePdfKeepCover() }))
        } else {
            Text(L10n.string("settings_columns_writing")).font(.caption.weight(.medium))
            FlowWrapLayout(spacing: 8) {
                ForEach([("auto", "settings_col_auto"), ("single", "settings_col_single"), ("double", "settings_col_double")], id: \.0) { k, lKey in
                    chipButton(L10n.string(lKey), selected: settings.columnMode == k) {
                        onUpdateSettings { $0.columnMode = k }
                    }
                }
            }
            FlowWrapLayout(spacing: 8) {
                ForEach([("auto", "settings_write_auto"), ("horizontal-tb", "settings_write_htb"), ("vertical-rl", "settings_write_vrl")], id: \.0) { k, lKey in
                    chipButton(L10n.string(lKey), selected: settings.writingMode == k) {
                        onUpdateSettings { $0.writingMode = k }
                    }
                }
            }
            labeledSlider(L10n.string("settings_col_gap"), "\(settings.columnGapDp) pt", value: Double(settings.columnGapDp), range: 12...72) { v in
                onUpdateSettings { $0.columnGapDp = Int(v.rounded()) }
            }
            labeledSlider(L10n.string("settings_max_line_width"), "\(settings.maxLineWidthDp) pt", value: Double(settings.maxLineWidthDp), range: 480...1080) { v in
                onUpdateSettings { $0.maxLineWidthDp = Int(v.rounded()) }
            }

            Text(L10n.string("settings_margins")).font(.caption.weight(.medium))
            HStack(spacing: 8) {
                chipButton(L10n.string("settings_margin_compact"), selected: false) {
                    onUpdateSettings { $0.marginTopDp = 4; $0.marginBottomDp = 8; $0.marginLeftDp = 12; $0.marginRightDp = 12 }
                }
                chipButton(L10n.string("settings_margin_standard"), selected: false) {
                    onUpdateSettings { $0.marginTopDp = 12; $0.marginBottomDp = 14; $0.marginLeftDp = 18; $0.marginRightDp = 18 }
                }
                chipButton(L10n.string("settings_margin_wide"), selected: false) {
                    onUpdateSettings { $0.marginTopDp = 28; $0.marginBottomDp = 24; $0.marginLeftDp = 32; $0.marginRightDp = 32 }
                }
            }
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
        }

        Divider()
        Text(L10n.string("settings_header_footer")).font(.subheadline.weight(.semibold))
        Toggle(L10n.string("settings_show_header"), isOn: Binding(get: { settings.showHeader }, set: { v in onUpdateSettings { $0.showHeader = v } }))
        Toggle(L10n.string("settings_show_footer"), isOn: Binding(get: { settings.showFooter }, set: { v in onUpdateSettings { $0.showFooter = v } }))
        labeledSlider(L10n.string("settings_hf_font_size"), "\(Int(settings.headerFooterFontSizeSp.rounded())) pt", value: settings.headerFooterFontSizeSp, range: 10...18) { v in
            onUpdateSettings { $0.headerFooterFontSizeSp = v.rounded() }
        }
    }

    @ViewBuilder
    private var interactionTab: some View {
        Text(L10n.string("settings_tap_zones")).font(.subheadline.weight(.semibold))
        FlowWrapLayout(spacing: 8) {
            ForEach([("threezone", "settings_tap_three"), ("fullscreennext", "settings_tap_full_next"), ("swapped", "settings_tap_swapped")], id: \.0) { k, lKey in
                chipButton(L10n.string(lKey), selected: settings.tapZoneMode == k) {
                    onUpdateSettings { $0.tapZoneMode = k }
                }
            }
        }
        #if os(iOS)
        Toggle(L10n.string("settings_keep_screen_on"), isOn: Binding(
            get: { settings.keepScreenOn },
            set: { v in onUpdateSettings { $0.keepScreenOn = v } }
        ))
        #endif
    }

    @ViewBuilder
    private func chipButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(selected ? .bold : .regular))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(selected ? AppTheme.primary(colorScheme) : AppTheme.surfaceHigh(colorScheme))
                )
                .foregroundColor(selected ? AppTheme.onPrimary(colorScheme) : AppTheme.onSurface(colorScheme))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func labeledSlider(_ title: String, _ valueText: String, value: Double, range: ClosedRange<Double>, onChange: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption.weight(.medium))
                Spacer()
                Text(valueText).font(.caption.weight(.bold))
            }
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: onChange), in: range)
                .tint(AppTheme.primary(colorScheme))
        }
    }
}

private struct CustomThemeCreatorSheet: View {
    @State private var name = L10n.string("custom_theme_default_name")
    @State private var bgHex = "#F2EAD8"
    @State private var fgHex = "#2E261E"
    @State private var accentHex = "#1A1A1A"
    @State private var isDark = false

    var onCreate: (CustomThemeItem) -> Void
    var onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField(L10n.string("custom_theme_name_label"), text: $name)
                TextField(L10n.string("custom_theme_bg_label"), text: $bgHex)
                TextField(L10n.string("custom_theme_fg_label"), text: $fgHex)
                TextField(L10n.string("custom_theme_accent_label"), text: $accentHex)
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
