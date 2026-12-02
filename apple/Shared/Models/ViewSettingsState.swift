import Foundation

struct CustomThemeItem: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var backgroundHex: String
    var textHex: String
    var accentHex: String
    var isDark: Bool
}

struct ResolvedPalette: Equatable {
    var id: String
    var name: String
    var bgHex: String
    var fgHex: String
    var accentHex: String
    var isDark: Bool
}

let BUILTIN_THEME_PRESETS: [ResolvedPalette] = [
    ResolvedPalette(id: "white", name: "纯白", bgHex: "#FFFFFF", fgHex: "#1F1F1F", accentHex: "#1A1A1A", isDark: false),
    ResolvedPalette(id: "sepia", name: "羊皮纸", bgHex: "#F6EFE1", fgHex: "#3A2E21", accentHex: "#2E241A", isDark: false),
    ResolvedPalette(id: "grass", name: "豆沙绿", bgHex: "#DDEBD8", fgHex: "#233322", accentHex: "#1B2A1A", isDark: false),
    ResolvedPalette(id: "gray", name: "柔灰", bgHex: "#E4E6E8", fgHex: "#2B2F36", accentHex: "#1F2329", isDark: false),
    ResolvedPalette(id: "darkgray", name: "深灰夜间", bgHex: "#1D1F21", fgHex: "#D4D7DC", accentHex: "#F0F2F5", isDark: true),
    ResolvedPalette(id: "oledblack", name: "OLED 纯黑", bgHex: "#000000", fgHex: "#C8CCD1", accentHex: "#EAECEF", isDark: true),
]

struct ViewSettingsState: Codable, Equatable {
    var fontFamily: String = "lxgw-wenkai"
    var cjkFontFamily: String = "Noto Serif CJK"
    var customFontId: String? = nil
    var fontSizeSp: Double = 24.0
    var fontWeight: Int = 500
    var lineHeight: Double = 1.55
    var paragraphSpacingEm: Double = 0.6
    var textIndentEm: Int = 2
    var letterSpacingPx: Double = 0.2
    var textAlignment: String = "justify"
    var hyphenation: Bool = true
    var overrideBookFont: Bool = true
    var overrideBookLayout: Bool = true
    var overrideBookColor: Bool = false
    var chineseConversion: String = "none"
    var colorMode: String = "system"
    var themePreset: String = "white"
    var activeCustomThemeId: String? = nil
    var lightThemePreset: String = "white"
    var lightCustomThemeId: String? = nil
    var darkThemePreset: String = "darkgray"
    var darkCustomThemeId: String? = nil
    var customThemes: [CustomThemeItem] = []
    var dimImagesInDark: Bool = true
    var invertTransparentImagesInDark: Bool = false
    var backgroundTextureId: String = "none"
    var backgroundTextureOpacity: Double = 0.35
    var marginTopDp: Int = 12
    var marginBottomDp: Int = 12
    var marginLeftDp: Int = 18
    var marginRightDp: Int = 18
    var readingFlow: String = "paginated"
    var pageTurnAnimation: String = "push"
    var columnMode: String = "single"
    var columnGapDp: Int = 24
    var maxLineWidthDp: Int = 680
    var writingMode: String = "auto"
    var showHeader: Bool = true
    var showFooter: Bool = true
    var progressDisplayStyle: String = "percentage"
    var showClock: Bool = true
    var showBattery: Bool = true
    var headerFooterFontSizeSp: Double = 12.0
    var tapZoneMode: String = "threezone"
    var volumeKeysToFlip: Bool = false
    var leftEdgeBrightnessGesture: Bool = true
    var keepScreenOn: Bool = false
    var orientationLock: String = "auto"

    static func defaultForTablet() -> ViewSettingsState {
        var s = ViewSettingsState()
        s.columnMode = "auto"
        s.marginTopDp = 16
        s.marginBottomDp = 16
        s.marginLeftDp = 28
        s.marginRightDp = 28
        s.columnGapDp = 44
        s.maxLineWidthDp = 680
        return s
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ViewSettingsState()
        fontFamily = try c.decodeIfPresent(String.self, forKey: .fontFamily) ?? d.fontFamily
        cjkFontFamily = try c.decodeIfPresent(String.self, forKey: .cjkFontFamily) ?? d.cjkFontFamily
        customFontId = try c.decodeIfPresent(String.self, forKey: .customFontId)?.nonEmpty
        fontSizeSp = try c.decodeIfPresent(Double.self, forKey: .fontSizeSp) ?? d.fontSizeSp
        fontWeight = try c.decodeIfPresent(Int.self, forKey: .fontWeight) ?? d.fontWeight
        lineHeight = try c.decodeIfPresent(Double.self, forKey: .lineHeight) ?? d.lineHeight
        paragraphSpacingEm = try c.decodeIfPresent(Double.self, forKey: .paragraphSpacingEm) ?? d.paragraphSpacingEm
        textIndentEm = try c.decodeIfPresent(Int.self, forKey: .textIndentEm) ?? d.textIndentEm
        letterSpacingPx = try c.decodeIfPresent(Double.self, forKey: .letterSpacingPx) ?? d.letterSpacingPx
        textAlignment = try c.decodeIfPresent(String.self, forKey: .textAlignment) ?? d.textAlignment
        hyphenation = try c.decodeIfPresent(Bool.self, forKey: .hyphenation) ?? d.hyphenation
        overrideBookFont = try c.decodeIfPresent(Bool.self, forKey: .overrideBookFont) ?? d.overrideBookFont
        overrideBookLayout = try c.decodeIfPresent(Bool.self, forKey: .overrideBookLayout) ?? d.overrideBookLayout
        overrideBookColor = try c.decodeIfPresent(Bool.self, forKey: .overrideBookColor) ?? d.overrideBookColor
        chineseConversion = try c.decodeIfPresent(String.self, forKey: .chineseConversion) ?? d.chineseConversion
        let rawColorMode = try c.decodeIfPresent(String.self, forKey: .colorMode) ?? d.colorMode
        colorMode = (rawColorMode == "oled") ? "dark" : (["system", "light", "dark"].contains(rawColorMode) ? rawColorMode : "system")
        themePreset = try c.decodeIfPresent(String.self, forKey: .themePreset) ?? d.themePreset
        activeCustomThemeId = try c.decodeIfPresent(String.self, forKey: .activeCustomThemeId)?.nonEmpty
        customThemes = try c.decodeIfPresent([CustomThemeItem].self, forKey: .customThemes) ?? []
        let decodedLightPreset = try c.decodeIfPresent(String.self, forKey: .lightThemePreset)
        let decodedLightCustomId = try c.decodeIfPresent(String.self, forKey: .lightCustomThemeId)?.nonEmpty
        let decodedDarkPreset = try c.decodeIfPresent(String.self, forKey: .darkThemePreset)
        let decodedDarkCustomId = try c.decodeIfPresent(String.self, forKey: .darkCustomThemeId)?.nonEmpty

        if let lp = decodedLightPreset {
            lightThemePreset = lp
            lightCustomThemeId = decodedLightCustomId
        } else if themePreset == "custom", let cid = activeCustomThemeId,
                  let ct = customThemes.first(where: { $0.id == cid }), !ct.isDark {
            lightThemePreset = "custom"
            lightCustomThemeId = cid
        } else if let builtin = BUILTIN_THEME_PRESETS.first(where: { $0.id == themePreset }), !builtin.isDark {
            lightThemePreset = builtin.id
            lightCustomThemeId = nil
        } else {
            lightThemePreset = d.lightThemePreset
            lightCustomThemeId = nil
        }

        if let dp = decodedDarkPreset {
            darkThemePreset = dp
            darkCustomThemeId = decodedDarkCustomId
        } else if themePreset == "custom", let cid = activeCustomThemeId,
                  let ct = customThemes.first(where: { $0.id == cid }), ct.isDark {
            darkThemePreset = "custom"
            darkCustomThemeId = cid
        } else if let builtin = BUILTIN_THEME_PRESETS.first(where: { $0.id == themePreset }), builtin.isDark {
            darkThemePreset = builtin.id
            darkCustomThemeId = nil
        } else if rawColorMode == "oled" {
            darkThemePreset = "oledblack"
            darkCustomThemeId = nil
        } else {
            darkThemePreset = d.darkThemePreset
            darkCustomThemeId = nil
        }
        dimImagesInDark = try c.decodeIfPresent(Bool.self, forKey: .dimImagesInDark) ?? d.dimImagesInDark
        invertTransparentImagesInDark = try c.decodeIfPresent(Bool.self, forKey: .invertTransparentImagesInDark) ?? d.invertTransparentImagesInDark
        backgroundTextureId = try c.decodeIfPresent(String.self, forKey: .backgroundTextureId) ?? d.backgroundTextureId
        backgroundTextureOpacity = try c.decodeIfPresent(Double.self, forKey: .backgroundTextureOpacity) ?? d.backgroundTextureOpacity
        marginTopDp = try c.decodeIfPresent(Int.self, forKey: .marginTopDp) ?? d.marginTopDp
        marginBottomDp = try c.decodeIfPresent(Int.self, forKey: .marginBottomDp) ?? d.marginBottomDp
        marginLeftDp = try c.decodeIfPresent(Int.self, forKey: .marginLeftDp) ?? d.marginLeftDp
        marginRightDp = try c.decodeIfPresent(Int.self, forKey: .marginRightDp) ?? d.marginRightDp
        _ = try c.decodeIfPresent(String.self, forKey: .readingFlow)
        readingFlow = "paginated"
        pageTurnAnimation = (try c.decodeIfPresent(String.self, forKey: .pageTurnAnimation) == "none") ? "none" : "push"
        columnMode = try c.decodeIfPresent(String.self, forKey: .columnMode) ?? d.columnMode
        columnGapDp = try c.decodeIfPresent(Int.self, forKey: .columnGapDp) ?? d.columnGapDp
        maxLineWidthDp = try c.decodeIfPresent(Int.self, forKey: .maxLineWidthDp) ?? d.maxLineWidthDp
        writingMode = try c.decodeIfPresent(String.self, forKey: .writingMode) ?? d.writingMode
        showHeader = try c.decodeIfPresent(Bool.self, forKey: .showHeader) ?? d.showHeader
        showFooter = try c.decodeIfPresent(Bool.self, forKey: .showFooter) ?? d.showFooter
        progressDisplayStyle = try c.decodeIfPresent(String.self, forKey: .progressDisplayStyle) ?? d.progressDisplayStyle
        showClock = try c.decodeIfPresent(Bool.self, forKey: .showClock) ?? d.showClock
        showBattery = try c.decodeIfPresent(Bool.self, forKey: .showBattery) ?? d.showBattery
        headerFooterFontSizeSp = try c.decodeIfPresent(Double.self, forKey: .headerFooterFontSizeSp) ?? d.headerFooterFontSizeSp
        tapZoneMode = try c.decodeIfPresent(String.self, forKey: .tapZoneMode) ?? d.tapZoneMode
        volumeKeysToFlip = try c.decodeIfPresent(Bool.self, forKey: .volumeKeysToFlip) ?? d.volumeKeysToFlip
        leftEdgeBrightnessGesture = try c.decodeIfPresent(Bool.self, forKey: .leftEdgeBrightnessGesture) ?? d.leftEdgeBrightnessGesture
        keepScreenOn = try c.decodeIfPresent(Bool.self, forKey: .keepScreenOn) ?? d.keepScreenOn
        orientationLock = try c.decodeIfPresent(String.self, forKey: .orientationLock) ?? d.orientationLock
    }

    func toJson() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self),
              let str = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return str
    }

    static func fromJson(_ raw: String?) -> ViewSettingsState {
        guard let raw = raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let data = raw.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(ViewSettingsState.self, from: data)
        else {
            return ViewSettingsState()
        }
        return parsed
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}

func resolveReaderPalette(_ settings: ViewSettingsState, isSystemDark: Bool) -> ResolvedPalette {
    let useDark: Bool
    switch settings.colorMode {
    case "dark", "oled":
        useDark = true
    case "light":
        useDark = false
    default:
        useDark = isSystemDark
    }

    if useDark {
        if settings.darkThemePreset == "custom", let cid = settings.darkCustomThemeId,
           let custom = settings.customThemes.first(where: { $0.id == cid && $0.isDark }) {
            return ResolvedPalette(
                id: custom.id,
                name: custom.name,
                bgHex: custom.backgroundHex,
                fgHex: custom.textHex,
                accentHex: custom.accentHex,
                isDark: true
            )
        }
        if let builtin = BUILTIN_THEME_PRESETS.first(where: { $0.id == settings.darkThemePreset && $0.isDark }) {
            return builtin
        }
        return BUILTIN_THEME_PRESETS.first { $0.id == "darkgray" } ?? BUILTIN_THEME_PRESETS[4]
    } else {
        if settings.lightThemePreset == "custom", let cid = settings.lightCustomThemeId,
           let custom = settings.customThemes.first(where: { $0.id == cid && !$0.isDark }) {
            return ResolvedPalette(
                id: custom.id,
                name: custom.name,
                bgHex: custom.backgroundHex,
                fgHex: custom.textHex,
                accentHex: custom.accentHex,
                isDark: false
            )
        }
        if let builtin = BUILTIN_THEME_PRESETS.first(where: { $0.id == settings.lightThemePreset && !$0.isDark }) {
            return builtin
        }
        return BUILTIN_THEME_PRESETS.first { $0.id == "white" } ?? BUILTIN_THEME_PRESETS[0]
    }
}

func resolveEffectiveColumnCount(
    _ settings: ViewSettingsState,
    isTabletOrDesktop: Bool,
    isWideViewport: Bool
) -> Int {
    if settings.readingFlow != "paginated" || settings.writingMode == "vertical-rl" {
        return 1
    }
    switch settings.columnMode {
    case "single":
        return 1
    case "double":
        return isTabletOrDesktop ? 2 : 1
    default:
        return (isTabletOrDesktop && isWideViewport) ? 2 : 1
    }
}
