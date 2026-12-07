package com.eidnoat.reader

import com.eidnoat.reader.ui.adaptive.DeviceLayoutClass
import com.eidnoat.reader.ui.reader.BUILTIN_THEME_PRESETS
import com.eidnoat.reader.ui.reader.CustomThemeItem
import com.eidnoat.reader.ui.reader.NativeJsCallbacks
import com.eidnoat.reader.ui.reader.PaginationCacheCodec
import com.eidnoat.reader.ui.reader.PdfCropInsets
import com.eidnoat.reader.ui.reader.PdfNormRect
import com.eidnoat.reader.ui.reader.TapZoneAction
import com.eidnoat.reader.ui.reader.TocRef
import com.eidnoat.reader.ui.reader.ViewSettingsState
import com.eidnoat.reader.ui.reader.computeFootnotePopoverOffset
import com.eidnoat.reader.ui.reader.computePaginationLayoutKey
import com.eidnoat.reader.ui.reader.computePdfChapterRemainingPages
import com.eidnoat.reader.ui.reader.computeSelectionPillOffset
import com.eidnoat.reader.ui.reader.computeTapEdgeFraction
import com.eidnoat.reader.ui.reader.estimateWholeBookPagination
import com.eidnoat.reader.ui.reader.findCurrentTocIndex
import com.eidnoat.reader.ui.reader.formatPdfSectionTitle
import com.eidnoat.reader.ui.reader.mapOverallFractionToSection
import com.eidnoat.reader.ui.reader.buildPdfNightInvertMatrixValues
import com.eidnoat.reader.ui.reader.pdfActiveSelectionHitTest
import com.eidnoat.reader.ui.reader.resolveEffectiveColumnCount
import com.eidnoat.reader.ui.reader.resolveReaderPalette
import com.eidnoat.reader.ui.reader.resolveTapZoneAction
import com.eidnoat.reader.ui.reader.snapRenderWidthBucket
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ViewSettingsStateTest {
    @Test
    fun jsonRoundTripPreservesAllFields() {
        val original = ViewSettingsState.defaultForTablet().copy(
            customFontId = "abc123",
            chineseConversion = "s2t",
            themePreset = "custom",
            activeCustomThemeId = "t1",
            customThemes = listOf(
                CustomThemeItem("t1", "暖纸", "#FAF0E0", "#2E2418", "#D86018", false),
            ),
            volumeKeysToFlip = true,
            keepScreenOn = true,
        )
        val decoded = ViewSettingsState.fromJson(original.toJson())
        assertEquals(original, decoded)
    }

    @Test
    fun paletteResolvesLightAndDarkThemesAndLegacyMigration() {
        assertEquals(6, BUILTIN_THEME_PRESETS.size)

        val settings = ViewSettingsState(
            colorMode = "system",
            lightThemePreset = "sepia",
            darkThemePreset = "oledblack",
        )
        val sepiaLight = resolveReaderPalette(settings, isSystemDark = false)
        assertFalse(sepiaLight.isDark)
        assertEquals("#F6EFE1", sepiaLight.bgHex)

        val oledAutoDark = resolveReaderPalette(settings, isSystemDark = true)
        assertTrue(oledAutoDark.isDark)
        assertEquals("oledblack", oledAutoDark.id)

        val customSettings = ViewSettingsState(
            colorMode = "light",
            lightThemePreset = "custom",
            lightCustomThemeId = "c1",
            darkThemePreset = "custom",
            darkCustomThemeId = "c2",
            customThemes = listOf(
                CustomThemeItem("c1", "Day", "#FAF0E0", "#2E2418", "#D86018", false),
                CustomThemeItem("c2", "Night", "#101216", "#D8DCE2", "#EAECEF", true),
            ),
        )
        assertEquals("c1", resolveReaderPalette(customSettings, isSystemDark = true).id)
        assertEquals("c2", resolveReaderPalette(customSettings.copy(colorMode = "dark"), isSystemDark = false).id)

        val migrated = ViewSettingsState.fromJson("""{"colorMode":"oled","themePreset":"white"}""")
        assertEquals("dark", migrated.colorMode)
        assertEquals("oledblack", migrated.darkThemePreset)
        assertEquals("#000000", resolveReaderPalette(migrated, isSystemDark = false).bgHex)
    }

    @Test
    fun columnResolutionAdaptsToPhoneTabletPortraitLandscapeAndFoldable() {
        val autoSettings = ViewSettingsState(columnMode = "auto")
        assertEquals(1, resolveEffectiveColumnCount(autoSettings, DeviceLayoutClass.PhoneCompact, isLandscape = false, hingeGapDp = 0))
        assertEquals(1, resolveEffectiveColumnCount(autoSettings, DeviceLayoutClass.PhoneCompact, isLandscape = true, hingeGapDp = 0))
        assertEquals(1, resolveEffectiveColumnCount(autoSettings, DeviceLayoutClass.TabletMedium, isLandscape = false, hingeGapDp = 0))
        // Portrait tablet stays 1-column even on >=840dp screens
        assertEquals(1, resolveEffectiveColumnCount(autoSettings, DeviceLayoutClass.TabletExpanded, isLandscape = false, hingeGapDp = 0))
        // Landscape expanded tablet and unfolded foldable switch to 2 columns
        assertEquals(2, resolveEffectiveColumnCount(autoSettings, DeviceLayoutClass.TabletExpanded, isLandscape = true, hingeGapDp = 0))
        assertEquals(2, resolveEffectiveColumnCount(autoSettings, DeviceLayoutClass.TabletMedium, isLandscape = false, hingeGapDp = 24))
        // Explicit double still honors tablet user preference
        assertEquals(2, resolveEffectiveColumnCount(autoSettings.copy(columnMode = "double"), DeviceLayoutClass.TabletMedium, isLandscape = false, hingeGapDp = 0))
        assertEquals(
            1,
            resolveEffectiveColumnCount(autoSettings.copy(writingMode = "vertical-rl"), DeviceLayoutClass.TabletExpanded, isLandscape = true, hingeGapDp = 0),
        )
    }

    @Test
    fun findsCurrentTocIndexForEpubTxtAndPdf() {
        val epubSpine = listOf("Text/cover.xhtml", "Text/ch1.xhtml", "Text/ch1_part2.xhtml", "Text/ch2.xhtml")
        val epubToc = listOf(
            TocRef(0, "Text/cover.xhtml", null),
            TocRef(1, "Text/ch1.xhtml", null),
            TocRef(2, "Text/ch2.xhtml#sec1", null),
        )
        assertEquals(1, findCurrentTocIndex("EPUB", 1, 0, epubSpine, epubToc))
        // Unlisted intermediate spine file falls back to owning chapter (ch1)
        assertEquals(1, findCurrentTocIndex("EPUB", 2, 0, epubSpine, epubToc))
        assertEquals(2, findCurrentTocIndex("EPUB", 3, 0, epubSpine, epubToc))

        // Front-matter spine entries shift spineIndex vs toc.index (e.g. spine 6 = Ch1, toc[6] = Ch6)
        val shiftedSpine = listOf("cover.xhtml", "preface.xhtml", "toc.xhtml", "ch1.xhtml", "ch2.xhtml", "ch3.xhtml", "ch6.xhtml")
        val shiftedToc = listOf(
            TocRef(0, "ch1.xhtml", null),
            TocRef(1, "ch2.xhtml", null),
            TocRef(2, "ch3.xhtml", null),
            TocRef(3, "ch6.xhtml", null),
        )
        assertEquals(0, findCurrentTocIndex("EPUB", 3, 0, shiftedSpine, shiftedToc))
        assertEquals(3, findCurrentTocIndex("EPUB", 6, 0, shiftedSpine, shiftedToc))

        val pdfToc = listOf(
            TocRef(0, "p0", 0),
            TocRef(1, "p10", 10),
            TocRef(2, "p25", 25),
        )
        assertEquals(1, findCurrentTocIndex("PDF", 0, 15, emptyList(), pdfToc))

        val txtToc = listOf(
            TocRef(0, "0", 0),
            TocRef(1, "1", 1),
        )
        assertEquals(1, findCurrentTocIndex("TXT", 1, 0, emptyList(), txtToc))
    }

    @Test
    fun nativeJsCallbacksDispatchesEveryBridgeEventWithoutRecursion() {
        var readyCount = 0
        var tapped = 0f to 0f
        var boundaryDir = 0
        var posCur = 0
        var posTotal = 0
        var posFraction = 0.0
        var posLocator = ""
        var selection = false
        var selAnchorX = 0f
        var selTopY = 0f
        var selBottomY = 0f
        var hlId = ""
        var imgSrc = ""
        var fnTitle = ""
        var fnBody = ""
        var fnX = 0f
        var fnTopY = 0f
        var fnBottomY = 0f
        var linkHref = ""
        var touchHeartbeats = 0

        val cb = NativeJsCallbacks(
            dispatch = { it() },
            onReadyCallback = { readyCount += 1 },
            onTapCallback = { x, y -> tapped = x to y },
            onChapterBoundaryCallback = { boundaryDir = it },
            onPositionChangedCallback = { c, t, f, l ->
                posCur = c
                posTotal = t
                posFraction = f
                posLocator = l
            },
            onSelectionChangedCallback = { has, ax, ty, by ->
                selection = has
                selAnchorX = ax
                selTopY = ty
                selBottomY = by
            },
            onHighlightTapCallback = { hlId = it },
            onImageTapCallback = { imgSrc = it },
            onFootnoteTapCallback = { l, b, nx, nt, nb ->
                fnTitle = l
                fnBody = b
                fnX = nx
                fnTopY = nt
                fnBottomY = nb
            },
            onInternalLinkCallback = { linkHref = it },
            onTouchHeartbeatCallback = { touchHeartbeats += 1 },
        )

        cb.onBridgeReady()
        cb.onTap(0.5, 0.25)
        cb.onChapterBoundary(1)
        cb.onPositionChanged(3, 10, 0.222, "char:120")
        cb.onSelectionChanged(true, 0.45, 0.60, 0.66)
        cb.onHighlightTap("note-42")
        cb.onImageTap("https://reader.local/a.png")
        cb.onFootnoteTap("fn", "detail", 0.35, 0.40, 0.44)
        cb.onInternalLink("ch2.xhtml#s1")
        cb.onTouchHeartbeat()

        assertEquals(1, readyCount)
        assertEquals(0.5f, tapped.first, 1e-4f)
        assertEquals(0.25f, tapped.second, 1e-4f)
        assertEquals(1, boundaryDir)
        assertEquals(3, posCur)
        assertEquals(10, posTotal)
        assertEquals(0.222, posFraction, 1e-6)
        assertEquals("char:120", posLocator)
        assertTrue(selection)
        assertEquals(0.45f, selAnchorX, 1e-4f)
        assertEquals(0.60f, selTopY, 1e-4f)
        assertEquals(0.66f, selBottomY, 1e-4f)
        assertEquals("note-42", hlId)
        assertEquals("https://reader.local/a.png", imgSrc)
        assertEquals("fn", fnTitle)
        assertEquals("detail", fnBody)
        assertEquals(0.35f, fnX, 1e-4f)
        assertEquals(0.40f, fnTopY, 1e-4f)
        assertEquals(0.44f, fnBottomY, 1e-4f)
        assertEquals("ch2.xhtml#s1", linkHref)
        assertEquals(1, touchHeartbeats)
    }

    @Test
    fun estimatesWholeBookPaginationAndWeightedFractionMapping() {
        // Cover (600B, 1 page) + Chapter 1 (18KB -> 10 pages observed) + Chapter 2 (36KB -> ~20 pages est)
        val weights = listOf(600L, 18_000L, 36_000L)
        val observed = mapOf(0 to 1, 1 to 10)
        val est = estimateWholeBookPagination(
            sectionWeights = weights,
            observedSectionPages = observed,
            currentSection = 1,
            chapterPageCurrent = 4,
            chapterPageTotal = 10,
        )
        // Total = 1 (cover) + 10 (ch1) + 20 (ch2) = 31 pages; current = 1 + 4 = 5; remaining = 26
        assertEquals(5, est.pageCurrent)
        assertEquals(31, est.pageTotal)
        assertEquals(26, est.remainingPages)
        assertEquals(4.0 / 30.0, est.overallFraction, 1e-6)

        val (seekSec, localFrac) = mapOverallFractionToSection(weights, observed, est.overallFraction)
        assertEquals(1, seekSec)
        assertEquals(3.0 / 9.0, localFrac, 1e-6)

        val (endSec, endFrac) = mapOverallFractionToSection(weights, observed, 1.0)
        assertEquals(2, endSec)
        assertEquals(1.0, endFrac, 1e-6)
    }

    @Test
    fun wholeBookPageTotalStaysInvariantAcrossChapterSwitchesWithVaryingRenderedPages() {
        val weights = listOf(600L, 18_000L, 18_000L, 36_000L) // Fixed virtual pages: 1 + 10 + 10 + 20 = 41
        val cover = estimateWholeBookPagination(weights, emptyMap(), 0, 1, 1)
        val ch1Start = estimateWholeBookPagination(weights, mapOf(0 to 1, 1 to 18), 1, 1, 18)
        val ch1End = estimateWholeBookPagination(weights, mapOf(0 to 1, 1 to 18), 1, 18, 18)
        val ch2Start = estimateWholeBookPagination(weights, mapOf(0 to 1, 1 to 18, 2 to 4), 2, 1, 4)
        val ch2End = estimateWholeBookPagination(weights, mapOf(0 to 1, 1 to 18, 2 to 4), 2, 4, 4)
        val ch3End = estimateWholeBookPagination(weights, mapOf(0 to 1, 1 to 18, 2 to 4, 3 to 35), 3, 35, 35)

        assertEquals(41, cover.pageTotal)
        assertEquals(41, ch1Start.pageTotal)
        assertEquals(41, ch1End.pageTotal)
        assertEquals(41, ch2Start.pageTotal)
        assertEquals(41, ch2End.pageTotal)
        assertEquals(41, ch3End.pageTotal)

        // Monotonic page progression across chapter boundaries
        assertEquals(1, cover.pageCurrent)
        assertEquals(2, ch1Start.pageCurrent)
        assertEquals(11, ch1End.pageCurrent)
        assertEquals(12, ch2Start.pageCurrent)
        assertEquals(21, ch2End.pageCurrent)
        assertEquals(41, ch3End.pageCurrent)
        assertEquals(1.0, ch3End.overallFraction, 1e-6)
    }

    @Test
    fun exactSectionPagesIncrementStrictlyByOneOnEveryPageTurnAndDifferPerDevice() {
        val weights = listOf(600L, 18_000L, 18_000L, 36_000L)
        // Same book measured on phone (narrow, 1 column) vs tablet/desktop (wide, 2 columns)
        val phoneExact = listOf(1, 18, 12, 35) // total = 66
        val tabletExact = listOf(1, 7, 5, 14) // total = 27

        var expectedPhonePage = 1
        for (sec in phoneExact.indices) {
            for (p in 1..phoneExact[sec]) {
                val est = estimateWholeBookPagination(
                    sectionWeights = weights,
                    observedSectionPages = emptyMap(),
                    currentSection = sec,
                    chapterPageCurrent = p,
                    chapterPageTotal = phoneExact[sec],
                    exactSectionPages = phoneExact,
                )
                assertEquals(66, est.pageTotal)
                assertEquals(expectedPhonePage, est.pageCurrent)
                expectedPhonePage++
            }
        }

        val tabletMid = estimateWholeBookPagination(
            sectionWeights = weights,
            observedSectionPages = emptyMap(),
            currentSection = 2,
            chapterPageCurrent = 3,
            chapterPageTotal = 5,
            exactSectionPages = tabletExact,
        )
        assertEquals(27, tabletMid.pageTotal)
        assertEquals(1 + 7 + 3, tabletMid.pageCurrent)

        val (seekSec, localFrac) = mapOverallFractionToSection(
            sectionWeights = weights,
            observedSectionPages = emptyMap(),
            targetFraction = tabletMid.overallFraction,
            exactSectionPages = tabletExact,
        )
        assertEquals(2, seekSec)
        assertEquals(2.0 / 4.0, localFrac, 1e-6)
    }

    @Test
    fun paginationLayoutKeyIgnoresThemeColorsAndChangesOnTypographyOrViewport() {
        val lightCfg = """{"bgHex":"#F6EFE1","fgHex":"#3A2E21","fontSizeSp":19,"lineHeight":1.6,"effectiveColumns":1,"hasNextChapter":true}"""
        val darkCfg = """{"bgHex":"#1D1F21","fgHex":"#D4D7DC","fontSizeSp":19,"lineHeight":1.6,"effectiveColumns":1,"hasNextChapter":false}"""
        val biggerFontCfg = """{"bgHex":"#F6EFE1","fgHex":"#3A2E21","fontSizeSp":22,"lineHeight":1.6,"effectiveColumns":1,"hasNextChapter":true}"""

        val kLight = computePaginationLayoutKey("b1", 0, "none", 390, 780, lightCfg)
        val kDark = computePaginationLayoutKey("b1", 0, "none", 390, 780, darkCfg)
        val kBigger = computePaginationLayoutKey("b1", 0, "none", 390, 780, biggerFontCfg)
        val kWide = computePaginationLayoutKey("b1", 0, "none", 1024, 780, lightCfg)

        assertEquals(kLight, kDark)
        assertTrue(kLight != kBigger)
        assertTrue(kLight != kWide)
    }

    @Test
    fun paginationCacheCodecRoundTripsAndEnforcesLruLimit() {
        var map = LinkedHashMap<String, List<Int>>()
        for (i in 1..6) {
            map = PaginationCacheCodec.putLru(map, "layout-$i", listOf(1, i * 2, i * 3))
        }
        val encoded = PaginationCacheCodec.encode(map)
        val decoded = PaginationCacheCodec.decode(encoded)
        assertEquals(4, decoded.size)
        assertEquals(null, decoded["layout-1"])
        assertEquals(null, decoded["layout-2"])
        assertEquals(listOf(1, 12, 18), decoded["layout-6"])
    }

    @Test
    fun positionsSelectionPillAboveOrBelowAndClampsToViewportEdges() {
        // Normal middle selection: placed centered above selection
        val (xMid, yMid) = computeSelectionPillOffset(
            viewportW = 1000,
            viewportH = 1600,
            pillW = 300,
            pillH = 60,
            anchorNormX = 0.5f,
            selTopNormY = 0.5f,
            selBottomNormY = 0.55f,
            gapPx = 16,
            handleClearancePx = 40,
            marginPx = 10,
        )
        assertEquals(350, xMid)
        assertEquals(800 - 60 - 16, yMid)

        // Selection near top-left: clamps x to marginPx and flips below selBottomNormY + handleClearancePx
        val (xTopLeft, yTopLeft) = computeSelectionPillOffset(
            viewportW = 1000,
            viewportH = 1600,
            pillW = 300,
            pillH = 60,
            anchorNormX = 0.02f,
            selTopNormY = 0.02f,
            selBottomNormY = 0.06f,
            gapPx = 16,
            handleClearancePx = 40,
            marginPx = 10,
        )
        assertEquals(10, xTopLeft)
        assertEquals(96 + 40, yTopLeft)
    }

    @Test
    fun positionsInlineFootnotePopoverBelowOrAboveAndClampsEdges() {
        // Middle anchor: places cleanly below footnote anchor
        val (x1, y1) = computeFootnotePopoverOffset(
            viewportW = 1000,
            viewportH = 1600,
            cardW = 480,
            cardH = 220,
            anchorNormX = 0.5f,
            anchorTopNormY = 0.30f,
            anchorBottomNormY = 0.33f,
            gapPx = 12,
            marginPx = 16,
        )
        assertEquals(260, x1)
        assertEquals(528 + 12, y1)

        // Near bottom-right edge: clamps X inside right margin and flips above footnote anchor
        val (x2, y2) = computeFootnotePopoverOffset(
            viewportW = 1000,
            viewportH = 1600,
            cardW = 480,
            cardH = 220,
            anchorNormX = 0.96f,
            anchorTopNormY = 0.90f,
            anchorBottomNormY = 0.93f,
            gapPx = 12,
            marginPx = 16,
        )
        assertEquals(1000 - 480 - 16, x2)
        assertEquals(1440 - 220 - 12, y2)
    }

    @Test
    fun pdfNightInvertMatrixMapsWhitePaperToStatusBarBgAndBlackInkToFg() {
        val darkGray = buildPdfNightInvertMatrixValues(
            bgR = 0x1D / 255f,
            bgG = 0x1F / 255f,
            bgB = 0x21 / 255f,
            fgR = 0xD4 / 255f,
            fgG = 0xD7 / 255f,
            fgB = 0xDC / 255f,
        )
        assertEquals(20, darkGray.size)
        assertEquals(29f, darkGray[0] * 255f + darkGray[4], 1e-3f)
        assertEquals(31f, darkGray[6] * 255f + darkGray[9], 1e-3f)
        assertEquals(33f, darkGray[12] * 255f + darkGray[14], 1e-3f)
        assertEquals(212f, darkGray[4], 1e-3f)
        assertEquals(215f, darkGray[9], 1e-3f)
        assertEquals(220f, darkGray[14], 1e-3f)
        assertEquals(1f, darkGray[18], 1e-5f)
        assertEquals(0f, darkGray[19], 1e-5f)

        val oled = buildPdfNightInvertMatrixValues(
            bgR = 0f,
            bgG = 0f,
            bgB = 0f,
            fgR = 0xC8 / 255f,
            fgG = 0xCC / 255f,
            fgB = 0xD1 / 255f,
        )
        assertEquals(0f, oled[0] * 255f + oled[4], 1e-3f)
        assertEquals(0f, oled[6] * 255f + oled[9], 1e-3f)
        assertEquals(0f, oled[12] * 255f + oled[14], 1e-3f)
        assertEquals(200f, oled[4], 1e-3f)
        assertEquals(204f, oled[9], 1e-3f)
        assertEquals(209f, oled[14], 1e-3f)

        val lowContrast = buildPdfNightInvertMatrixValues(
            bgR = 0x1D / 255f,
            bgG = 0x1F / 255f,
            bgB = 0x21 / 255f,
            fgR = 0x1D / 255f,
            fgG = 0x1F / 255f,
            fgB = 0x21 / 255f,
        )
        assertEquals(29f, lowContrast[0] * 255f + lowContrast[4], 1e-3f)
        assertEquals(31f, lowContrast[6] * 255f + lowContrast[9], 1e-3f)
        assertEquals(33f, lowContrast[12] * 255f + lowContrast[14], 1e-3f)
        assertTrue(lowContrast[4] > 180f && lowContrast[9] > 180f && lowContrast[14] > 180f)
    }

    @Test
    fun pdfSectionTitleAndOutOfOrderTocBehavior() {
        val toc = listOf(
            TocRef(0, "page:5", 5),
            TocRef(1, "page:30", 30),
            TocRef(2, "page:0", 0),
        )
        assertEquals(-1, findCurrentTocIndex("PDF", 0, 2, emptyList(), toc.take(2)))
        assertEquals(1, findCurrentTocIndex("PDF", 0, 40, emptyList(), toc))

        assertEquals(
            "第 40 页 · Inputs to Intrinsic Valuation",
            formatPdfSectionTitle("第 40 页", "Inputs to Intrinsic Valuation"),
        )
        assertEquals("Page 40", formatPdfSectionTitle("Page 40", "   "))
        assertEquals("Page 40", formatPdfSectionTitle("Page 40", null))
    }

    @Test
    fun snapRenderWidthBucketSupersamplesCleanly() {
        assertEquals(960, snapRenderWidthBucket(600))
        assertEquals(960, snapRenderWidthBucket(960))
        assertEquals(1280, snapRenderWidthBucket(1080))
        assertEquals(1600, snapRenderWidthBucket(1400))
        assertEquals(1920, snapRenderWidthBucket(1800))
        assertEquals(2400, snapRenderWidthBucket(2200))
        assertEquals(3072, snapRenderWidthBucket(3500))
    }

    @Test
    fun pdfChapterRemainingPagesComputesChapterLeftAndFallbacks() {
        val toc = listOf(
            TocRef(0, "page:5", 5),
            TocRef(1, "page:30", 30),
            TocRef(2, "page:68", 68),
            TocRef(3, "page:75", 75),
            TocRef(4, "page:0", 0),
        )
        assertEquals(5, computePdfChapterRemainingPages(69, 141, 2, toc))
        assertEquals(0, computePdfChapterRemainingPages(74, 141, 2, toc))
        assertEquals(10, computePdfChapterRemainingPages(130, 141, 3, toc))
        assertEquals(null, computePdfChapterRemainingPages(2, 141, -1, toc.take(2)))
        assertEquals(null, computePdfChapterRemainingPages(10, 141, -1, emptyList()))
    }

    @Test
    fun tapEdgeFractionAndResolveTapZoneActionMatchCrossPlatformSpec() {
        // 390dp phone: 390 * 0.16 = 62.4 -> 0.16 edge fraction
        assertEquals(0.16f, computeTapEdgeFraction(390f), 1e-4f)
        // 1024dp tablet: 1024 * 0.16 capped at 96 -> 96 / 1024 = 0.09375
        assertEquals(96f / 1024f, computeTapEdgeFraction(1024f), 1e-4f)
        // Ultra-wide 2000dp: 96 / 2000 = 0.048 clamped to 0.06
        assertEquals(0.06f, computeTapEdgeFraction(2000f), 1e-4f)

        assertEquals(TapZoneAction.Prev, resolveTapZoneAction("default", 0.10f, 0.5f, 390f))
        assertEquals(TapZoneAction.Center, resolveTapZoneAction("default", 0.25f, 0.5f, 390f))
        assertEquals(TapZoneAction.Next, resolveTapZoneAction("default", 0.90f, 0.5f, 390f))

        assertEquals(TapZoneAction.Next, resolveTapZoneAction("swapped", 0.10f, 0.5f, 390f))
        assertEquals(TapZoneAction.Center, resolveTapZoneAction("swapped", 0.50f, 0.5f, 390f))
        assertEquals(TapZoneAction.Prev, resolveTapZoneAction("swapped", 0.90f, 0.5f, 390f))

        assertEquals(TapZoneAction.Center, resolveTapZoneAction("fullscreennext", 0.30f, 0.70f, 390f))
        assertEquals(TapZoneAction.Next, resolveTapZoneAction("fullscreennext", 0.28f, 0.50f, 390f))
        assertEquals(TapZoneAction.Next, resolveTapZoneAction("fullscreennext", 0.50f, 0.72f, 390f))
    }

    @Test
    fun nativeJsCallbacksDispatchesBootFirstPaintAndSelectionState() {
        var bootedCount = 0
        var firstPaintCount = 0
        val events = mutableListOf<Triple<Boolean, Boolean, Float>>()

        val cb = NativeJsCallbacks(
            dispatch = { it() },
            onReadyCallback = {},
            onTapCallback = { _, _ -> },
            onChapterBoundaryCallback = {},
            onPositionChangedCallback = { _, _, _, _ -> },
            onSelectionChangedCallback = { _, _, _, _ -> },
            onHighlightTapCallback = {},
            onImageTapCallback = {},
            onFootnoteTapCallback = { _, _, _, _, _ -> },
            onInternalLinkCallback = {},
            onBridgeBootedCallback = { bootedCount += 1 },
            onFirstPaintReadyCallback = { firstPaintCount += 1 },
            onSelectionStateCallback = { has, show, ax, _, _ ->
                events.add(Triple(has, show, ax))
            },
        )

        cb.onBridgeBooted()
        cb.onFirstPaintReady()
        cb.onSelectionState(true, false, 0.4, 0.5, 0.56)
        cb.onSelectionState(true, true, 0.45, 0.5, 0.56)

        assertEquals(1, bootedCount)
        assertEquals(1, firstPaintCount)
        assertEquals(2, events.size)
        assertEquals(Triple(true, false, 0.4f), events[0])
        assertEquals(Triple(true, true, 0.45f), events[1])
    }

    @Test
    fun pdfActiveSelectionHitTestDetectsInsideWithPaddingAndRejectsOutside() {
        val rects = listOf(
            PdfNormRect(0.20f, 0.30f, 0.50f, 0.34f),
            PdfNormRect(0.20f, 0.36f, 0.42f, 0.40f),
        )
        // Inside first line
        assertTrue(pdfActiveSelectionHitTest(350f, 320f, 1000f, 1000f, PdfCropInsets.Zero, rects))
        // Within padNorm (0.015) of line boundary
        assertTrue(pdfActiveSelectionHitTest(510f, 330f, 1000f, 1000f, PdfCropInsets.Zero, rects))
        // Far outside
        assertFalse(pdfActiveSelectionHitTest(800f, 320f, 1000f, 1000f, PdfCropInsets.Zero, rects))

        // Cropped viewport shifts rect normalized coordinates
        val crop = PdfCropInsets(top = 0.2f, bottom = 0.2f, left = 0.1f, right = 0.1f)
        // Raw x=0.35 -> cropped (0.35 - 0.1)/0.8 = 0.3125; raw y=0.32 -> (0.32 - 0.2)/0.6 = 0.20
        assertTrue(pdfActiveSelectionHitTest(312.5f, 200f, 1000f, 1000f, crop, rects))
        // Both cropped rect Y ranges end at (0.40 - 0.2)/0.6 = 0.3333 (+ 0.015 pad = 0.3483 < 0.45)
        assertFalse(pdfActiveSelectionHitTest(350f, 450f, 1000f, 1000f, crop, rects))
    }
}
