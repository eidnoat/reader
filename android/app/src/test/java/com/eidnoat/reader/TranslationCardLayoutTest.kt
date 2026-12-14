package com.eidnoat.reader

import com.eidnoat.reader.ui.reader.TranslationCardPlacement
import com.eidnoat.reader.ui.reader.computeTranslationCardLayout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class TranslationCardLayoutTest {
    @Test
    fun compactWidthForShortText() {
        val layout = computeTranslationCardLayout(
            viewportWidthDp = 412f,
            viewportHeightDp = 820f,
            anchorX = 0.5f,
            anchorTopY = 0.20f,
            anchorBottomY = 0.25f,
            measuredTextWidthDp = 48f,
        )

        assertEquals(240f, layout.cardWidthDp, 0.01f)
        assertEquals(86f, layout.startXDp, 0.01f)
        assertEquals(TranslationCardPlacement.BELOW, layout.placement)
        assertTrue(layout.maxBodyHeightDp > 72f)
        assertTrue(layout.maxBodyHeightDp <= 260f)
    }

    @Test
    fun mediumTextExpandsBetweenMinAndMaxWidth() {
        val layout = computeTranslationCardLayout(
            viewportWidthDp = 412f,
            viewportHeightDp = 820f,
            anchorX = 0.5f,
            anchorTopY = 0.20f,
            anchorBottomY = 0.25f,
            measuredTextWidthDp = 260f,
        )

        // ceil(260) + 28 + 12 = 300
        assertEquals(300f, layout.cardWidthDp, 0.01f)
        assertTrue(layout.cardWidthDp > 240f)
        assertTrue(layout.cardWidthDp < 380f)
        assertEquals(56f, layout.startXDp, 0.01f)
    }

    @Test
    fun longTextCapsWidthAndHeightWithinAvailableSpace() {
        val viewportH = 900f
        val layout = computeTranslationCardLayout(
            viewportWidthDp = 800f,
            viewportHeightDp = viewportH,
            anchorX = 0.98f,
            anchorTopY = 0.15f,
            anchorBottomY = 0.22f,
            measuredTextWidthDp = 620f,
        )

        assertEquals(380f, layout.cardWidthDp, 0.01f)
        assertEquals(404f, layout.startXDp, 0.01f)
        assertEquals(TranslationCardPlacement.BELOW, layout.placement)
        val availableH = viewportH - layout.topPadDp - layout.bottomPadDp
        assertTrue(layout.maxBodyHeightDp >= 44f)
        assertTrue(layout.maxBodyHeightDp <= 260f)
        assertTrue(74f + layout.maxBodyHeightDp <= availableH + 0.01f)
    }

    @Test
    fun tightSpaceNeverOverflowsAvailableHeight() {
        val viewportH = 400f
        // anchorTop = 140 (spaceAbove = 108 < 132); anchorBottom = 236 (spaceBelow = 400 - 16 - 252 = 132)
        val layout = computeTranslationCardLayout(
            viewportWidthDp = 390f,
            viewportHeightDp = viewportH,
            anchorX = 0.5f,
            anchorTopY = 0.35f,
            anchorBottomY = 0.59f,
            measuredTextWidthDp = 320f,
        )

        assertEquals(TranslationCardPlacement.BELOW, layout.placement)
        val availableH = viewportH - layout.topPadDp - layout.bottomPadDp
        assertEquals(132f, availableH, 0.5f)
        assertTrue(74f + layout.maxBodyHeightDp <= availableH + 0.01f)
        assertEquals(58f, layout.maxBodyHeightDp, 0.5f)
    }

    @Test
    fun selectsAboveAndFallbackPlacementWithinMargins() {
        val viewportH = 780f
        val aboveLayout = computeTranslationCardLayout(
            viewportWidthDp = 390f,
            viewportHeightDp = viewportH,
            anchorX = 0.02f,
            anchorTopY = 0.72f,
            anchorBottomY = 0.85f,
            measuredTextWidthDp = null,
        )

        assertEquals(TranslationCardPlacement.ABOVE, aboveLayout.placement)
        assertEquals(240f, aboveLayout.cardWidthDp, 0.01f)
        assertEquals(16f, aboveLayout.startXDp, 0.01f)
        val aboveAvailH = viewportH - aboveLayout.topPadDp - aboveLayout.bottomPadDp
        assertTrue(74f + aboveLayout.maxBodyHeightDp <= aboveAvailH + 0.01f)

        val fallbackLayout = computeTranslationCardLayout(
            viewportWidthDp = 390f,
            viewportHeightDp = viewportH,
            anchorX = 0.5f,
            anchorTopY = 0.08f,
            anchorBottomY = 0.90f,
            measuredTextWidthDp = 400f,
        )

        assertEquals(TranslationCardPlacement.FALLBACK, fallbackLayout.placement)
        assertEquals(16f, fallbackLayout.topPadDp, 0.01f)
        assertEquals(16f, fallbackLayout.bottomPadDp, 0.01f)
        assertEquals(358f, fallbackLayout.cardWidthDp, 0.01f)
        assertTrue(fallbackLayout.maxBodyHeightDp <= 260f)
    }
}
