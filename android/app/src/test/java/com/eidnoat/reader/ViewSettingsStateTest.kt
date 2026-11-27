package com.eidnoat.reader

import com.eidnoat.reader.ui.adaptive.DeviceLayoutClass
import com.eidnoat.reader.ui.reader.BUILTIN_THEME_PRESETS
import com.eidnoat.reader.ui.reader.CustomThemeItem
import com.eidnoat.reader.ui.reader.TocRef
import com.eidnoat.reader.ui.reader.ViewSettingsState
import com.eidnoat.reader.ui.reader.findCurrentTocIndex
import com.eidnoat.reader.ui.reader.resolveEffectiveColumnCount
import com.eidnoat.reader.ui.reader.resolveReaderPalette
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
    fun paletteResolvesSixPresetsAndSystemDarkAndOled() {
        assertEquals(6, BUILTIN_THEME_PRESETS.size)

        val sepiaLight = resolveReaderPalette(
            ViewSettingsState(colorMode = "system", themePreset = "sepia"),
            isSystemDark = false,
        )
        assertFalse(sepiaLight.isDark)
        assertEquals("#F6EFE1", sepiaLight.bgHex)

        val sepiaAutoDark = resolveReaderPalette(
            ViewSettingsState(colorMode = "system", themePreset = "sepia"),
            isSystemDark = true,
        )
        assertTrue(sepiaAutoDark.isDark)
        assertEquals("darkgray", sepiaAutoDark.id)

        val oled = resolveReaderPalette(
            ViewSettingsState(colorMode = "oled", themePreset = "white"),
            isSystemDark = false,
        )
        assertEquals("#000000", oled.bgHex)
        assertTrue(oled.isDark)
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
}
