import CoreGraphics
import XCTest
@testable import Reader

final class TranslationHelpersTests: XCTestCase {
    private func makeConfig(
        enabled: Bool = true,
        preset: String = "openai",
        baseUrl: String = "https://api.openai.com/v1",
        model: String = "gpt-4o-mini",
        region: String = "",
        lastTestOk: Bool = true,
        syncState: String = "localOnly"
    ) -> TranslationConfigDto {
        TranslationConfigDto(
            enabled: enabled,
            preset: preset,
            baseUrl: baseUrl,
            model: model,
            region: region,
            defaultTargetLang: "zh-Hans",
            lastTestOk: lastTestOk,
            syncState: syncState,
            updatedAt: 100,
            clearedAt: 0
        )
    }

    func testAvailability判定() {
        XCTAssertTrue(TranslationHelpers.isTranslationAvailable(makeConfig(), apiKey: "sk-1"))
        XCTAssertTrue(
            TranslationHelpers.isTranslationAvailable(
                makeConfig(preset: "azure", baseUrl: "https://api.cognitive.microsofttranslator.com", model: ""),
                apiKey: "az-key"
            )
        )
        XCTAssertFalse(
            TranslationHelpers.isTranslationAvailable(
                makeConfig(preset: "azure", baseUrl: "https://api.cognitive.microsofttranslator.com", model: ""),
                apiKey: ""
            )
        )
        XCTAssertFalse(TranslationHelpers.isTranslationAvailable(makeConfig(enabled: false), apiKey: "sk-1"))
        XCTAssertTrue(
            TranslationHelpers.isTranslationAvailable(
                makeConfig(preset: "azure", baseUrl: "https://api.cognitive.microsofttranslator.com", model: ""),
                apiKey: "az-key"
            )
        )
        XCTAssertFalse(
            TranslationHelpers.isTranslationAvailable(
                makeConfig(preset: "azure", baseUrl: "https://api.cognitive.microsofttranslator.com", model: ""),
                apiKey: ""
            )
        )
        XCTAssertFalse(TranslationHelpers.isTranslationAvailable(makeConfig(lastTestOk: false), apiKey: "sk-1"))
        XCTAssertTrue(TranslationHelpers.isTranslationAvailable(makeConfig(), apiKey: ""))
        XCTAssertTrue(
            TranslationHelpers.isTranslationAvailable(
                makeConfig(preset: "azure", baseUrl: "https://api.cognitive.microsofttranslator.com", model: ""),
                apiKey: "az-key"
            )
        )
        XCTAssertFalse(
            TranslationHelpers.isTranslationAvailable(
                makeConfig(preset: "azure", baseUrl: "https://api.cognitive.microsofttranslator.com", model: ""),
                apiKey: ""
            )
        )
        XCTAssertFalse(
            TranslationHelpers.isTranslationAvailable(
                makeConfig(syncState: "needsPassphraseUnlock"),
                apiKey: "sk-1"
            )
        )
    }

    func testLanguageDisplayNames() {
        XCTAssertEqual(TranslationHelpers.targetLangDisplayName("zh-Hans", isZh: true), "中文")
        XCTAssertEqual(TranslationHelpers.targetLangDisplayName("zh-Hans", isZh: false), "Chinese")
        XCTAssertEqual(TranslationHelpers.targetLangDisplayName("ja", isZh: false), "Japanese")
        XCTAssertFalse(TranslationHelpers.commonTargetLangs.contains("zh-Hant"))
    }

    func testTranslationCardLayoutCompactWidthForShortText() {
        let viewport = CGSize(width: 430, height: 820)
        let layout = TranslationCardLayout.compute(
            viewportSize: viewport,
            anchorX: 0.5,
            anchorTopY: 0.20,
            anchorBottomY: 0.25,
            measuredTextWidth: 48,
            gap: 16
        )

        XCTAssertEqual(layout.cardWidth, 240, accuracy: 0.01)
        XCTAssertEqual(layout.startX, 95, accuracy: 0.01)
        XCTAssertEqual(layout.placement, .below)
        XCTAssertGreaterThan(layout.maxBodyHeight, 72)
        XCTAssertLessThanOrEqual(layout.maxBodyHeight, 260)
    }

    func testTranslationCardLayoutMediumTextExpandsBetweenMinAndMax() {
        let viewport = CGSize(width: 430, height: 820)
        let layout = TranslationCardLayout.compute(
            viewportSize: viewport,
            anchorX: 0.5,
            anchorTopY: 0.20,
            anchorBottomY: 0.25,
            measuredTextWidth: 260,
            gap: 16
        )

        // ceil(260) + 28 + 12 = 300
        XCTAssertEqual(layout.cardWidth, 300, accuracy: 0.01)
        XCTAssertGreaterThan(layout.cardWidth, 240)
        XCTAssertLessThan(layout.cardWidth, 380)
        XCTAssertEqual(layout.startX, 65, accuracy: 0.01)
    }

    func testTranslationCardLayoutCapsWidthAndHeightForLongText() {
        let viewport = CGSize(width: 800, height: 900)
        let layout = TranslationCardLayout.compute(
            viewportSize: viewport,
            anchorX: 0.98,
            anchorTopY: 0.15,
            anchorBottomY: 0.22,
            measuredTextWidth: 620,
            gap: 12
        )

        XCTAssertEqual(layout.cardWidth, 380, accuracy: 0.01)
        // Clamped against right margin (800 - 380 - 16 = 404)
        XCTAssertEqual(layout.startX, 404, accuracy: 0.01)
        XCTAssertEqual(layout.placement, .below)
        let availableH = viewport.height - layout.topPad - layout.bottomPad
        XCTAssertGreaterThanOrEqual(layout.maxBodyHeight, 44)
        XCTAssertLessThanOrEqual(layout.maxBodyHeight, 260)
        XCTAssertLessThanOrEqual(76 + layout.maxBodyHeight, availableH + 0.01)
    }

    func testTranslationCardLayoutTightSpaceNeverOverflowsAvailableHeight() {
        let viewport = CGSize(width: 390, height: 400)
        // anchorTop = 140 (spaceAbove = 108 < 132); anchorBottom = 236 (spaceBelow = 400 - 16 - 252 = 132)
        let layout = TranslationCardLayout.compute(
            viewportSize: viewport,
            anchorX: 0.5,
            anchorTopY: 0.35,
            anchorBottomY: 0.59,
            measuredTextWidth: 320,
            gap: 16
        )

        XCTAssertEqual(layout.placement, .below)
        let availableH = viewport.height - layout.topPad - layout.bottomPad
        XCTAssertEqual(availableH, 132, accuracy: 0.5)
        XCTAssertLessThanOrEqual(76 + layout.maxBodyHeight, availableH + 0.01)
        XCTAssertEqual(layout.maxBodyHeight, 56, accuracy: 0.5)
    }

    func testTranslationCardLayoutAboveAndFallbackPlacement() {
        let viewport = CGSize(width: 390, height: 780)
        let aboveLayout = TranslationCardLayout.compute(
            viewportSize: viewport,
            anchorX: 0.02,
            anchorTopY: 0.72,
            anchorBottomY: 0.85,
            measuredTextWidth: nil,
            gap: 16
        )

        XCTAssertEqual(aboveLayout.placement, .above)
        XCTAssertEqual(aboveLayout.cardWidth, 240, accuracy: 0.01)
        XCTAssertEqual(aboveLayout.startX, 16, accuracy: 0.01)
        let aboveAvailH = viewport.height - aboveLayout.topPad - aboveLayout.bottomPad
        XCTAssertLessThanOrEqual(76 + aboveLayout.maxBodyHeight, aboveAvailH + 0.01)

        let fallbackLayout = TranslationCardLayout.compute(
            viewportSize: viewport,
            anchorX: 0.5,
            anchorTopY: 0.08,
            anchorBottomY: 0.90,
            measuredTextWidth: 400,
            gap: 16
        )

        XCTAssertEqual(fallbackLayout.placement, .fallback)
        XCTAssertEqual(fallbackLayout.topPad, 16, accuracy: 0.01)
        XCTAssertEqual(fallbackLayout.bottomPad, 16, accuracy: 0.01)
        // maxCardW = min(380, 390 - 32) = 358
        XCTAssertEqual(fallbackLayout.cardWidth, 358, accuracy: 0.01)
        XCTAssertLessThanOrEqual(fallbackLayout.maxBodyHeight, 260)
    }

    func testSelectionActionsCardLayoutPlacementAndClamping() {
        let viewport = CGSize(width: 390, height: 780)
        // Upper pill expands downward in-place and aligns its trailing edge with the pill
        let downward = SelectionActionsCardLayout.compute(
            viewportSize: viewport,
            pillRect: CGRect(x: 40, y: 96, width: 310, height: 38),
            estimatedCardHeight: 220
        )
        XCTAssertEqual(downward.cardWidth, 224, accuracy: 0.01)
        XCTAssertEqual(downward.originX, 40 + 310 - 224, accuracy: 0.01)
        XCTAssertEqual(downward.originY, 96, accuracy: 0.01)

        // Lower pill near bottom edge flips upward from pill bottom and clamps horizontally inside margin
        let upward = SelectionActionsCardLayout.compute(
            viewportSize: viewport,
            pillRect: CGRect(x: 20, y: 690, width: 180, height: 38),
            estimatedCardHeight: 220
        )
        XCTAssertEqual(upward.originX, 12, accuracy: 0.01)
        XCTAssertEqual(upward.originY, 690 + 38 - 220, accuracy: 0.01)

        // Short viewport centers card around pill center while clamping strictly inside vertical margins
        let shortViewport = CGSize(width: 390, height: 360)
        let centered = SelectionActionsCardLayout.compute(
            viewportSize: shortViewport,
            pillRect: CGRect(x: 40, y: 160, width: 310, height: 38),
            estimatedCardHeight: 260
        )
        XCTAssertEqual(centered.originY, 49, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(centered.originY, 12)
        XCTAssertLessThanOrEqual(centered.originY + 260, shortViewport.height - 12 + 0.01)
    }
}
