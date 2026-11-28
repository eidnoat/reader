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
}
