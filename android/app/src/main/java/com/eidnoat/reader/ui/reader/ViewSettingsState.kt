package com.eidnoat.reader.ui.reader

import com.eidnoat.reader.ui.adaptive.DeviceLayoutClass
import com.eidnoat.reader.ui.adaptive.isTabletLike
import org.json.JSONArray
import org.json.JSONObject

data class CustomThemeItem(
    val id: String,
    val name: String,
    val backgroundHex: String,
    val textHex: String,
    val accentHex: String,
    val isDark: Boolean,
)

data class ResolvedPalette(
    val id: String,
    val name: String,
    val bgHex: String,
    val fgHex: String,
    val accentHex: String,
    val isDark: Boolean,
)

val BUILTIN_THEME_PRESETS = listOf(
    ResolvedPalette("white", "纯白", "#FFFFFF", "#1F1F1F", "#FF7F00", false),
    ResolvedPalette("sepia", "羊皮纸", "#F6EFE1", "#3A2E21", "#B55D19", false),
    ResolvedPalette("grass", "豆沙绿", "#DDEBD8", "#233322", "#3C7A47", false),
    ResolvedPalette("gray", "柔灰", "#E4E6E8", "#2B2F36", "#4A6FA5", false),
    ResolvedPalette("darkgray", "深灰夜间", "#1D1F21", "#D4D7DC", "#FFA74D", true),
    ResolvedPalette("oledblack", "OLED 纯黑", "#000000", "#C8CCD1", "#FFA74D", true),
)

data class ViewSettingsState(
    val fontFamily: String = "serif",
    val cjkFontFamily: String = "Noto Serif CJK",
    val customFontId: String? = null,
    val fontSizeSp: Float = 20f,
    val fontWeight: Int = 400,
    val lineHeight: Float = 1.55f,
    val paragraphSpacingEm: Float = 0.6f,
    val textIndentEm: Int = 2,
    val letterSpacingPx: Float = 0.2f,
    val textAlignment: String = "justify",
    val hyphenation: Boolean = true,
    val overrideBookFont: Boolean = true,
    val overrideBookLayout: Boolean = true,
    val overrideBookColor: Boolean = false,
    val chineseConversion: String = "none",
    val colorMode: String = "system",
    val themePreset: String = "sepia",
    val activeCustomThemeId: String? = null,
    val customThemes: List<CustomThemeItem> = emptyList(),
    val dimImagesInDark: Boolean = true,
    val invertTransparentImagesInDark: Boolean = false,
    val backgroundTextureId: String = "none",
    val backgroundTextureOpacity: Float = 0.35f,
    val marginTopDp: Int = 28,
    val marginBottomDp: Int = 24,
    val marginLeftDp: Int = 18,
    val marginRightDp: Int = 18,
    val readingFlow: String = "paginated",
    val pageTurnAnimation: String = "push",
    val columnMode: String = "single",
    val columnGapDp: Int = 24,
    val maxLineWidthDp: Int = 680,
    val writingMode: String = "auto",
    val showHeader: Boolean = true,
    val showFooter: Boolean = true,
    val progressDisplayStyle: String = "percentage",
    val showClock: Boolean = true,
    val showBattery: Boolean = true,
    val headerFooterFontSizeSp: Float = 12f,
    val tapZoneMode: String = "threezone",
    val volumeKeysToFlip: Boolean = false,
    val leftEdgeBrightnessGesture: Boolean = true,
    val keepScreenOn: Boolean = false,
    val orientationLock: String = "auto",
) {
    fun toJson(): String {
        val customArr = JSONArray()
        customThemes.forEach { t ->
            customArr.put(
                JSONObject().apply {
                    put("id", t.id)
                    put("name", t.name)
                    put("backgroundHex", t.backgroundHex)
                    put("textHex", t.textHex)
                    put("accentHex", t.accentHex)
                    put("isDark", t.isDark)
                },
            )
        }
        return JSONObject().apply {
            put("fontFamily", fontFamily)
            put("cjkFontFamily", cjkFontFamily)
            if (customFontId != null) put("customFontId", customFontId) else put("customFontId", JSONObject.NULL)
            put("fontSizeSp", fontSizeSp.toDouble())
            put("fontWeight", fontWeight)
            put("lineHeight", lineHeight.toDouble())
            put("paragraphSpacingEm", paragraphSpacingEm.toDouble())
            put("textIndentEm", textIndentEm)
            put("letterSpacingPx", letterSpacingPx.toDouble())
            put("textAlignment", textAlignment)
            put("hyphenation", hyphenation)
            put("overrideBookFont", overrideBookFont)
            put("overrideBookLayout", overrideBookLayout)
            put("overrideBookColor", overrideBookColor)
            put("chineseConversion", chineseConversion)
            put("colorMode", colorMode)
            put("themePreset", themePreset)
            if (activeCustomThemeId != null) put("activeCustomThemeId", activeCustomThemeId) else put("activeCustomThemeId", JSONObject.NULL)
            put("customThemes", customArr)
            put("dimImagesInDark", dimImagesInDark)
            put("invertTransparentImagesInDark", invertTransparentImagesInDark)
            put("backgroundTextureId", backgroundTextureId)
            put("backgroundTextureOpacity", backgroundTextureOpacity.toDouble())
            put("marginTopDp", marginTopDp)
            put("marginBottomDp", marginBottomDp)
            put("marginLeftDp", marginLeftDp)
            put("marginRightDp", marginRightDp)
            put("readingFlow", readingFlow)
            put("pageTurnAnimation", pageTurnAnimation)
            put("columnMode", columnMode)
            put("columnGapDp", columnGapDp)
            put("maxLineWidthDp", maxLineWidthDp)
            put("writingMode", writingMode)
            put("showHeader", showHeader)
            put("showFooter", showFooter)
            put("progressDisplayStyle", progressDisplayStyle)
            put("showClock", showClock)
            put("showBattery", showBattery)
            put("headerFooterFontSizeSp", headerFooterFontSizeSp.toDouble())
            put("tapZoneMode", tapZoneMode)
            put("volumeKeysToFlip", volumeKeysToFlip)
            put("leftEdgeBrightnessGesture", leftEdgeBrightnessGesture)
            put("keepScreenOn", keepScreenOn)
            put("orientationLock", orientationLock)
        }.toString()
    }

    companion object {
        fun defaultForTablet(): ViewSettingsState = ViewSettingsState(
            fontSizeSp = 21f,
            marginTopDp = 36,
            marginBottomDp = 32,
            marginLeftDp = 32,
            marginRightDp = 32,
            columnMode = "auto",
            columnGapDp = 44,
            maxLineWidthDp = 760,
        )

        fun fromJson(raw: String): ViewSettingsState {
            val o = JSONObject(raw)
            val customArr = o.optJSONArray("customThemes") ?: JSONArray()
            val themes = buildList {
                for (i in 0 until customArr.length()) {
                    val item = customArr.optJSONObject(i) ?: continue
                    add(
                        CustomThemeItem(
                            id = item.optString("id"),
                            name = item.optString("name"),
                            backgroundHex = item.optString("backgroundHex", "#FFFFFF"),
                            textHex = item.optString("textHex", "#222222"),
                            accentHex = item.optString("accentHex", "#FF7F00"),
                            isDark = item.optBoolean("isDark", false),
                        ),
                    )
                }
            }
            return ViewSettingsState(
                fontFamily = o.optString("fontFamily", "serif"),
                cjkFontFamily = o.optString("cjkFontFamily", "Noto Serif CJK"),
                customFontId = o.optString("customFontId").takeIf { !o.isNull("customFontId") && it.isNotEmpty() },
                fontSizeSp = o.optDouble("fontSizeSp", 20.0).toFloat(),
                fontWeight = o.optInt("fontWeight", 400),
                lineHeight = o.optDouble("lineHeight", 1.55).toFloat(),
                paragraphSpacingEm = o.optDouble("paragraphSpacingEm", 0.6).toFloat(),
                textIndentEm = o.optInt("textIndentEm", 2),
                letterSpacingPx = o.optDouble("letterSpacingPx", 0.2).toFloat(),
                textAlignment = o.optString("textAlignment", "justify"),
                hyphenation = o.optBoolean("hyphenation", true),
                overrideBookFont = o.optBoolean("overrideBookFont", true),
                overrideBookLayout = o.optBoolean("overrideBookLayout", true),
                overrideBookColor = o.optBoolean("overrideBookColor", false),
                chineseConversion = o.optString("chineseConversion", "none"),
                colorMode = o.optString("colorMode", "system"),
                themePreset = o.optString("themePreset", "sepia"),
                activeCustomThemeId = o.optString("activeCustomThemeId").takeIf { !o.isNull("activeCustomThemeId") && it.isNotEmpty() },
                customThemes = themes,
                dimImagesInDark = o.optBoolean("dimImagesInDark", true),
                invertTransparentImagesInDark = o.optBoolean("invertTransparentImagesInDark", false),
                backgroundTextureId = o.optString("backgroundTextureId", "none"),
                backgroundTextureOpacity = o.optDouble("backgroundTextureOpacity", 0.35).toFloat(),
                marginTopDp = o.optInt("marginTopDp", 28),
                marginBottomDp = o.optInt("marginBottomDp", 24),
                marginLeftDp = o.optInt("marginLeftDp", 18),
                marginRightDp = o.optInt("marginRightDp", 18),
                readingFlow = o.optString("readingFlow", "paginated"),
                pageTurnAnimation = o.optString("pageTurnAnimation", "push"),
                columnMode = o.optString("columnMode", "single"),
                columnGapDp = o.optInt("columnGapDp", 24),
                maxLineWidthDp = o.optInt("maxLineWidthDp", 680),
                writingMode = o.optString("writingMode", "auto"),
                showHeader = o.optBoolean("showHeader", true),
                showFooter = o.optBoolean("showFooter", true),
                progressDisplayStyle = o.optString("progressDisplayStyle", "percentage"),
                showClock = o.optBoolean("showClock", true),
                showBattery = o.optBoolean("showBattery", true),
                headerFooterFontSizeSp = o.optDouble("headerFooterFontSizeSp", 12.0).toFloat(),
                tapZoneMode = o.optString("tapZoneMode", "threezone"),
                volumeKeysToFlip = o.optBoolean("volumeKeysToFlip", false),
                leftEdgeBrightnessGesture = o.optBoolean("leftEdgeBrightnessGesture", true),
                keepScreenOn = o.optBoolean("keepScreenOn", false),
                orientationLock = o.optString("orientationLock", "auto"),
            )
        }
    }
}

fun resolveReaderPalette(settings: ViewSettingsState, isSystemDark: Boolean): ResolvedPalette {
    val forceDark = when (settings.colorMode) {
        "oled" -> return BUILTIN_THEME_PRESETS.last()
        "dark" -> true
        "light" -> false
        else -> isSystemDark
    }

    if (settings.themePreset == "custom" && settings.activeCustomThemeId != null) {
        settings.customThemes.firstOrNull { it.id == settings.activeCustomThemeId }?.let { c ->
            if (!forceDark || c.isDark) {
                return ResolvedPalette(c.id, c.name, c.backgroundHex, c.textHex, c.accentHex, c.isDark)
            }
        }
    }

    val chosen = BUILTIN_THEME_PRESETS.firstOrNull { it.id == settings.themePreset }
        ?: BUILTIN_THEME_PRESETS[1]

    return when {
        forceDark && !chosen.isDark -> BUILTIN_THEME_PRESETS.first { it.id == "darkgray" }
        !forceDark && settings.colorMode == "light" && chosen.isDark -> BUILTIN_THEME_PRESETS[1]
        else -> chosen
    }
}

fun resolveEffectiveColumnCount(
    settings: ViewSettingsState,
    layoutClass: DeviceLayoutClass,
    hingeGapDp: Int,
): Int {
    if (settings.readingFlow != "paginated" || settings.writingMode == "vertical-rl") return 1
    return when (settings.columnMode) {
        "single" -> 1
        "double" -> if (layoutClass.isTabletLike() || hingeGapDp > 0) 2 else 1
        else -> if (layoutClass == DeviceLayoutClass.TabletExpanded || hingeGapDp > 0) 2 else 1
    }
}
