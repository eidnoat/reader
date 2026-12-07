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

    func testExactSectionPagesIncrementByOnePerTurnAndVaryByDeviceLayout() {
        let weights: [Int64] = [600, 18_000, 18_000, 36_000]
        let phoneExact = [1, 18, 12, 35] // 66 pages
        let macExact = [1, 7, 5, 14] // 27 pages

        var expected = 1
        for sec in phoneExact.indices {
            for p in 1...phoneExact[sec] {
                let est = estimateWholeBookPagination(
                    sectionWeights: weights,
                    observedSectionPages: [:],
                    currentSection: sec,
                    chapterPageCurrent: p,
                    chapterPageTotal: phoneExact[sec],
                    exactSectionPages: phoneExact
                )
                XCTAssertEqual(est.pageTotal, 66)
                XCTAssertEqual(est.pageCurrent, expected)
                expected += 1
            }
        }

        let macMid = estimateWholeBookPagination(
            sectionWeights: weights,
            observedSectionPages: [:],
            currentSection: 2,
            chapterPageCurrent: 3,
            chapterPageTotal: 5,
            exactSectionPages: macExact
        )
        XCTAssertEqual(macMid.pageTotal, 27)
        XCTAssertEqual(macMid.pageCurrent, 11)

        let mapped = mapOverallFractionToSection(
            sectionWeights: weights,
            observedSectionPages: [:],
            targetFraction: macMid.overallFraction,
            exactSectionPages: macExact
        )
        XCTAssertEqual(mapped.sectionIndex, 2)
        XCTAssertEqual(mapped.localFraction, 0.5, accuracy: 1e-6)
    }

    func testPaginationLayoutKeyIgnoresThemeColorsAndChangesOnLayout() {
        let lightCfg = ##"{"bgHex":"#F6EFE1","fgHex":"#3A2E21","fontSizeSp":19,"lineHeight":1.6,"effectiveColumns":1,"hasNextChapter":true}"##
        let darkCfg = ##"{"bgHex":"#1D1F21","fgHex":"#D4D7DC","fontSizeSp":19,"lineHeight":1.6,"effectiveColumns":1,"hasNextChapter":false}"##
        let biggerCfg = ##"{"bgHex":"#F6EFE1","fgHex":"#3A2E21","fontSizeSp":22,"lineHeight":1.6,"effectiveColumns":1,"hasNextChapter":true}"##

        let kLight = computePaginationLayoutKey(bookId: "b1", contentRevision: 0, chineseConversion: "none", viewportWidthPx: 390, viewportHeightPx: 780, bridgeConfigJson: lightCfg)
        let kDark = computePaginationLayoutKey(bookId: "b1", contentRevision: 0, chineseConversion: "none", viewportWidthPx: 390, viewportHeightPx: 780, bridgeConfigJson: darkCfg)
        let kBigger = computePaginationLayoutKey(bookId: "b1", contentRevision: 0, chineseConversion: "none", viewportWidthPx: 390, viewportHeightPx: 780, bridgeConfigJson: biggerCfg)
        let kWide = computePaginationLayoutKey(bookId: "b1", contentRevision: 0, chineseConversion: "none", viewportWidthPx: 1024, viewportHeightPx: 780, bridgeConfigJson: lightCfg)

        XCTAssertEqual(kLight, kDark)
        XCTAssertNotEqual(kLight, kBigger)
        XCTAssertNotEqual(kLight, kWide)
    }

    func testPaginationCacheCodecRoundTripAndLru() {
        var entries: [PaginationCacheEntry] = []
        for i in 1...6 {
            entries = PaginationCacheCodec.putLru(existing: entries, layoutKey: "layout-\(i)", pages: [1, i * 2, i * 3])
        }
        let data = PaginationCacheCodec.encode(entries)!
        let decoded = PaginationCacheCodec.decode(data)
        XCTAssertEqual(decoded.count, 4)
        XCTAssertNil(decoded.first(where: { $0.k == "layout-1" }))
        XCTAssertEqual(decoded.first(where: { $0.k == "layout-6" })?.p, [1, 12, 18])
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

    func testPdfCropStoreSeparatesPaginatedAndScrolledPerBook() {
        let suiteName = "PdfCropStoreTests_\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let paginated = PdfCropInsets(top: 0.08, bottom: 0.10, left: 0.12, right: 0.14)
        let scrolled = PdfCropInsets(top: 0.04, bottom: 0.05, left: 0.20, right: 0.20)

        PdfCropStore.save(paginated, bookId: "book-1", isScrolled: false, defaults: defaults)
        PdfCropStore.save(scrolled, bookId: "book-1", isScrolled: true, defaults: defaults)

        XCTAssertEqual(PdfCropStore.load(bookId: "book-1", isScrolled: false, defaults: defaults), paginated)
        XCTAssertEqual(PdfCropStore.load(bookId: "book-1", isScrolled: true, defaults: defaults), scrolled)
        XCTAssertEqual(PdfCropStore.load(bookId: "book-2", isScrolled: false, defaults: defaults), .zero)

        // Clearing one mode leaves the other intact
        PdfCropStore.save(.zero, bookId: "book-1", isScrolled: false, defaults: defaults)
        XCTAssertEqual(PdfCropStore.load(bookId: "book-1", isScrolled: false, defaults: defaults), .zero)
        XCTAssertEqual(PdfCropStore.load(bookId: "book-1", isScrolled: true, defaults: defaults), scrolled)
    }

    func testPdfCropInsetsClampingPreservesMinimumVisibleArea() {
        let extreme = PdfCropInsets(top: 0.70, bottom: 0.70, left: 0.60, right: 0.60).clamped()
        XCTAssertGreaterThanOrEqual(extreme.visibleHeightFraction, PdfCropInsets.minVisibleFraction - 0.0001)
        XCTAssertGreaterThanOrEqual(extreme.visibleWidthFraction, PdfCropInsets.minVisibleFraction - 0.0001)
    }

    func testZoomedPanAndOverscrollComputesHorizontalOverflowAtBounds() {
        // Width 800, scale 2.0 => maxX = 400
        let inside = computeZoomedPanAndOverscroll(
            currentOffset: .zero,
            delta: CGSize(width: -250, height: 100),
            width: 800,
            height: 600,
            scale: 2.0
        )
        XCTAssertEqual(inside.offset.width, -250, accuracy: 0.01)
        XCTAssertEqual(inside.offset.height, 100, accuracy: 0.01)
        XCTAssertEqual(inside.overflowX, 0, accuracy: 0.01)

        // Push past right edge (-400) by another -90 -> overflowX = -90
        let overscrollLeft = computeZoomedPanAndOverscroll(
            currentOffset: CGSize(width: -400, height: 0),
            delta: CGSize(width: -90, height: 0),
            width: 800,
            height: 600,
            scale: 2.0
        )
        XCTAssertEqual(overscrollLeft.offset.width, -400, accuracy: 0.01)
        XCTAssertEqual(overscrollLeft.overflowX, -90, accuracy: 0.01)

        // Push past left edge (+400) by +75 -> overflowX = +75
        let overscrollRight = computeZoomedPanAndOverscroll(
            currentOffset: CGSize(width: 360, height: 0),
            delta: CGSize(width: 115, height: 0),
            width: 800,
            height: 600,
            scale: 2.0
        )
        XCTAssertEqual(overscrollRight.offset.width, 400, accuracy: 0.01)
        XCTAssertEqual(overscrollRight.overflowX, 75, accuracy: 0.01)
    }

    func testExpandSelfClosingXhtmlTagsExpandsNonVoidAndPreservesVoidAndSvg() {
        let input = """
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head>
        <meta charset="UTF-8"/>
        <title/>
        <link href="../Styles/Titlepage.css" rel="stylesheet"/>
        <script src="../../js/kobo.js" type="text/javascript"/>
        </head>
        <body>
        <div class="spacer"/>
        <p>Hello<br/>World</p>
        <svg viewBox="0 0 100 100"><image xlink:href="../Images/Cover.jpg"/></svg>
        <script>const s = "<div/>";</script>
        </body>
        </html>
        """
        let expanded = expandSelfClosingXhtmlTags(input)
        XCTAssertTrue(expanded.contains("<title></title>"))
        XCTAssertTrue(expanded.contains("<script src=\"../../js/kobo.js\" type=\"text/javascript\"></script>"))
        XCTAssertTrue(expanded.contains("<div class=\"spacer\"></div>"))
        XCTAssertTrue(expanded.contains("<meta charset=\"UTF-8\"/>"))
        XCTAssertTrue(expanded.contains("<link href=\"../Styles/Titlepage.css\" rel=\"stylesheet\"/>"))
        XCTAssertTrue(expanded.contains("<br/>"))
        XCTAssertTrue(expanded.contains("<image xlink:href=\"../Images/Cover.jpg\"/>"))
        XCTAssertTrue(expanded.contains("const s = \"<div/>\";"))
    }

    func testPdfSelectionCoordinateMappingAnchorAndHighlightHitTest() {
        XCTAssertEqual(parseNoteCharRange("range:12:34")?.start, 12)
        XCTAssertEqual(parseNoteCharRange("range:12:34")?.end, 34)
        XCTAssertNil(parseNoteCharRange("range:34:12"))
        XCTAssertNil(parseNoteCharRange("page:3"))

        let crop = PdfCropInsets(top: 0.1, bottom: 0.1, left: 0.1, right: 0.1)
        let mappedPt = mapCroppedViewPointToPdfNorm(viewX: 200, viewY: 400, viewW: 400, viewH: 800, crop: crop)
        XCTAssertEqual(mappedPt.normX, 0.5, accuracy: 0.001)
        XCTAssertEqual(mappedPt.normY, 0.5, accuracy: 0.001)

        let rawRect = PdfNormRect(left: 0.1, top: 0.1, right: 0.5, bottom: 0.5)
        let croppedRect = mapPdfRectToCroppedView(rawRect, crop: crop)!
        XCTAssertEqual(croppedRect.left, 0.0, accuracy: 0.001)
        XCTAssertEqual(croppedRect.top, 0.0, accuracy: 0.001)
        XCTAssertEqual(croppedRect.right, 0.5, accuracy: 0.001)
        XCTAssertEqual(croppedRect.bottom, 0.5, accuracy: 0.001)

        // Rect completely inside left cropped margin should return nil
        XCTAssertNil(mapPdfRectToCroppedView(PdfNormRect(left: 0.01, top: 0.2, right: 0.08, bottom: 0.3), crop: crop))

        let anchor = computePdfSelectionViewportAnchor(
            rects: [rawRect],
            crop: crop,
            pageFrame: CGRect(x: 100, y: 100, width: 400, height: 800),
            viewportSize: CGSize(width: 800, height: 1000)
        )
        XCTAssertEqual(anchor.anchorX, 200.0 / 800.0, accuracy: 0.001)
        XCTAssertEqual(anchor.topY, 100.0 / 1000.0, accuracy: 0.001)
        XCTAssertEqual(anchor.bottomY, 500.0 / 1000.0, accuracy: 0.001)

        let highlights = [
            PdfRenderedHighlight(noteId: "n1", color: "yellow", style: "highlight", rects: [rawRect]),
            PdfRenderedHighlight(noteId: "n2", color: "blue", style: "underline", rects: [PdfNormRect(left: 0.3, top: 0.2, right: 0.5, bottom: 0.3)]),
        ]
        XCTAssertEqual(
            pdfHighlightHitTest(pointInPage: CGPoint(x: 40, y: 40), pageSize: CGSize(width: 400, height: 800), crop: crop, highlights: highlights),
            "n1"
        )
        XCTAssertEqual(
            pdfHighlightHitTest(pointInPage: CGPoint(x: 150, y: 150), pageSize: CGSize(width: 400, height: 800), crop: crop, highlights: highlights),
            "n2"
        )
        XCTAssertNil(
            pdfHighlightHitTest(pointInPage: CGPoint(x: 350, y: 700), pageSize: CGSize(width: 400, height: 800), crop: crop, highlights: highlights)
        )
    }

    func testFindCurrentTocIndexMapsShiftedEpubSpineByHrefNotTocIndex() {
        let spine = ["cover.xhtml", "preface.xhtml", "toc.xhtml", "ch1.xhtml", "ch2.xhtml", "ch6.xhtml"]
        let toc = [
            TocRef(index: 0, href: "ch1.xhtml", page: nil),
            TocRef(index: 1, href: "ch2.xhtml", page: nil),
            TocRef(index: 2, href: "ch6.xhtml", page: nil),
        ]
        XCTAssertEqual(findCurrentTocIndex(format: "EPUB", sectionIndex: 3, pdfPageIndex: 0, epubSpine: spine, toc: toc), 0)
        XCTAssertEqual(findCurrentTocIndex(format: "EPUB", sectionIndex: 5, pdfPageIndex: 0, epubSpine: spine, toc: toc), 2)
    }

    func testFindCurrentTocIndexPdfHandlesFrontMatterAndOutOfOrderEntries() {
        let toc = [
            TocRef(index: 0, href: "page:5", page: 5),
            TocRef(index: 1, href: "page:30", page: 30),
            TocRef(index: 2, href: "page:0", page: 0),
        ]
        XCTAssertEqual(findCurrentTocIndex(format: "PDF", sectionIndex: 0, pdfPageIndex: 2, epubSpine: [], toc: Array(toc.prefix(2))), -1)
        XCTAssertEqual(findCurrentTocIndex(format: "PDF", sectionIndex: 0, pdfPageIndex: 40, epubSpine: [], toc: toc), 1)
    }

    func testFormatPdfSectionTitleCombinesPageAndChapterOrFallsBackToPage() {
        XCTAssertEqual(
            formatPdfSectionTitle(pageLabel: "Page 40", chapterTitle: "Inputs to Intrinsic Valuation"),
            "Page 40 · Inputs to Intrinsic Valuation"
        )
        XCTAssertEqual(formatPdfSectionTitle(pageLabel: "Page 40", chapterTitle: nil), "Page 40")
        XCTAssertEqual(formatPdfSectionTitle(pageLabel: "Page 40", chapterTitle: "   "), "Page 40")
    }

    func testComputePdfRenderWidthBucketRespectsDisplayScaleZoomCropAndCap() {
        XCTAssertEqual(
            computePdfRenderWidthBucket(
                viewportWidthPt: 1280,
                twoPageSpread: true,
                displayScale: 2.0,
                zoomScale: 1.0,
                visibleWidthFraction: 1.0,
                maxWidthPx: 3840
            ),
            1280
        )
        XCTAssertEqual(
            computePdfRenderWidthBucket(
                viewportWidthPt: 1280,
                twoPageSpread: true,
                displayScale: 2.0,
                zoomScale: 2.0,
                visibleWidthFraction: 1.0,
                maxWidthPx: 3840
            ),
            2880
        )
        XCTAssertEqual(
            computePdfRenderWidthBucket(
                viewportWidthPt: 640,
                twoPageSpread: false,
                displayScale: 1.0,
                zoomScale: 1.0,
                visibleWidthFraction: 1.0,
                maxWidthPx: 3840
            ),
            960
        )
        XCTAssertEqual(
            computePdfRenderWidthBucket(
                viewportWidthPt: 393,
                twoPageSpread: false,
                displayScale: 3.0,
                zoomScale: 1.0,
                visibleWidthFraction: 1.0,
                maxWidthPx: 3072
            ),
            1280
        )
        XCTAssertEqual(
            computePdfRenderWidthBucket(
                viewportWidthPt: 1400,
                twoPageSpread: false,
                displayScale: 2.0,
                zoomScale: 3.0,
                visibleWidthFraction: 0.5,
                maxWidthPx: 3072
            ),
            3072
        )
        XCTAssertEqual(
            computePdfRenderWidthBucket(
                viewportWidthPt: 1400,
                twoPageSpread: false,
                displayScale: 2.0,
                zoomScale: 3.0,
                visibleWidthFraction: 0.5,
                maxWidthPx: 3840
            ),
            3840
        )
    }

    func testApplyPdfNightInvertCGImageMapsColorsWithoutMutatingSource() throws {
        // 2x2 RGBA: top-left white paper, top-right black ink, bottom-left mid-gray, bottom-right translucent paper
        let sourceBytes: [UInt8] = [
            255, 255, 255, 255,
            0, 0, 0, 255,
            128, 128, 128, 255,
            255, 255, 255, 180,
        ]
        let src = try XCTUnwrap(makeCGImageFromRgba(width: 2, height: 2, rgba: Data(sourceBytes)))
        let dark = try XCTUnwrap(applyPdfNightInvertCGImage(src, bgHex: "#1D1F21", fgHex: "#D4D7DC"))

        let darkData = try XCTUnwrap(dark.dataProvider?.data as Data?)
        let bytes = [UInt8](darkData)
        XCTAssertEqual(bytes.count, 16)
        // White (255,255,255) -> #1D1F21
        XCTAssertEqual(bytes[0], 0x1D)
        XCTAssertEqual(bytes[1], 0x1F)
        XCTAssertEqual(bytes[2], 0x21)
        XCTAssertEqual(bytes[3], 255)
        // Black (0,0,0) -> #D4D7DC
        XCTAssertEqual(bytes[4], 0xD4)
        XCTAssertEqual(bytes[5], 0xD7)
        XCTAssertEqual(bytes[6], 0xDC)
        XCTAssertEqual(bytes[7], 255)
        // Alpha preserved on translucent pixel
        XCTAssertEqual(bytes[15], 180)
        // Source image data remains untouched white/black
        let srcCheck = try XCTUnwrap(src.dataProvider?.data as Data?)
        XCTAssertEqual([UInt8](srcCheck), sourceBytes)
    }

    func testCropPdfCGImageReturnsIndependentCroppedLightAndDarkImages() throws {
        let w = 40
        let h = 40
        var whitePixels = [UInt8](repeating: 255, count: w * h * 4)
        for i in stride(from: 0, to: whitePixels.count, by: 4) {
            whitePixels[i + 3] = 255
        }
        let lightSrc = try XCTUnwrap(makeCGImageFromRgba(width: w, height: h, rgba: Data(whitePixels)))
        let darkSrc = try XCTUnwrap(applyPdfNightInvertCGImage(lightSrc, bgHex: "#1D1F21", fgHex: "#D4D7DC"))

        let crop = PdfCropInsets(top: 0.1, bottom: 0.1, left: 0.1, right: 0.1)
        let lightCropped = cropPdfCGImage(from: lightSrc, crop: crop)
        let darkCropped = cropPdfCGImage(from: darkSrc, crop: crop)

        XCTAssertEqual(lightCropped.width, 32)
        XCTAssertEqual(lightCropped.height, 32)
        XCTAssertEqual(darkCropped.width, 32)
        XCTAssertEqual(darkCropped.height, 32)

        func sampleRgba(_ img: CGImage) -> [UInt8]? {
            var px = [UInt8](repeating: 0, count: 4)
            guard let ctx = CGContext(
                data: &px,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            ctx.interpolationQuality = .none
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return px
        }

        XCTAssertEqual(sampleRgba(lightCropped), [255, 255, 255, 255])
        XCTAssertEqual(sampleRgba(darkCropped), [0x1D, 0x1F, 0x21, 255])
    }

    #if os(iOS)
    func testIsPointNearIosHandleAvoidsSelectionHandleZones() {
        let size = CGSize(width: 400, height: 800)
        let segments = [
            IosHandleAvoidSegment(x: 0.2, topY: 0.25, bottomY: 0.28),
            IosHandleAvoidSegment(x: 0.75, topY: 0.35, bottomY: 0.38),
        ]
        // Near start handle (80, 212) and end handle (300, 292)
        XCTAssertTrue(isPointNearIosHandle(point: CGPoint(x: 88, y: 210), boundsSize: size, segments: segments))
        XCTAssertTrue(isPointNearIosHandle(point: CGPoint(x: 310, y: 315), boundsSize: size, segments: segments))
        // Away from both handles (middle of text / other paragraph)
        XCTAssertFalse(isPointNearIosHandle(point: CGPoint(x: 200, y: 500), boundsSize: size, segments: segments))
        XCTAssertFalse(isPointNearIosHandle(point: CGPoint(x: 80, y: 120), boundsSize: size, segments: segments))
    }
    #endif

    func testComputePdfChapterRemainingPagesComputesChapterLeftAndFallbacks() {
        let toc = [
            TocRef(index: 0, href: "page:5", page: 5),
            TocRef(index: 1, href: "page:30", page: 30),
            TocRef(index: 2, href: "page:68", page: 68),
            TocRef(index: 3, href: "page:75", page: 75),
            TocRef(index: 4, href: "page:0", page: 0),
        ]
        // Inside chapter starting at 68, next at 75 -> pages 68..74 (at 69, 5 pages left: 70..74)
        XCTAssertEqual(computePdfChapterRemainingPages(pdfPageIndex: 69, pdfPageCount: 141, currentTocIdx: 2, toc: toc), 5)
        // Last page of chapter
        XCTAssertEqual(computePdfChapterRemainingPages(pdfPageIndex: 74, pdfPageCount: 141, currentTocIdx: 2, toc: toc), 0)
        // Last chapter to end of book
        XCTAssertEqual(computePdfChapterRemainingPages(pdfPageIndex: 130, pdfPageCount: 141, currentTocIdx: 3, toc: toc), 10)
        // No active chapter / empty TOC -> nil (fallback to whole-book remaining)
        XCTAssertNil(computePdfChapterRemainingPages(pdfPageIndex: 2, pdfPageCount: 141, currentTocIdx: -1, toc: Array(toc.prefix(2))))
        XCTAssertNil(computePdfChapterRemainingPages(pdfPageIndex: 10, pdfPageCount: 141, currentTocIdx: -1, toc: []))
    }

    func testComputeTapEdgeFractionAndResolveTapZoneAction() {
        // Narrow phone (375pt -> 60pt -> 16%)
        XCTAssertEqual(computeTapEdgeFraction(viewportWidth: 375), 0.16, accuracy: 0.001)
        // Tablet (820pt -> capped at 96pt -> ~11.7%)
        XCTAssertEqual(computeTapEdgeFraction(viewportWidth: 820), 96.0 / 820.0, accuracy: 0.001)
        // Desktop wide (1200pt -> 96pt = 8%)
        XCTAssertEqual(computeTapEdgeFraction(viewportWidth: 1200), 0.08, accuracy: 0.001)
        // Ultra wide (2400pt -> min clamped at 6%)
        XCTAssertEqual(computeTapEdgeFraction(viewportWidth: 2400), 0.06, accuracy: 0.001)

        // Default three-zone at 375pt (edge = 0.16): 0.25 used to flip prev, now stays center
        XCTAssertEqual(resolveTapZoneAction(tapZoneMode: "threezone", normX: 0.10, normY: 0.5, viewportWidth: 375), .prev)
        XCTAssertEqual(resolveTapZoneAction(tapZoneMode: "threezone", normX: 0.25, normY: 0.5, viewportWidth: 375), .center)
        XCTAssertEqual(resolveTapZoneAction(tapZoneMode: "threezone", normX: 0.75, normY: 0.5, viewportWidth: 375), .center)
        XCTAssertEqual(resolveTapZoneAction(tapZoneMode: "threezone", normX: 0.90, normY: 0.5, viewportWidth: 375), .next)

        // Swapped three-zone at 820pt (edge ~0.117)
        XCTAssertEqual(resolveTapZoneAction(tapZoneMode: "swapped", normX: 0.08, normY: 0.5, viewportWidth: 820), .next)
        XCTAssertEqual(resolveTapZoneAction(tapZoneMode: "swapped", normX: 0.25, normY: 0.5, viewportWidth: 820), .center)
        XCTAssertEqual(resolveTapZoneAction(tapZoneMode: "swapped", normX: 0.92, normY: 0.5, viewportWidth: 820), .prev)

        // Fullscreennext center box expanded to 0.30...0.70
        XCTAssertEqual(resolveTapZoneAction(tapZoneMode: "fullscreennext", normX: 0.32, normY: 0.32, viewportWidth: 390), .center)
        XCTAssertEqual(resolveTapZoneAction(tapZoneMode: "fullscreennext", normX: 0.68, normY: 0.68, viewportWidth: 390), .center)
        XCTAssertEqual(resolveTapZoneAction(tapZoneMode: "fullscreennext", normX: 0.20, normY: 0.50, viewportWidth: 390), .next)
    }

    func testPdfActiveSelectionHitTestAndPopoverClamping() {
        let crop = PdfCropInsets(top: 0.1, bottom: 0.1, left: 0.1, right: 0.1)
        let rects = [PdfNormRect(left: 0.1, top: 0.1, right: 0.5, bottom: 0.3)]
        XCTAssertTrue(
            pdfActiveSelectionHitTest(
                pointInPage: CGPoint(x: 100, y: 80),
                pageSize: CGSize(width: 400, height: 800),
                crop: crop,
                rects: rects
            )
        )
        XCTAssertFalse(
            pdfActiveSelectionHitTest(
                pointInPage: CGPoint(x: 350, y: 700),
                pageSize: CGSize(width: 400, height: 800),
                crop: crop,
                rects: rects
            )
        )

        // Popover clamping near top-right corner
        let vp = CGSize(width: 390, height: 844)
        let pop = CGSize(width: 240, height: 180)
        let topRight = computeSelectionPopoverPosition(
            viewportSize: vp,
            popoverSize: pop,
            anchorNormX: 0.96,
            selTopNormY: 0.05,
            selBottomNormY: 0.08
        )
        XCTAssertLessThanOrEqual(topRight.x + pop.width * 0.5, vp.width - 12 + 0.01)
        XCTAssertGreaterThanOrEqual(topRight.y - pop.height * 0.5, 12 - 0.01)
        XCTAssertLessThanOrEqual(topRight.y + pop.height * 0.5, vp.height - 12 + 0.01)
    }
}
