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
