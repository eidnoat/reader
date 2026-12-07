package com.eidnoat.reader

import com.eidnoat.reader.ui.reader.PdfCropInsets
import com.eidnoat.reader.ui.reader.PdfNormRect
import com.eidnoat.reader.ui.reader.PdfRenderedHighlight
import com.eidnoat.reader.ui.reader.PdfSpread
import com.eidnoat.reader.ui.reader.buildChapterUrl
import com.eidnoat.reader.ui.reader.computeCrossChapterDragTranslation
import com.eidnoat.reader.ui.reader.computePageTurnDurationMs
import com.eidnoat.reader.ui.reader.computePdfSelectionViewportAnchor
import com.eidnoat.reader.ui.reader.expandSelfClosingXhtmlTags
import com.eidnoat.reader.ui.reader.mapCroppedViewPointToPdfNorm
import com.eidnoat.reader.ui.reader.mapPdfRectToCroppedView
import com.eidnoat.reader.ui.reader.parseNoteCharRange
import com.eidnoat.reader.ui.reader.patchBridgeConfigChapterFlags
import com.eidnoat.reader.ui.reader.pdfHighlightHitTest
import com.eidnoat.reader.ui.reader.resolvePdfSpreadPageChange
import com.eidnoat.reader.ui.reader.shouldCommitHorizontalPageTurn
import com.eidnoat.reader.ui.reader.shouldScheduleProgressSave
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ReflowPagerHelpersTest {
    @Test
    fun commitLogicMatchesIntraChapterThresholds() {
        // Distance > 22% of width commits even with zero velocity
        assertTrue(
            shouldCommitHorizontalPageTurn(
                dir = 1,
                totalDxDp = -90f,
                velocityDpPerMs = 0f,
                widthDp = 360f,
                durationMs = 450L,
            ),
        )
        // Small drag with low velocity cancels
        assertFalse(
            shouldCommitHorizontalPageTurn(
                dir = 1,
                totalDxDp = -40f,
                velocityDpPerMs = -0.1f,
                widthDp = 360f,
                durationMs = 450L,
            ),
        )
        // Fast flick commits even with modest distance (> 16dp, vel > 0.35 dp/ms)
        assertTrue(
            shouldCommitHorizontalPageTurn(
                dir = 1,
                totalDxDp = -24f,
                velocityDpPerMs = -0.5f,
                widthDp = 360f,
                durationMs = 80L,
            ),
        )
        // Reversing velocity cancels even after large drag
        assertFalse(
            shouldCommitHorizontalPageTurn(
                dir = 1,
                totalDxDp = -120f,
                velocityDpPerMs = 0.4f,
                widthDp = 360f,
                durationMs = 200L,
            ),
        )
        // Backward drag (dir = -1) commits with positive dx & positive velocity
        assertTrue(
            shouldCommitHorizontalPageTurn(
                dir = -1,
                totalDxDp = 35f,
                velocityDpPerMs = 0.1f,
                widthDp = 360f,
                durationMs = 180L,
            ),
        )
    }

    @Test
    fun durationMatchesBridgeTimingForPhoneAndTablet() {
        assertEquals(210L, computePageTurnDurationMs(widthDp = 390f, remainingFraction = 1f, isTap = true))
        assertEquals(250L, computePageTurnDurationMs(widthDp = 820f, remainingFraction = 1f, isTap = true))
        assertEquals(110L, computePageTurnDurationMs(widthDp = 390f, remainingFraction = 0.5f, isTap = false))
        assertEquals(100L, computePageTurnDurationMs(widthDp = 390f, remainingFraction = 0.05f, isTap = false))
        assertEquals(240L, computePageTurnDurationMs(widthDp = 820f, remainingFraction = 1f, isTap = false))
    }

    @Test
    fun dragTranslationClampsToViewportOrAppliesEdgeDamping() {
        // Crossable next chapter tracks 1:1 clamped to [-width, 0]
        assertEquals(-400f, computeCrossChapterDragTranslation(-400f, 1080f, 3f, canCrossPrev = true, canCrossNext = true), 1e-3f)
        assertEquals(-1080f, computeCrossChapterDragTranslation(-1400f, 1080f, 3f, canCrossPrev = true, canCrossNext = true), 1e-3f)
        // Non-crossable next edge applies soft rubber-band damping (< 64dp)
        val dampedNext = computeCrossChapterDragTranslation(-900f, 1080f, 3f, canCrossPrev = true, canCrossNext = false)
        assertTrue(dampedNext < 0f && dampedNext > -64f * 3f)
        // Non-crossable prev edge applies soft rubber-band damping (< 64dp)
        val dampedPrev = computeCrossChapterDragTranslation(900f, 1080f, 3f, canCrossPrev = false, canCrossNext = true)
        assertTrue(dampedPrev > 0f && dampedPrev < 64f * 3f)
    }

    @Test
    fun patchesBridgeConfigChapterFlagsWithoutCorruptingOtherFields() {
        val base = """{"isTxt":true,"hasPrevChapter":false,"hasNextChapter":true,"fontSizeSp":20}"""
        val patched = patchBridgeConfigChapterFlags(base, hasPrev = true, hasNext = false)
        assertEquals(
            """{"isTxt":true,"hasPrevChapter":true,"hasNextChapter":false,"fontSizeSp":20}""",
            patched,
        )

        val missing = """{"isTxt":false}"""
        val inserted = patchBridgeConfigChapterFlags(missing, hasPrev = false, hasNext = true)
        assertEquals("""{"isTxt":false,"hasPrevChapter":false,"hasNextChapter":true}""", inserted)
    }

    @Test
    fun buildsTxtAndEpubChapterUrlsWithinBoundsOnly() {
        assertEquals(
            "https://reader.local/book/b1/txt/2.html?rev=3&conv=t2s",
            buildChapterUrl("b1", "TXT", 2, emptyList(), totalSections = 5, chineseConversion = "t2s", contentRevision = 3),
        )
        assertNull(
            buildChapterUrl("b1", "TXT", -1, emptyList(), totalSections = 5, chineseConversion = "none", contentRevision = 0),
        )
        assertNull(
            buildChapterUrl("b1", "TXT", 5, emptyList(), totalSections = 5, chineseConversion = "none", contentRevision = 0),
        )

        val spine = listOf("Text/ch1.xhtml", "Text/ch2.xhtml")
        assertEquals(
            "https://reader.local/book/b2/epub/Text/ch2.xhtml?reader_frame=1&sec=1&rev=0&conv=none",
            buildChapterUrl(
                bookId = "b2",
                format = "EPUB",
                sectionIndex = 1,
                epubSpine = spine,
                totalSections = spine.size,
                chineseConversion = "none",
                contentRevision = 0,
                encodeEpubPath = { it },
            ),
        )
        assertNull(
            buildChapterUrl(
                bookId = "b2",
                format = "EPUB",
                sectionIndex = 2,
                epubSpine = spine,
                totalSections = spine.size,
                chineseConversion = "none",
                contentRevision = 0,
                encodeEpubPath = { it },
            ),
        )
    }

    @Test
    fun expandSelfClosingXhtmlTagsExpandsNonVoidAndPreservesVoidAndSvg() {
        val input = """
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
        """.trimIndent()
        val expanded = expandSelfClosingXhtmlTags(input)
        assertTrue(expanded.contains("<title></title>"))
        assertTrue(expanded.contains("""<script src="../../js/kobo.js" type="text/javascript"></script>"""))
        assertTrue(expanded.contains("""<div class="spacer"></div>"""))
        assertTrue(expanded.contains("""<meta charset="UTF-8"/>"""))
        assertTrue(expanded.contains("""<link href="../Styles/Titlepage.css" rel="stylesheet"/>"""))
        assertTrue(expanded.contains("<br/>"))
        assertTrue(expanded.contains("""<image xlink:href="../Images/Cover.jpg"/>"""))
        assertTrue(expanded.contains("""const s = "<div/>";"""))
    }

    @Test
    fun pdfSelectionCoordinateMappingAnchorAndHighlightHitTest() {
        assertEquals(12 to 34, parseNoteCharRange("range:12:34"))
        assertNull(parseNoteCharRange("range:34:12"))
        assertNull(parseNoteCharRange("page:3"))

        val crop = PdfCropInsets(top = 0.1f, bottom = 0.1f, left = 0.1f, right = 0.1f)
        val (nx, ny) = mapCroppedViewPointToPdfNorm(200f, 400f, 400f, 800f, crop)
        assertEquals(0.5f, nx, 0.001f)
        assertEquals(0.5f, ny, 0.001f)

        val rawRect = PdfNormRect(0.1f, 0.1f, 0.5f, 0.5f)
        val croppedRect = mapPdfRectToCroppedView(rawRect, crop)!!
        assertEquals(0.0f, croppedRect.left, 0.001f)
        assertEquals(0.0f, croppedRect.top, 0.001f)
        assertEquals(0.5f, croppedRect.right, 0.001f)
        assertEquals(0.5f, croppedRect.bottom, 0.001f)

        assertNull(mapPdfRectToCroppedView(PdfNormRect(0.01f, 0.2f, 0.08f, 0.3f), crop))

        val (anchorX, topY, bottomY) = computePdfSelectionViewportAnchor(
            rects = listOf(rawRect),
            crop = crop,
            pageLeft = 100f,
            pageTop = 100f,
            pageW = 400f,
            pageH = 800f,
            viewportLeft = 0f,
            viewportTop = 0f,
            viewportW = 800f,
            viewportH = 1000f,
        )
        assertEquals(200f / 800f, anchorX, 0.001f)
        assertEquals(100f / 1000f, topY, 0.001f)
        assertEquals(500f / 1000f, bottomY, 0.001f)

        val highlights = listOf(
            PdfRenderedHighlight("n1", "yellow", "highlight", listOf(rawRect)),
            PdfRenderedHighlight("n2", "blue", "underline", listOf(PdfNormRect(0.3f, 0.2f, 0.5f, 0.3f))),
        )
        assertEquals("n1", pdfHighlightHitTest(40f, 40f, 400f, 800f, crop, highlights))
        assertEquals("n2", pdfHighlightHitTest(150f, 150f, 400f, 800f, crop, highlights))
        assertNull(pdfHighlightHitTest(350f, 700f, 400f, 800f, crop, highlights))
    }

    @Test
    fun resolvePdfSpreadPageChangeIgnoresMatchingLeftOrRightPage() {
        assertNull(resolvePdfSpreadPageChange(null, currentPage = 0))
        assertNull(resolvePdfSpreadPageChange(PdfSpread(leftPage = 0, rightPage = null), currentPage = 0))
        assertNull(resolvePdfSpreadPageChange(PdfSpread(leftPage = 1, rightPage = 2), currentPage = 1))
        assertNull(resolvePdfSpreadPageChange(PdfSpread(leftPage = 1, rightPage = 2), currentPage = 2))
        assertEquals(3, resolvePdfSpreadPageChange(PdfSpread(leftPage = 3, rightPage = 4), currentPage = 1))
    }

    @Test
    fun shouldScheduleProgressSaveRequiresUserNavigation() {
        assertFalse(shouldScheduleProgressSave(userNavigatedSinceOpen = false))
        assertTrue(shouldScheduleProgressSave(userNavigatedSinceOpen = true))
    }
}
