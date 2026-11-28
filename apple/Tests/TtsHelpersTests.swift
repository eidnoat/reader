import XCTest
@testable import Reader

final class TtsHelpersTests: XCTestCase {
    func testClampTtsRate() {
        XCTAssertEqual(clampTtsRate(0.1), 0.5)
        XCTAssertEqual(clampTtsRate(1.75), 1.75)
        XCTAssertEqual(clampTtsRate(5.0), 3.0)
    }

    func testVoiceLocaleGroup() {
        XCTAssertEqual(voiceLocaleGroup("zh-CN"), "中文")
        XCTAssertEqual(voiceLocaleGroup("en-US"), "English")
        XCTAssertEqual(voiceLocaleGroup("ja-JP"), "日韩")
        XCTAssertEqual(voiceLocaleGroup("ko-KR"), "日韩")
        XCTAssertEqual(voiceLocaleGroup("fr-FR"), "其他")
    }

    func testFormatRemainingTimer() {
        XCTAssertEqual(formatRemainingTimer(seconds: 0), "00:00")
        XCTAssertEqual(formatRemainingTimer(seconds: 61.2), "01:02")
        XCTAssertEqual(formatRemainingTimer(seconds: 900), "15:00")
    }

    func testFindStartingSentenceIndex() {
        let sentences = [
            "第一章 开始旅程。",
            "天气炎热，热辣的太阳炙烤着柏油路地面。",
            "她加快了脚步。",
        ]
        XCTAssertEqual(findStartingSentenceIndex(sentences: sentences, visibleSnippet: "热辣的太阳炙烤"), 1)
        XCTAssertEqual(findStartingSentenceIndex(sentences: sentences, visibleSnippet: "完全不存在"), 0)
    }
}
