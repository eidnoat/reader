import XCTest
@testable import Reader

final class ViewSettingsStateTests: XCTestCase {
    func testJsonRoundtripPreservesFields() {
        var original = ViewSettingsState.defaultForTablet()
        original.fontSizeSp = 24
        original.lineHeight = 1.8
        original.themePreset = "grass"
        original.colorMode = "light"
        original.chineseConversion = "s2t"
        original.marginLeftDp = 28
        original.customThemes = [
            CustomThemeItem(
                id: "my1",
                name: "Warm Ink",
                backgroundHex: "#F4ECD8",
                textHex: "#2B2118",
                accentHex: "#1A1A1A",
                isDark: false
            )
        ]

        let json = original.toJson()
        let decoded = ViewSettingsState.fromJson(json)
        XCTAssertEqual(decoded.fontSizeSp, 24)
        XCTAssertEqual(decoded.lineHeight, 1.8)
        XCTAssertEqual(decoded.themePreset, "grass")
        XCTAssertEqual(decoded.chineseConversion, "s2t")
        XCTAssertEqual(decoded.marginLeftDp, 28)
        XCTAssertEqual(decoded.customThemes.count, 1)
        XCTAssertEqual(decoded.customThemes.first?.name, "Warm Ink")
    }

    func testFallbackOnInvalidJson() {
        let parsed = ViewSettingsState.fromJson("not valid json")
        XCTAssertEqual(parsed, ViewSettingsState())
    }

    func testResolveReaderPaletteRespectsLightDarkAndCustomThemes() {
        var settings = ViewSettingsState()
        settings.colorMode = "system"
        settings.lightThemePreset = "sepia"
        settings.darkThemePreset = "oledblack"

        XCTAssertEqual(resolveReaderPalette(settings, isSystemDark: false).id, "sepia")
        XCTAssertEqual(resolveReaderPalette(settings, isSystemDark: true).id, "oledblack")

        // Custom light and dark themes configured separately and selected via colorMode.
        settings.customThemes = [
            CustomThemeItem(id: "cLight", name: "Paper", backgroundHex: "#FAF0E0", textHex: "#2E2418", accentHex: "#D86018", isDark: false),
            CustomThemeItem(id: "cDark", name: "Midnight", backgroundHex: "#101216", textHex: "#D8DCE2", accentHex: "#EAECEF", isDark: true),
        ]
        settings.lightThemePreset = "custom"
        settings.lightCustomThemeId = "cLight"
        settings.darkThemePreset = "custom"
        settings.darkCustomThemeId = "cDark"

        settings.colorMode = "light"
        XCTAssertEqual(resolveReaderPalette(settings, isSystemDark: true).id, "cLight")
        XCTAssertFalse(resolveReaderPalette(settings, isSystemDark: true).isDark)

        settings.colorMode = "dark"
        XCTAssertEqual(resolveReaderPalette(settings, isSystemDark: false).id, "cDark")
        XCTAssertTrue(resolveReaderPalette(settings, isSystemDark: false).isDark)

        // Legacy oled colorMode migrates to dark + oledblack.
        let legacyJson = #"{"colorMode":"oled","themePreset":"white"}"#
        let migrated = ViewSettingsState.fromJson(legacyJson)
        XCTAssertEqual(migrated.colorMode, "dark")
        XCTAssertEqual(migrated.darkThemePreset, "oledblack")
        XCTAssertEqual(resolveReaderPalette(migrated, isSystemDark: false).id, "oledblack")
    }

    func testResolveEffectiveColumnCount() {
        var s = ViewSettingsState()
        s.readingFlow = "paginated"
        s.writingMode = "auto"
        s.columnMode = "auto"
        XCTAssertEqual(resolveEffectiveColumnCount(s, isTabletOrDesktop: true, isWideViewport: true), 2)
        XCTAssertEqual(resolveEffectiveColumnCount(s, isTabletOrDesktop: false, isWideViewport: true), 1)

        s.columnMode = "double"
        XCTAssertEqual(resolveEffectiveColumnCount(s, isTabletOrDesktop: true, isWideViewport: false), 2)
    }

    @MainActor
    func testBuildBridgeConfigJsonIsDeterministic() {
        let vm = ReaderViewModel()
        let first = vm.buildBridgeConfigJson(isWideViewport: true, isSystemDark: false)
        for _ in 0..<25 {
            let next = vm.buildBridgeConfigJson(isWideViewport: true, isSystemDark: false)
            XCTAssertEqual(next, first)
        }
        XCTAssertTrue(first.contains(#""nativeChapterPager":true"#))
    }

    func testTabletDefaultsMatchRustAndAndroid() {
        let t = ViewSettingsState.defaultForTablet()
        XCTAssertEqual(t.marginTopDp, 16)
        XCTAssertEqual(t.marginBottomDp, 16)
        XCTAssertEqual(t.marginLeftDp, 28)
        XCTAssertEqual(t.marginRightDp, 28)
        XCTAssertEqual(t.columnGapDp, 44)
        XCTAssertEqual(t.maxLineWidthDp, 680)
    }
}
