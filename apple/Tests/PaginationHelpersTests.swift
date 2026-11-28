import XCTest
@testable import Reader

final class PaginationHelpersTests: XCTestCase {
    func testEstimateWholeBookPaginationSingleAndMultiSection() {
        let weights: [Int64] = [3600, 3600, 3600]
        let observed: [Int: Int] = [0: 2]
        let est = estimateWholeBookPagination(
            sectionWeights: weights,
            observedSectionPages: observed,
            currentSection: 1,
            chapterPageCurrent: 2,
            chapterPageTotal: 2
        )
        XCTAssertEqual(est.pageCurrent, 4)
        XCTAssertEqual(est.pageTotal, 6)
        XCTAssertEqual(est.remainingPages, 2)
        XCTAssertGreaterThan(est.overallFraction, 0.5)
    }

    func testWholeBookPageTotalRemainsFixedAcrossChapterSwitches() {
        let weights: [Int64] = [600, 18_000, 18_000, 36_000]
        let cover = estimateWholeBookPagination(sectionWeights: weights, observedSectionPages: [:], currentSection: 0, chapterPageCurrent: 1, chapterPageTotal: 1)
        let ch1End = estimateWholeBookPagination(sectionWeights: weights, observedSectionPages: [0: 1, 1: 18], currentSection: 1, chapterPageCurrent: 18, chapterPageTotal: 18)
        let ch2Start = estimateWholeBookPagination(sectionWeights: weights, observedSectionPages: [0: 1, 1: 18, 2: 4], currentSection: 2, chapterPageCurrent: 1, chapterPageTotal: 4)
        let ch3End = estimateWholeBookPagination(sectionWeights: weights, observedSectionPages: [0: 1, 1: 18, 2: 4, 3: 35], currentSection: 3, chapterPageCurrent: 35, chapterPageTotal: 35)

        XCTAssertEqual(cover.pageTotal, 41)
        XCTAssertEqual(ch1End.pageTotal, 41)
        XCTAssertEqual(ch2Start.pageTotal, 41)
        XCTAssertEqual(ch3End.pageTotal, 41)
        XCTAssertEqual(cover.pageCurrent, 1)
        XCTAssertEqual(ch1End.pageCurrent, 11)
        XCTAssertEqual(ch2Start.pageCurrent, 12)
        XCTAssertEqual(ch3End.pageCurrent, 41)
    }

    func testMapOverallFractionToSection() {
        let weights: [Int64] = [1800, 1800, 1800, 1800]
        let resStart = mapOverallFractionToSection(sectionWeights: weights, observedSectionPages: [:], targetFraction: 0.0)
        XCTAssertEqual(resStart.sectionIndex, 0)

        let resEnd = mapOverallFractionToSection(sectionWeights: weights, observedSectionPages: [:], targetFraction: 1.0)
        XCTAssertEqual(resEnd.sectionIndex, 3)
    }

    func testFindSearchMatchRangesCjkAndAsciiCaseInsensitive() {
        let snippet = "...Permian-Triassic and permian fossils in 许芝的故事里，许芝笑了..."
        let asciiRanges = findSearchMatchRanges(snippet, query: "permian")
        XCTAssertEqual(asciiRanges.count, 2)
        XCTAssertEqual(String(snippet[asciiRanges[0]]), "Permian")
        XCTAssertEqual(String(snippet[asciiRanges[1]]), "permian")

        let cjkRanges = findSearchMatchRanges(snippet, query: "许芝")
        XCTAssertEqual(cjkRanges.count, 2)
    }

    func testBuildPdfSpreads() {
        let solo = buildPdfSpreads(pageCount: 4, twoPage: true, keepCoverSingle: true)
        XCTAssertEqual(solo.count, 3)
        XCTAssertEqual(solo[0].leftPage, 0)
        XCTAssertNil(solo[0].rightPage)
        XCTAssertEqual(solo[1].leftPage, 1)
        XCTAssertEqual(solo[1].rightPage, 2)
        XCTAssertEqual(solo[2].leftPage, 3)
        XCTAssertNil(solo[2].rightPage)

        let paired = buildPdfSpreads(pageCount: 4, twoPage: true, keepCoverSingle: false)
        XCTAssertEqual(paired.count, 2)
        XCTAssertEqual(paired[0].leftPage, 0)
        XCTAssertEqual(paired[0].rightPage, 1)
    }

    func testShouldCommitHorizontalPageTurnMatchesBridgeThresholds() {
        XCTAssertTrue(
            shouldCommitHorizontalPageTurn(dir: 1, totalDxPt: -120, velocityPtPerMs: -0.05, widthPt: 400, durationMs: 350)
        )
        XCTAssertTrue(
            shouldCommitHorizontalPageTurn(dir: 1, totalDxPt: -24, velocityPtPerMs: -0.5, widthPt: 400, durationMs: 120)
        )
        XCTAssertFalse(
            shouldCommitHorizontalPageTurn(dir: 1, totalDxPt: -140, velocityPtPerMs: 0.4, widthPt: 400, durationMs: 180)
        )
        XCTAssertFalse(
            shouldCommitHorizontalPageTurn(dir: -1, totalDxPt: 18, velocityPtPerMs: 0.05, widthPt: 400, durationMs: 420)
        )
    }

    func testComputePageTurnDurationSecScalesAndClamps() {
        XCTAssertEqual(computePageTurnDurationSec(widthPt: 400, remainingFraction: 1.0, isTap: true), 0.21, accuracy: 0.001)
        XCTAssertEqual(computePageTurnDurationSec(widthPt: 820, remainingFraction: 1.0, isTap: true), 0.25, accuracy: 0.001)
        XCTAssertEqual(computePageTurnDurationSec(widthPt: 400, remainingFraction: 0.1, isTap: false), 0.10, accuracy: 0.001)
        XCTAssertEqual(computePageTurnDurationSec(widthPt: 820, remainingFraction: 1.0, isTap: false), 0.24, accuracy: 0.001)
    }

    func testPatchBridgeConfigChapterFlagsUpdatesOnlyTargetFlags() {
        let base = #"{"fontSizeSp":19,"hasNextChapter":true,"hasPrevChapter":false,"nativeChapterPager":true}"#
        let patched = patchBridgeConfigChapterFlags(baseJson: base, hasPrev: true, hasNext: false)
        XCTAssertTrue(patched.contains(#""hasPrevChapter":true"#))
        XCTAssertTrue(patched.contains(#""hasNextChapter":false"#))
        XCTAssertTrue(patched.contains(#""nativeChapterPager":true"#))
    }

    func testBuildAppleChapterUrlHandlesTxtEpubAndOutOfRange() {
        XCTAssertNil(
            buildAppleChapterUrl(
                bookId: "b1", format: "TXT", sectionIndex: -1, epubSpine: [], totalSections: 3, chineseMode: "none", contentRevision: 0
            )
        )
        XCTAssertNil(
            buildAppleChapterUrl(
                bookId: "b1", format: "TXT", sectionIndex: 3, epubSpine: [], totalSections: 3, chineseMode: "none", contentRevision: 0
            )
        )
        XCTAssertEqual(
            buildAppleChapterUrl(
                bookId: "b1", format: "TXT", sectionIndex: 1, epubSpine: [], totalSections: 3, chineseMode: "s2t", contentRevision: 2
            ),
            "reader://reader.local/book/b1/txt/1.html?v=2-s2t"
        )
        XCTAssertEqual(
            buildAppleChapterUrl(
                bookId: "b2", format: "EPUB", sectionIndex: 0, epubSpine: ["OEBPS/ch 1.xhtml"], totalSections: 2, chineseMode: "none", contentRevision: 0
            ),
            "reader://reader.local/book/b2/epub/OEBPS/ch%201.xhtml?reader_frame=1&v=0-none"
        )
    }

    func testBuildPdfNightInvertTransformMapsPaperToThemeBackground() {
        let bg = parseRgbHex("#1D1F21")!
        let fg = parseRgbHex("#D4D7DC")!
        let xf = buildPdfNightInvertTransform(bgR: bg.r, bgG: bg.g, bgB: bg.b, fgR: fg.r, fgG: fg.g, fgB: fg.b)
        // White paper (1,1,1) -> dark bg
        XCTAssertEqual(xf.scaleR * 1.0 + xf.biasR, bg.r, accuracy: 0.002)
        XCTAssertEqual(xf.scaleG * 1.0 + xf.biasG, bg.g, accuracy: 0.002)
        XCTAssertEqual(xf.scaleB * 1.0 + xf.biasB, bg.b, accuracy: 0.002)
        // Black ink (0,0,0) -> dark fg
        XCTAssertEqual(xf.scaleR * 0.0 + xf.biasR, fg.r, accuracy: 0.002)
        XCTAssertEqual(xf.scaleG * 0.0 + xf.biasG, fg.g, accuracy: 0.002)
        XCTAssertEqual(xf.scaleB * 0.0 + xf.biasB, fg.b, accuracy: 0.002)
    }
}
