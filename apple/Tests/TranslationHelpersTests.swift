import XCTest
@testable import Reader

final class TranslationHelpersTests: XCTestCase {
    private func makeConfig(
        enabled: Bool = true,
        preset: String = "openai",
        baseUrl: String = "https://api.openai.com/v1",
        model: String = "gpt-4o-mini",
        lastTestOk: Bool = true,
        syncState: String = "localOnly"
    ) -> TranslationConfigDto {
        TranslationConfigDto(
            enabled: enabled,
            preset: preset,
            baseUrl: baseUrl,
            model: model,
            defaultTargetLang: "zh-Hans",
            lastTestOk: lastTestOk,
            syncState: syncState,
            updatedAt: 100,
            clearedAt: 0
        )
    }

    func testAvailability判定() {
        XCTAssertTrue(TranslationHelpers.isTranslationAvailable(makeConfig(), apiKey: "sk-1"))
        XCTAssertFalse(TranslationHelpers.isTranslationAvailable(makeConfig(enabled: false), apiKey: "sk-1"))
        XCTAssertFalse(TranslationHelpers.isTranslationAvailable(makeConfig(lastTestOk: false), apiKey: "sk-1"))
        XCTAssertFalse(TranslationHelpers.isTranslationAvailable(makeConfig(), apiKey: ""))
        XCTAssertTrue(TranslationHelpers.isTranslationAvailable(makeConfig(preset: "custom"), apiKey: ""))
        XCTAssertFalse(
            TranslationHelpers.isTranslationAvailable(
                makeConfig(syncState: "needsPassphraseUnlock"),
                apiKey: "sk-1"
            )
        )
    }

    func testLanguageDisplayNames() {
        XCTAssertEqual(TranslationHelpers.targetLangDisplayName("zh-Hans", isZh: true), "中文（简体）")
        XCTAssertEqual(TranslationHelpers.targetLangDisplayName("ja", isZh: false), "Japanese")
    }
}
