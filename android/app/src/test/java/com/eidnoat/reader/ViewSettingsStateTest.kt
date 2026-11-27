package com.eidnoat.reader

import com.eidnoat.reader.ui.adaptive.DeviceLayoutClass
import com.eidnoat.reader.ui.reader.BUILTIN_THEME_PRESETS
import com.eidnoat.reader.ui.reader.CustomThemeItem
import com.eidnoat.reader.ui.reader.ViewSettingsState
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
    fun columnResolutionAdaptsToPhoneTabletAndFoldable() {
        val autoSettings = ViewSettingsState(columnMode = "auto")
        assertEquals(1, resolveEffectiveColumnCount(autoSettings, DeviceLayoutClass.PhoneCompact, 0))
        assertEquals(1, resolveEffectiveColumnCount(autoSettings, DeviceLayoutClass.TabletMedium, 0))
        assertEquals(2, resolveEffectiveColumnCount(autoSettings, DeviceLayoutClass.TabletExpanded, 0))
        assertEquals(2, resolveEffectiveColumnCount(autoSettings, DeviceLayoutClass.TabletMedium, 24))
        assertEquals(
            1,
            resolveEffectiveColumnCount(autoSettings.copy(writingMode = "vertical-rl"), DeviceLayoutClass.TabletExpanded, 0),
        )
    }
}
