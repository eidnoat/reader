package com.eidnoat.reader.ui.reader

import com.eidnoat.reader.ui.adaptive.DeviceLayoutClass
import com.eidnoat.reader.ui.adaptive.isTabletLike
import kotlin.math.round
import kotlin.math.roundToInt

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
    ResolvedPalette("white", "纯白", "#FFFFFF", "#1F1F1F", "#1A1A1A", false),
    ResolvedPalette("sepia", "羊皮纸", "#F6EFE1", "#3A2E21", "#2E241A", false),
    ResolvedPalette("grass", "豆沙绿", "#DDEBD8", "#233322", "#1B2A1A", false),
    ResolvedPalette("gray", "柔灰", "#E4E6E8", "#2B2F36", "#1F2329", false),
    ResolvedPalette("darkgray", "深灰夜间", "#1D1F21", "#D4D7DC", "#F0F2F5", true),
    ResolvedPalette("oledblack", "OLED 纯黑", "#000000", "#C8CCD1", "#EAECEF", true),
)

data class ViewSettingsState(
    val fontFamily: String = "lxgw-wenkai",
    val cjkFontFamily: String = "Noto Serif CJK",
    val customFontId: String? = null,
    val fontSizeSp: Float = 24f,
    val fontWeight: Int = 500,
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
    val themePreset: String = "white",
    val activeCustomThemeId: String? = null,
    val lightThemePreset: String = "white",
    val lightCustomThemeId: String? = null,
    val darkThemePreset: String = "darkgray",
    val darkCustomThemeId: String? = null,
    val customThemes: List<CustomThemeItem> = emptyList(),
    val dimImagesInDark: Boolean = true,
    val invertTransparentImagesInDark: Boolean = false,
    val backgroundTextureId: String = "none",
    val backgroundTextureOpacity: Float = 0.35f,
    val marginTopDp: Int = 12,
    val marginBottomDp: Int = 12,
    val marginLeftDp: Int = 18,
    val marginRightDp: Int = 18,
    val readingFlow: String = "paginated",
    val pageTurnAnimation: String = "push",
    val columnMode: String = "single",
    val columnGapDp: Int = 24,
    val writingMode: String = "auto",
    val showHeader: Boolean = true,
    val showFooter: Boolean = true,
    val progressDisplayStyle: String = "percentage",
    val showClock: Boolean = true,
    val showBattery: Boolean = true,
    val headerFooterFontSizeSp: Float = 12f,
    val tapZoneMode: String = "threezone",
    val volumeKeysToFlip: Boolean = false,
    val keepScreenOn: Boolean = false,
    val orientationLock: String = "auto",
) {
    fun toJson(): String {
        val sb = StringBuilder(1024)
        sb.append('{')
        appendField(sb, "fontFamily", fontFamily, first = true)
        appendField(sb, "cjkFontFamily", cjkFontFamily)
        appendNullableStringField(sb, "customFontId", customFontId)
        appendNumberField(sb, "fontSizeSp", fontSizeSp)
        appendNumberField(sb, "fontWeight", fontWeight)
        appendNumberField(sb, "lineHeight", lineHeight)
        appendNumberField(sb, "paragraphSpacingEm", paragraphSpacingEm)
        appendNumberField(sb, "textIndentEm", textIndentEm)
        appendNumberField(sb, "letterSpacingPx", letterSpacingPx)
        appendField(sb, "textAlignment", textAlignment)
        appendBoolField(sb, "hyphenation", hyphenation)
        appendBoolField(sb, "overrideBookFont", overrideBookFont)
        appendBoolField(sb, "overrideBookLayout", overrideBookLayout)
        appendBoolField(sb, "overrideBookColor", overrideBookColor)
        appendField(sb, "chineseConversion", chineseConversion)
        appendField(sb, "colorMode", colorMode)
        appendField(sb, "themePreset", themePreset)
        appendNullableStringField(sb, "activeCustomThemeId", activeCustomThemeId)
        appendField(sb, "lightThemePreset", lightThemePreset)
        appendNullableStringField(sb, "lightCustomThemeId", lightCustomThemeId)
        appendField(sb, "darkThemePreset", darkThemePreset)
        appendNullableStringField(sb, "darkCustomThemeId", darkCustomThemeId)
        sb.append(",\"customThemes\":[")
        customThemes.forEachIndexed { index, t ->
            if (index > 0) sb.append(',')
            sb.append('{')
            appendField(sb, "id", t.id, first = true)
            appendField(sb, "name", t.name)
            appendField(sb, "backgroundHex", t.backgroundHex)
            appendField(sb, "textHex", t.textHex)
            appendField(sb, "accentHex", t.accentHex)
            appendBoolField(sb, "isDark", t.isDark)
            sb.append('}')
        }
        sb.append(']')
        appendBoolField(sb, "dimImagesInDark", dimImagesInDark)
        appendBoolField(sb, "invertTransparentImagesInDark", invertTransparentImagesInDark)
        appendField(sb, "backgroundTextureId", backgroundTextureId)
        appendNumberField(sb, "backgroundTextureOpacity", backgroundTextureOpacity)
        appendNumberField(sb, "marginTopDp", marginTopDp)
        appendNumberField(sb, "marginBottomDp", marginBottomDp)
        appendNumberField(sb, "marginLeftDp", marginLeftDp)
        appendNumberField(sb, "marginRightDp", marginRightDp)
        appendField(sb, "readingFlow", readingFlow)
        appendField(sb, "pageTurnAnimation", pageTurnAnimation)
        appendField(sb, "columnMode", columnMode)
        appendNumberField(sb, "columnGapDp", columnGapDp)
        appendField(sb, "writingMode", writingMode)
        appendBoolField(sb, "showHeader", showHeader)
        appendBoolField(sb, "showFooter", showFooter)
        appendField(sb, "progressDisplayStyle", progressDisplayStyle)
        appendBoolField(sb, "showClock", showClock)
        appendBoolField(sb, "showBattery", showBattery)
        appendNumberField(sb, "headerFooterFontSizeSp", headerFooterFontSizeSp)
        appendField(sb, "tapZoneMode", tapZoneMode)
        appendBoolField(sb, "volumeKeysToFlip", volumeKeysToFlip)
        appendBoolField(sb, "keepScreenOn", keepScreenOn)
        appendField(sb, "orientationLock", orientationLock)
        sb.append('}')
        return sb.toString()
    }

    companion object {
        fun defaultForTablet(): ViewSettingsState = ViewSettingsState(
            fontSizeSp = 24f,
            marginTopDp = 16,
            marginBottomDp = 16,
            marginLeftDp = 28,
            marginRightDp = 28,
            columnMode = "auto",
            columnGapDp = 44,
        )

        fun fromJson(raw: String): ViewSettingsState {
            val map = MiniJsonParser(raw).parseObject()
            val themesRaw = (map["customThemes"] as? List<*>) ?: emptyList<Any?>()
            val themes = themesRaw.mapNotNull { entry ->
                val item = entry as? Map<*, *> ?: return@mapNotNull null
                CustomThemeItem(
                    id = item["id"] as? String ?: "",
                    name = item["name"] as? String ?: "",
                    backgroundHex = item["backgroundHex"] as? String ?: "#FFFFFF",
                    textHex = item["textHex"] as? String ?: "#222222",
                    accentHex = item["accentHex"] as? String ?: "#1A1A1A",
                    isDark = item["isDark"] as? Boolean ?: false,
                )
            }
            val rawColorMode = map.str("colorMode", "system")
            val normalizedColorMode = when (rawColorMode) {
                "oled" -> "dark"
                "light", "dark", "system" -> rawColorMode
                else -> "system"
            }
            val legacyThemePreset = map.str("themePreset", "white")
            val legacyActiveCustomId = map.optStr("activeCustomThemeId")
            val decodedLightPreset = map.optStr("lightThemePreset")
            val decodedLightCustomId = map.optStr("lightCustomThemeId")
            val decodedDarkPreset = map.optStr("darkThemePreset")
            val decodedDarkCustomId = map.optStr("darkCustomThemeId")

            val (resolvedLightPreset, resolvedLightCustomId) = when {
                decodedLightPreset != null -> decodedLightPreset to decodedLightCustomId
                legacyThemePreset == "custom" && legacyActiveCustomId != null &&
                    themes.any { it.id == legacyActiveCustomId && !it.isDark } ->
                    "custom" to legacyActiveCustomId
                BUILTIN_THEME_PRESETS.any { it.id == legacyThemePreset && !it.isDark } ->
                    legacyThemePreset to null
                else -> "white" to null
            }

            val (resolvedDarkPreset, resolvedDarkCustomId) = when {
                decodedDarkPreset != null -> decodedDarkPreset to decodedDarkCustomId
                legacyThemePreset == "custom" && legacyActiveCustomId != null &&
                    themes.any { it.id == legacyActiveCustomId && it.isDark } ->
                    "custom" to legacyActiveCustomId
                BUILTIN_THEME_PRESETS.any { it.id == legacyThemePreset && it.isDark } ->
                    legacyThemePreset to null
                rawColorMode == "oled" -> "oledblack" to null
                else -> "darkgray" to null
            }

            return ViewSettingsState(
                fontFamily = map.str("fontFamily", "lxgw-wenkai"),
                cjkFontFamily = map.str("cjkFontFamily", "Noto Serif CJK"),
                customFontId = map.optStr("customFontId"),
                fontSizeSp = map.flt("fontSizeSp", 24f),
                fontWeight = map.int("fontWeight", 500),
                lineHeight = map.flt("lineHeight", 1.55f),
                paragraphSpacingEm = map.flt("paragraphSpacingEm", 0.6f),
                textIndentEm = map.int("textIndentEm", 2),
                letterSpacingPx = map.flt("letterSpacingPx", 0.2f),
                textAlignment = map.str("textAlignment", "justify"),
                hyphenation = map.bool("hyphenation", true),
                // No longer user-adjustable, so any value persisted by an older build
                // is ignored rather than left to govern rendering with no UI to undo it.
                overrideBookFont = true,
                overrideBookLayout = true,
                overrideBookColor = false,
                chineseConversion = map.str("chineseConversion", "none"),
                colorMode = normalizedColorMode,
                themePreset = legacyThemePreset,
                activeCustomThemeId = legacyActiveCustomId,
                lightThemePreset = resolvedLightPreset,
                lightCustomThemeId = resolvedLightCustomId,
                darkThemePreset = resolvedDarkPreset,
                darkCustomThemeId = resolvedDarkCustomId,
                customThemes = themes,
                dimImagesInDark = true,
                invertTransparentImagesInDark = false,
                backgroundTextureId = map.str("backgroundTextureId", "none"),
                backgroundTextureOpacity = map.flt("backgroundTextureOpacity", 0.35f),
                marginTopDp = map.int("marginTopDp", 12),
                marginBottomDp = map.int("marginBottomDp", 12),
                marginLeftDp = map.int("marginLeftDp", 18),
                marginRightDp = map.int("marginRightDp", 18),
                readingFlow = "paginated",
                pageTurnAnimation = map.str("pageTurnAnimation", "push"),
                columnMode = map.str("columnMode", "single"),
                columnGapDp = map.int("columnGapDp", 24),
                writingMode = map.str("writingMode", "auto"),
                showHeader = map.bool("showHeader", true),
                showFooter = map.bool("showFooter", true),
                progressDisplayStyle = map.str("progressDisplayStyle", "percentage"),
                showClock = map.bool("showClock", true),
                showBattery = map.bool("showBattery", true),
                headerFooterFontSizeSp = map.flt("headerFooterFontSizeSp", 12f),
                tapZoneMode = map.str("tapZoneMode", "threezone"),
                volumeKeysToFlip = map.bool("volumeKeysToFlip", false),
                keepScreenOn = map.bool("keepScreenOn", false),
                orientationLock = map.str("orientationLock", "auto"),
            )
        }
    }
}

fun resolveReaderPalette(settings: ViewSettingsState, isSystemDark: Boolean): ResolvedPalette {
    val useDark = when (settings.colorMode) {
        "dark", "oled" -> true
        "light" -> false
        else -> isSystemDark
    }

    if (useDark) {
        if (settings.darkThemePreset == "custom" && settings.darkCustomThemeId != null) {
            settings.customThemes.firstOrNull { it.id == settings.darkCustomThemeId && it.isDark }?.let { c ->
                return ResolvedPalette(c.id, c.name, c.backgroundHex, c.textHex, c.accentHex, true)
            }
        }
        return BUILTIN_THEME_PRESETS.firstOrNull { it.id == settings.darkThemePreset && it.isDark }
            ?: BUILTIN_THEME_PRESETS.first { it.id == "darkgray" }
    } else {
        if (settings.lightThemePreset == "custom" && settings.lightCustomThemeId != null) {
            settings.customThemes.firstOrNull { it.id == settings.lightCustomThemeId && !it.isDark }?.let { c ->
                return ResolvedPalette(c.id, c.name, c.backgroundHex, c.textHex, c.accentHex, false)
            }
        }
        return BUILTIN_THEME_PRESETS.firstOrNull { it.id == settings.lightThemePreset && !it.isDark }
            ?: BUILTIN_THEME_PRESETS.first { it.id == "white" }
    }
}

data class TocRef(
    val index: Int,
    val href: String,
    val page: Int?,
)

fun epubHrefMatches(a: String, b: String): Boolean {
    val cleanA = a.substringBefore('#').trimStart('/')
    val cleanB = b.substringBefore('#').trimStart('/')
    if (cleanA.isEmpty() || cleanB.isEmpty()) return false
    return cleanA == cleanB || cleanA.endsWith("/$cleanB") || cleanB.endsWith("/$cleanA")
}

fun findSearchMatchRanges(text: String, query: String): List<IntRange> {
    val q = query.trim()
    if (text.isEmpty() || q.isEmpty()) return emptyList()
    val ranges = mutableListOf<IntRange>()
    var fromIndex = 0
    while (fromIndex <= text.length - q.length) {
        val found = text.indexOf(q, startIndex = fromIndex, ignoreCase = true)
        if (found < 0) break
        val endExclusive = found + q.length
        ranges.add(found until endExclusive)
        fromIndex = endExclusive.coerceAtLeast(found + 1)
    }
    return ranges
}

fun findCurrentTocIndex(
    format: String,
    sectionIndex: Int,
    pdfPageIndex: Int,
    epubSpine: List<String>,
    toc: List<TocRef>,
): Int {
    if (toc.isEmpty()) return -1
    if (format.equals("PDF", ignoreCase = true)) {
        var best = -1
        var bestPage = -1
        for (i in toc.indices) {
            val p = toc[i].page ?: continue
            if (p <= pdfPageIndex && p >= bestPage) {
                best = i
                bestPage = p
            }
        }
        return best
    }
    if (format.equals("EPUB", ignoreCase = true)) {
        val activeHref = epubSpine.getOrNull(sectionIndex).orEmpty()
        if (activeHref.isNotEmpty()) {
            val exact = toc.indexOfFirst { it.href.substringBefore('#').trimStart('/') == activeHref.substringBefore('#').trimStart('/') }
            if (exact >= 0) return exact
            val suffix = toc.indexOfFirst { epubHrefMatches(it.href, activeHref) }
            if (suffix >= 0) return suffix
        }
        var best = -1
        val maxSpine = sectionIndex.coerceAtMost((epubSpine.size - 1).coerceAtLeast(0))
        for (spIdx in 0..maxSpine) {
            val spHref = epubSpine.getOrNull(spIdx) ?: continue
            val match = toc.indexOfLast { epubHrefMatches(it.href, spHref) }
            if (match >= 0) best = match
        }
        if (best >= 0) return best
        return toc.indexOfLast { (it.page ?: it.index) <= sectionIndex }
    }
    var best = -1
    for (i in toc.indices) {
        val sec = toc[i].page ?: toc[i].index
        if (sec <= sectionIndex) best = i
    }
    return best
}

fun formatPdfSectionTitle(pageLabel: String, chapterTitle: String?): String {
    val trimmed = chapterTitle?.trim().orEmpty()
    return if (trimmed.isNotEmpty()) "$pageLabel · $trimmed" else pageLabel
}

fun computePdfChapterRemainingPages(
    pdfPageIndex: Int,
    pdfPageCount: Int,
    currentTocIdx: Int,
    toc: List<TocRef>,
): Int? {
    if (pdfPageCount <= 0 || currentTocIdx !in toc.indices) return null
    val curPage = pdfPageIndex.coerceIn(0, pdfPageCount - 1)
    val nextSectionPage = toc.mapNotNull { it.page }.filter { it > curPage }.minOrNull() ?: pdfPageCount
    val chapterEndInclusive = minOf(pdfPageCount, nextSectionPage) - 1
    return (chapterEndInclusive - curPage).coerceAtLeast(0)
}

fun resolveEffectiveColumnCount(
    settings: ViewSettingsState,
    layoutClass: DeviceLayoutClass,
    isLandscape: Boolean,
    hingeGapDp: Int,
): Int {
    if (settings.readingFlow != "paginated" || settings.writingMode == "vertical-rl") return 1
    return when (settings.columnMode) {
        "single" -> 1
        "double" -> if (layoutClass.isTabletLike() || hingeGapDp > 0) 2 else 1
        else -> if ((layoutClass == DeviceLayoutClass.TabletExpanded && isLandscape) || hingeGapDp > 0) 2 else 1
    }
}

data class WholeBookPagination(
    val pageCurrent: Int,
    val pageTotal: Int,
    val remainingPages: Int,
    val overallFraction: Double,
)

private val PAGINATION_LAYOUT_CONFIG_KEYS = listOf(
    "columnGapDp",
    "customFontFamily",
    "customFontId",
    "effectiveColumns",
    "fontFamily",
    "fontSizeSp",
    "fontWeight",
    "hingeGapDp",
    "hyphenation",
    "isTxt",
    "letterSpacingPx",
    "lineHeight",
    "marginBottomDp",
    "marginLeftDp",
    "marginRightDp",
    "marginTopDp",
    "overrideBookFont",
    "overrideBookLayout",
    "paragraphSpacingEm",
    "readingFlow",
    "textAlignment",
    "textIndentEm",
    "writingMode",
)

fun computePaginationLayoutKey(
    bookId: String,
    contentRevision: Int,
    chineseConversion: String,
    viewportWidthPx: Int,
    viewportHeightPx: Int,
    bridgeConfigJson: String,
): String {
    val cfg = parseMiniJsonObject(bridgeConfigJson)
    val sb = StringBuilder(256)
    sb.append("v1|book=").append(bookId)
    sb.append("|rev=").append(contentRevision)
    sb.append("|conv=").append(chineseConversion)
    sb.append("|vw=").append(viewportWidthPx.coerceAtLeast(300))
    sb.append("|vh=").append(viewportHeightPx.coerceAtLeast(200))
    for (key in PAGINATION_LAYOUT_CONFIG_KEYS) {
        sb.append('|').append(key).append('=')
        when (val v = cfg[key]) {
            is Number -> {
                val d = v.toDouble()
                if (d == d.toLong().toDouble()) sb.append(d.toLong()) else sb.append("%.3f".format(java.util.Locale.US, d))
            }
            is Boolean -> sb.append(v)
            is String -> sb.append(v)
            null -> sb.append("")
            else -> sb.append(v.toString())
        }
    }
    return sb.toString()
}

private fun estimateSectionPageCounts(
    sectionWeights: List<Long>,
    defaultBytesPerPage: Double,
): List<Int> {
    if (sectionWeights.isEmpty()) return emptyList()
    val bytesPerPage = maxOf(200.0, defaultBytesPerPage)
    return sectionWeights.map { weight ->
        round(weight.coerceAtLeast(1L) / bytesPerPage).toInt().coerceAtLeast(1)
    }
}

@Suppress("UNUSED_PARAMETER")
fun estimateWholeBookPagination(
    sectionWeights: List<Long>,
    observedSectionPages: Map<Int, Int>,
    currentSection: Int,
    chapterPageCurrent: Int,
    chapterPageTotal: Int,
    defaultBytesPerPage: Double = 1800.0,
    exactSectionPages: List<Int>? = null,
): WholeBookPagination {
    val curTot = chapterPageTotal.coerceAtLeast(1)
    val curPage = chapterPageCurrent.coerceIn(1, curTot)
    if (!exactSectionPages.isNullOrEmpty() &&
        (sectionWeights.isEmpty() || exactSectionPages.size == sectionWeights.size)
    ) {
        val sec = currentSection.coerceIn(0, exactSectionPages.lastIndex)
        val secPages = exactSectionPages[sec].coerceAtLeast(1)
        val clampedCur = chapterPageCurrent.coerceIn(1, secPages)
        val pagesBefore = (0 until sec).sumOf { exactSectionPages[it].coerceAtLeast(1) }
        val bookCurrent = (pagesBefore + clampedCur).coerceAtLeast(1)
        val bookTotal = exactSectionPages.sumOf { it.coerceAtLeast(1) }.coerceAtLeast(bookCurrent)
        val remaining = (bookTotal - bookCurrent).coerceAtLeast(0)
        val overallFrac = if (bookTotal <= 1) {
            0.0
        } else {
            ((bookCurrent - 1).toDouble() / (bookTotal - 1).toDouble()).coerceIn(0.0, 1.0)
        }
        return WholeBookPagination(
            pageCurrent = bookCurrent,
            pageTotal = bookTotal,
            remainingPages = remaining,
            overallFraction = overallFrac,
        )
    }
    if (sectionWeights.size <= 1) {
        val frac = if (curTot <= 1) 0.0 else ((curPage - 1).toDouble() / (curTot - 1).toDouble()).coerceIn(0.0, 1.0)
        return WholeBookPagination(
            pageCurrent = curPage,
            pageTotal = curTot,
            remainingPages = (curTot - curPage).coerceAtLeast(0),
            overallFraction = frac,
        )
    }
    val sec = currentSection.coerceIn(0, sectionWeights.lastIndex)
    val estPages = estimateSectionPageCounts(sectionWeights, defaultBytesPerPage)
    val secVirtualPages = estPages[sec].coerceAtLeast(1)
    val localVirtualPage = when {
        secVirtualPages <= 1 || curTot <= 1 -> 1
        else -> 1 + round(((curPage - 1).toDouble() / (curTot - 1).toDouble()) * (secVirtualPages - 1))
            .toInt()
            .coerceIn(0, secVirtualPages - 1)
    }
    val pagesBefore = (0 until sec).sumOf { estPages[it] }
    val bookCurrent = (pagesBefore + localVirtualPage).coerceAtLeast(1)
    val bookTotal = estPages.sum().coerceAtLeast(bookCurrent)
    val remaining = (bookTotal - bookCurrent).coerceAtLeast(0)
    val overallFrac = if (bookTotal <= 1) {
        0.0
    } else {
        ((bookCurrent - 1).toDouble() / (bookTotal - 1).toDouble()).coerceIn(0.0, 1.0)
    }
    return WholeBookPagination(
        pageCurrent = bookCurrent,
        pageTotal = bookTotal,
        remainingPages = remaining,
        overallFraction = overallFrac,
    )
}

@Suppress("UNUSED_PARAMETER")
fun mapOverallFractionToSection(
    sectionWeights: List<Long>,
    observedSectionPages: Map<Int, Int>,
    targetFraction: Double,
    defaultBytesPerPage: Double = 1800.0,
    exactSectionPages: List<Int>? = null,
): Pair<Int, Double> {
    val clamped = targetFraction.coerceIn(0.0, 1.0)
    val pageCounts = when {
        !exactSectionPages.isNullOrEmpty() &&
            (sectionWeights.isEmpty() || exactSectionPages.size == sectionWeights.size) ->
            exactSectionPages.map { it.coerceAtLeast(1) }
        sectionWeights.isNotEmpty() -> estimateSectionPageCounts(sectionWeights, defaultBytesPerPage)
        else -> return 0 to clamped
    }
    val totalPages = pageCounts.sum().coerceAtLeast(1)
    if (totalPages <= 1) return 0 to 0.0
    val targetPos = clamped * (totalPages - 1).toDouble()
    var acc = 0
    for (idx in pageCounts.indices) {
        val count = pageCounts[idx].coerceAtLeast(1)
        val end = acc + count
        if (targetPos < end.toDouble() || idx == pageCounts.lastIndex) {
            val localOffset = (targetPos - acc.toDouble()).coerceIn(0.0, (count - 1).coerceAtLeast(0).toDouble())
            val localFrac = if (count <= 1) 0.0 else (localOffset / (count - 1).toDouble()).coerceIn(0.0, 1.0)
            return idx to localFrac
        }
        acc = end
    }
    return pageCounts.lastIndex to 1.0
}

fun computeSelectionPillOffset(
    viewportW: Int,
    viewportH: Int,
    pillW: Int,
    pillH: Int,
    anchorNormX: Float,
    selTopNormY: Float,
    selBottomNormY: Float,
    gapPx: Int,
    handleClearancePx: Int,
    marginPx: Int,
): Pair<Int, Int> {
    val safeW = viewportW.coerceAtLeast(1)
    val safeH = viewportH.coerceAtLeast(1)
    val maxX = (safeW - pillW - marginPx).coerceAtLeast(marginPx)
    val x = if (pillW > 0) {
        ((anchorNormX.coerceIn(0f, 1f) * safeW) - pillW / 2f).roundToInt().coerceIn(marginPx, maxX)
    } else {
        marginPx
    }
    val maxY = (safeH - pillH - marginPx).coerceAtLeast(marginPx)
    val topPx = (selTopNormY.coerceIn(0f, 1f) * safeH).roundToInt()
    val bottomPx = (selBottomNormY.coerceIn(0f, 1f) * safeH).roundToInt()
    val aboveY = topPx - pillH - gapPx
    val y = if (aboveY >= marginPx) {
        aboveY.coerceIn(marginPx, maxY)
    } else {
        (bottomPx + handleClearancePx).coerceIn(marginPx, maxY)
    }
    return x to y
}

fun computeSelectionCardOffset(
    viewportW: Int,
    viewportH: Int,
    cardW: Int,
    cardH: Int,
    pillX: Int,
    pillY: Int,
    pillW: Int,
    pillH: Int,
    anchorNormX: Float,
    marginPx: Int,
): Pair<Int, Int> {
    val safeW = viewportW.coerceAtLeast(1)
    val safeH = viewportH.coerceAtLeast(1)
    val maxX = (safeW - cardW - marginPx).coerceAtLeast(marginPx)
    val x = if (cardW > 0) {
        val preferredX = if (pillW > 0) {
            pillX + pillW - cardW
        } else {
            ((anchorNormX.coerceIn(0f, 1f) * safeW) - cardW / 2f).roundToInt()
        }
        preferredX.coerceIn(marginPx, maxX)
    } else {
        marginPx
    }
    val maxY = (safeH - cardH - marginPx).coerceAtLeast(marginPx)
    val y = if (cardH > 0) {
        val safePillH = pillH.coerceAtLeast(0)
        val pillTop = pillY.coerceIn(marginPx, (safeH - marginPx).coerceAtLeast(marginPx))
        val pillBottom = (pillY + safePillH).coerceIn(pillTop, (safeH - marginPx).coerceAtLeast(pillTop))
        val downwardY = pillTop
        val upwardY = pillBottom - cardH
        when {
            downwardY + cardH <= safeH - marginPx -> downwardY.coerceIn(marginPx, maxY)
            upwardY >= marginPx -> upwardY.coerceIn(marginPx, maxY)
            else -> (((pillTop + pillBottom) / 2) - cardH / 2).coerceIn(marginPx, maxY)
        }
    } else {
        marginPx
    }
    return x to y
}

fun computeFootnotePopoverOffset(
    viewportW: Int,
    viewportH: Int,
    cardW: Int,
    cardH: Int,
    anchorNormX: Float,
    anchorTopNormY: Float,
    anchorBottomNormY: Float,
    gapPx: Int,
    marginPx: Int,
): Pair<Int, Int> {
    val safeW = viewportW.coerceAtLeast(1)
    val safeH = viewportH.coerceAtLeast(1)
    val maxX = (safeW - cardW - marginPx).coerceAtLeast(marginPx)
    val x = if (cardW > 0) {
        ((anchorNormX.coerceIn(0f, 1f) * safeW) - cardW / 2f).roundToInt().coerceIn(marginPx, maxX)
    } else {
        marginPx
    }
    val maxY = (safeH - cardH - marginPx).coerceAtLeast(marginPx)
    val topPx = (anchorTopNormY.coerceIn(0f, 1f) * safeH).roundToInt()
    val bottomPx = (anchorBottomNormY.coerceIn(0f, 1f) * safeH).roundToInt()
    val belowY = bottomPx + gapPx
    val aboveY = topPx - cardH - gapPx
    val y = when {
        belowY + cardH <= safeH - marginPx -> belowY.coerceIn(marginPx, maxY)
        aboveY >= marginPx -> aboveY.coerceIn(marginPx, maxY)
        (safeH - bottomPx) >= topPx -> belowY.coerceIn(marginPx, maxY)
        else -> aboveY.coerceIn(marginPx, maxY)
    }
    return x to y
}

private fun appendField(sb: StringBuilder, key: String, value: String, first: Boolean = false) {
    if (!first) sb.append(',')
    appendQuoted(sb, key)
    sb.append(':')
    appendQuoted(sb, value)
}

private fun appendNullableStringField(sb: StringBuilder, key: String, value: String?) {
    sb.append(',')
    appendQuoted(sb, key)
    sb.append(':')
    if (value == null) sb.append("null") else appendQuoted(sb, value)
}

private fun appendNumberField(sb: StringBuilder, key: String, value: Number) {
    sb.append(',')
    appendQuoted(sb, key)
    sb.append(':')
    sb.append(value.toString())
}

private fun appendBoolField(sb: StringBuilder, key: String, value: Boolean) {
    sb.append(',')
    appendQuoted(sb, key)
    sb.append(':')
    sb.append(value)
}

private fun appendQuoted(sb: StringBuilder, s: String) {
    sb.append('"')
    for (ch in s) {
        when (ch) {
            '\\' -> sb.append("\\\\")
            '"' -> sb.append("\\\"")
            '\n' -> sb.append("\\n")
            '\r' -> sb.append("\\r")
            '\t' -> sb.append("\\t")
            else -> if (ch.code < 0x20) {
                sb.append("\\u").append(ch.code.toString(16).padStart(4, '0'))
            } else {
                sb.append(ch)
            }
        }
    }
    sb.append('"')
}

private fun Map<String, Any?>.str(key: String, default: String): String =
    (this[key] as? String) ?: default

private fun Map<String, Any?>.optStr(key: String): String? =
    (this[key] as? String)?.takeIf { it.isNotEmpty() }

private fun Map<String, Any?>.int(key: String, default: Int): Int =
    (this[key] as? Number)?.toInt() ?: default

private fun Map<String, Any?>.flt(key: String, default: Float): Float =
    (this[key] as? Number)?.toFloat() ?: default

private fun Map<String, Any?>.bool(key: String, default: Boolean): Boolean =
    (this[key] as? Boolean) ?: default

internal fun parseMiniJsonObject(src: String): Map<String, Any?> =
    runCatching { MiniJsonParser(src).parseObject() }.getOrDefault(emptyMap())

private class MiniJsonParser(private val src: String) {
    private var idx = 0

    fun parseObject(): Map<String, Any?> {
        skipWs()
        if (idx >= src.length || src[idx] != '{') return emptyMap()
        idx++
        val map = LinkedHashMap<String, Any?>()
        skipWs()
        if (idx < src.length && src[idx] == '}') {
            idx++
            return map
        }
        while (idx < src.length) {
            skipWs()
            val key = parseString()
            skipWs()
            if (idx < src.length && src[idx] == ':') idx++
            val valObj = parseValue()
            map[key] = valObj
            skipWs()
            if (idx < src.length && src[idx] == ',') {
                idx++
            } else {
                if (idx < src.length && src[idx] == '}') idx++
                break
            }
        }
        return map
    }

    private fun parseArray(): List<Any?> {
        idx++ // '['
        val list = ArrayList<Any?>()
        skipWs()
        if (idx < src.length && src[idx] == ']') {
            idx++
            return list
        }
        while (idx < src.length) {
            list.add(parseValue())
            skipWs()
            if (idx < src.length && src[idx] == ',') {
                idx++
            } else {
                if (idx < src.length && src[idx] == ']') idx++
                break
            }
        }
        return list
    }

    private fun parseValue(): Any? {
        skipWs()
        if (idx >= src.length) return null
        return when (src[idx]) {
            '{' -> parseObject()
            '[' -> parseArray()
            '"' -> parseString()
            't' -> {
                idx += 4
                true
            }
            'f' -> {
                idx += 5
                false
            }
            'n' -> {
                idx += 4
                null
            }
            else -> parseNumber()
        }
    }

    private fun parseString(): String {
        if (idx < src.length && src[idx] == '"') idx++
        val sb = StringBuilder()
        while (idx < src.length) {
            val ch = src[idx++]
            if (ch == '"') break
            if (ch == '\\' && idx < src.length) {
                when (val esc = src[idx++]) {
                    '"', '\\', '/' -> sb.append(esc)
                    'b' -> sb.append('\b')
                    'n' -> sb.append('\n')
                    'r' -> sb.append('\r')
                    't' -> sb.append('\t')
                    'u' -> if (idx + 4 <= src.length) {
                        val hex = src.substring(idx, idx + 4)
                        hex.toIntOrNull(16)?.let { sb.append(it.toChar()) }
                        idx += 4
                    }
                    else -> sb.append(esc)
                }
            } else {
                sb.append(ch)
            }
        }
        return sb.toString()
    }

    private fun parseNumber(): Double {
        val start = idx
        while (idx < src.length) {
            val c = src[idx]
            if (c.isDigit() || c == '-' || c == '+' || c == '.' || c == 'e' || c == 'E') {
                idx++
            } else {
                break
            }
        }
        return src.substring(start, idx).toDoubleOrNull() ?: 0.0
    }

    private fun skipWs() {
        while (idx < src.length && src[idx].isWhitespace()) idx++
    }
}
