package com.eidnoat.reader.ui.reader

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.ExpandLess
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Tab
import androidx.compose.material3.TabRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.eidnoat.reader.R
import java.util.Locale
import java.util.UUID
import kotlin.math.roundToInt

@Composable
fun themePresetLabel(presetId: String): String = when (presetId) {
    "white" -> stringResource(R.string.theme_white)
    "sepia" -> stringResource(R.string.theme_sepia)
    "grass" -> stringResource(R.string.theme_grass)
    "gray" -> stringResource(R.string.theme_gray)
    "darkgray" -> stringResource(R.string.theme_darkgray)
    "oledblack" -> stringResource(R.string.theme_oledblack)
    else -> presetId
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReaderSettingsPanel(
    state: ReaderUiState,
    isTabletDocked: Boolean,
    containerColor: Color = MaterialTheme.colorScheme.surface,
    contentColor: Color = MaterialTheme.colorScheme.onSurface,
    onUpdateSettings: ((ViewSettingsState) -> ViewSettingsState) -> Unit,
    onResetToDefaults: () -> Unit,
    onTxtEncodingChange: (String) -> Unit,
    onTxtReindexRegex: (String?) -> Unit,
    onTogglePdfFitWidth: () -> Unit,
    onTogglePdfKeepCover: () -> Unit,
    onDismiss: () -> Unit,
) {
    val isPdf = state.book?.format.equals("PDF", ignoreCase = true)
    val isTxt = state.book?.format.equals("TXT", ignoreCase = true)

    if (isTabletDocked) {
        Surface(
            color = containerColor,
            contentColor = contentColor,
            tonalElevation = 3.dp,
            shadowElevation = 6.dp,
            modifier = Modifier
                .width(360.dp)
                .fillMaxHeight()
                .windowInsetsPadding(androidx.compose.foundation.layout.WindowInsets.safeDrawing)
                .padding(top = 12.dp, bottom = 12.dp, end = 12.dp)
                .clip(RoundedCornerShape(16.dp)),
        ) {
            ViewSettingsEditor(
                settings = state.settings,
                isGlobalDefaultMode = false,
                isTablet = state.isTablet,
                hasBookOverride = state.hasBookOverride,
                isTxt = isTxt,
                isPdf = isPdf,
                txtEncoding = state.txtEncoding,
                txtCustomRegex = state.txtCustomRegex,
                pdfFitWidth = state.pdfFitWidth,
                pdfKeepCoverSpread = state.pdfKeepCoverSpread,
                containerColor = containerColor,
                modifier = Modifier.fillMaxWidth().fillMaxHeight(),
                onUpdateSettings = onUpdateSettings,
                onResetToDefaults = onResetToDefaults,
                onTxtEncodingChange = onTxtEncodingChange,
                onTxtReindexRegex = onTxtReindexRegex,
                onTogglePdfFitWidth = onTogglePdfFitWidth,
                onTogglePdfKeepCover = onTogglePdfKeepCover,
                onDismiss = onDismiss,
            )
        }
    } else {
        val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = false)
        ModalBottomSheet(
            onDismissRequest = onDismiss,
            sheetState = sheetState,
            containerColor = containerColor,
            contentColor = contentColor,
        ) {
            ViewSettingsEditor(
                settings = state.settings,
                isGlobalDefaultMode = false,
                isTablet = state.isTablet,
                hasBookOverride = state.hasBookOverride,
                isTxt = isTxt,
                isPdf = isPdf,
                txtEncoding = state.txtEncoding,
                txtCustomRegex = state.txtCustomRegex,
                pdfFitWidth = state.pdfFitWidth,
                pdfKeepCoverSpread = state.pdfKeepCoverSpread,
                containerColor = containerColor,
                modifier = Modifier
                    .fillMaxWidth()
                    .fillMaxHeight(0.88f)
                    .navigationBarsPadding(),
                onUpdateSettings = onUpdateSettings,
                onResetToDefaults = onResetToDefaults,
                onTxtEncodingChange = onTxtEncodingChange,
                onTxtReindexRegex = onTxtReindexRegex,
                onTogglePdfFitWidth = onTogglePdfFitWidth,
                onTogglePdfKeepCover = onTogglePdfKeepCover,
                onDismiss = null,
            )
        }
    }
}

@Composable
fun ViewSettingsEditor(
    settings: ViewSettingsState,
    isGlobalDefaultMode: Boolean,
    isTablet: Boolean,
    hasBookOverride: Boolean = false,
    isTxt: Boolean = false,
    isPdf: Boolean = false,
    txtEncoding: String = "UTF-8",
    txtCustomRegex: String? = null,
    pdfFitWidth: Boolean = true,
    pdfKeepCoverSpread: Boolean = true,
    containerColor: Color = MaterialTheme.colorScheme.surface,
    modifier: Modifier = Modifier,
    onUpdateSettings: ((ViewSettingsState) -> ViewSettingsState) -> Unit,
    onResetToDefaults: (() -> Unit)? = null,
    onTxtEncodingChange: (String) -> Unit = {},
    onTxtReindexRegex: (String?) -> Unit = {},
    onTogglePdfFitWidth: () -> Unit = {},
    onTogglePdfKeepCover: () -> Unit = {},
    onDismiss: (() -> Unit)? = null,
) {
    var selectedTab by remember { mutableIntStateOf(0) }
    val tabs = if (isGlobalDefaultMode) {
        listOf(
            R.string.settings_tab_typography,
            R.string.settings_tab_style,
            R.string.settings_tab_layout,
        )
    } else {
        listOf(
            R.string.settings_tab_typography,
            R.string.settings_tab_style,
            R.string.settings_tab_layout,
            R.string.settings_tab_theme,
        )
    }

    Column(modifier = modifier) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (isGlobalDefaultMode) {
                Text(
                    text = stringResource(
                        if (isTablet) R.string.settings_global_banner_tablet else R.string.settings_global_banner_phone,
                    ),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f),
                )
            } else {
                Text(
                    text = stringResource(
                        if (hasBookOverride) {
                            R.string.settings_scope_book_custom
                        } else {
                            R.string.settings_scope_book_following_default
                        },
                    ),
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.weight(1f),
                )
            }
            if (onDismiss != null) {
                IconButton(onClick = onDismiss) {
                    Icon(Icons.Outlined.Close, contentDescription = stringResource(R.string.action_close))
                }
            }
        }

        TabRow(
            selectedTabIndex = selectedTab.coerceAtMost(tabs.lastIndex),
            containerColor = containerColor,
            contentColor = MaterialTheme.colorScheme.onSurface,
        ) {
            tabs.forEachIndexed { idx, titleRes ->
                val isSelected = selectedTab == idx
                Tab(
                    selected = isSelected,
                    onClick = { selectedTab = idx },
                    text = {
                        Text(
                            text = stringResource(titleRes),
                            fontWeight = if (isSelected) FontWeight.Bold else FontWeight.Normal,
                            color = if (isSelected) {
                                MaterialTheme.colorScheme.onSurface
                            } else {
                                MaterialTheme.colorScheme.onSurface.copy(alpha = 0.65f)
                            },
                        )
                    },
                )
            }
        }

        // Live preview: tuning sliders without feedback is guesswork.
        if (!isGlobalDefaultMode && !isPdf && selectedTab <= 1) {
            StylePreviewStrip(settings = settings, containerColor = containerColor)
        }

        val safeTab = selectedTab.coerceAtMost(tabs.lastIndex)
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .weight(1f)
                .imePadding()
                .verticalScroll(rememberScrollState())
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            when (tabs[safeTab]) {
                R.string.settings_tab_typography -> TypographyTab(
                    settings = settings,
                    isGlobalDefaultMode = isGlobalDefaultMode,
                    isPdf = isPdf,
                    onUpdateSettings = onUpdateSettings,
                )
                R.string.settings_tab_style -> StyleTab(
                    settings = settings,
                    isPdf = isPdf,
                    onUpdateSettings = onUpdateSettings,
                )
                R.string.settings_tab_layout -> LayoutTab(
                    settings = settings,
                    isGlobalDefaultMode = isGlobalDefaultMode,
                    isPdf = isPdf,
                    pdfFitWidth = pdfFitWidth,
                    pdfKeepCoverSpread = pdfKeepCoverSpread,
                    onUpdateSettings = onUpdateSettings,
                    onTogglePdfFitWidth = onTogglePdfFitWidth,
                    onTogglePdfKeepCover = onTogglePdfKeepCover,
                )
                else -> ThemeAndBookTab(
                    settings = settings,
                    isGlobalDefaultMode = isGlobalDefaultMode,
                    isTxt = isTxt,
                    isPdf = isPdf,
                    txtEncoding = txtEncoding,
                    txtCustomRegex = txtCustomRegex,
                    onUpdateSettings = onUpdateSettings,
                    onTxtEncodingChange = onTxtEncodingChange,
                    onTxtReindexRegex = onTxtReindexRegex,
                )
            }
        }
    }
}

/** Small sample paragraph rendered with the live settings, so sliders are not blind. */
@Composable
private fun StylePreviewStrip(settings: ViewSettingsState, containerColor: Color) {
    val family = when {
        settings.customFontId != null -> FontFamily.Default
        settings.fontFamily == "serif" -> FontFamily.Serif
        settings.fontFamily == "sans-serif" -> FontFamily.SansSerif
        settings.fontFamily == "monospace" -> FontFamily.Monospace
        else -> FontFamily.Default
    }
    val scaled = (settings.fontSizeSp * 0.62f).coerceIn(11f, 20f)
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 4.dp)
            .clip(RoundedCornerShape(10.dp))
            .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.05f))
            .padding(horizontal = 12.dp, vertical = 8.dp),
    ) {
        Text(
            text = stringResource(R.string.settings_preview_heading),
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.55f),
        )
        Text(
            text = stringResource(R.string.settings_preview_sample),
            style = MaterialTheme.typography.bodyMedium.copy(
                fontFamily = family,
                fontSize = scaled.sp,
                lineHeight = (scaled * settings.lineHeight).coerceAtLeast(scaled).sp,
                letterSpacing = settings.letterSpacingPx.sp,
                fontWeight = FontWeight(settings.fontWeight.coerceIn(100, 900)),
                textAlign = if (settings.textAlignment == "justify") TextAlign.Justify else TextAlign.Start,
            ),
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(top = 2.dp),
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TypographyTab(
    settings: ViewSettingsState,
    isGlobalDefaultMode: Boolean,
    isPdf: Boolean,
    onUpdateSettings: ((ViewSettingsState) -> ViewSettingsState) -> Unit,
) {
    val s = settings

    if (!isGlobalDefaultMode && isPdf) {
        Text(stringResource(R.string.settings_pdf_fixed_layout_note), style = MaterialTheme.typography.bodySmall)
        return
    }

    Text(
        stringResource(R.string.settings_font_section),
        style = MaterialTheme.typography.labelLarge,
        fontWeight = FontWeight.SemiBold,
    )
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        listOf(
            "lxgw-wenkai" to R.string.settings_font_wenkai,
            "serif" to R.string.settings_font_serif,
            "sans-serif" to R.string.settings_font_sans,
            "monospace" to R.string.settings_font_mono,
        ).forEach { (id, lblRes) ->
            FilterChip(
                selected = s.fontFamily == id,
                onClick = { onUpdateSettings { it.copy(customFontId = null, fontFamily = id) } },
                label = { Text(stringResource(lblRes)) },
            )
        }
    }

    LabeledSlider(stringResource(R.string.settings_font_size), "${s.fontSizeSp.roundToInt()} sp", s.fontSizeSp, 12f..40f) { v ->
        onUpdateSettings { it.copy(fontSizeSp = v.roundToInt().toFloat()) }
    }
    Text(stringResource(R.string.settings_font_weight), style = MaterialTheme.typography.labelMedium)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        listOf(300, 400, 500, 600, 700).forEach { w ->
            FilterChip(
                selected = s.fontWeight == w,
                onClick = { onUpdateSettings { it.copy(fontWeight = w) } },
                label = { Text("$w") },
            )
        }
    }

    // Chinese-only option: hidden for non-Chinese readers to cut noise.
    Text(stringResource(R.string.settings_zh_conv), style = MaterialTheme.typography.labelMedium)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        listOf(
            "none" to R.string.settings_zh_none,
            "t2s" to R.string.settings_zh_t2s,
            "s2t" to R.string.settings_zh_s2t,
        ).forEach { (k, labelRes) ->
            FilterChip(
                selected = s.chineseConversion == k,
                onClick = { onUpdateSettings { it.copy(chineseConversion = k) } },
                label = { Text(stringResource(labelRes)) },
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun StyleTab(
    settings: ViewSettingsState,
    isPdf: Boolean,
    onUpdateSettings: ((ViewSettingsState) -> ViewSettingsState) -> Unit,
) {
    val s = settings
    if (isPdf) {
        Text(stringResource(R.string.settings_pdf_fixed_layout_note), style = MaterialTheme.typography.bodySmall)
        return
    }

    Text(
        stringResource(R.string.settings_readability),
        style = MaterialTheme.typography.labelLarge,
        fontWeight = FontWeight.SemiBold,
    )
    LabeledSlider(stringResource(R.string.settings_line_height), String.format(Locale.US, "%.2f", s.lineHeight), s.lineHeight, 1.1f..2.4f) { v ->
        onUpdateSettings { it.copy(lineHeight = (v * 20).roundToInt() / 20f) }
    }
    LabeledSlider(stringResource(R.string.settings_para_spacing), String.format(Locale.US, "%.1f em", s.paragraphSpacingEm), s.paragraphSpacingEm, 0f..2.0f) { v ->
        onUpdateSettings { it.copy(paragraphSpacingEm = (v * 10).roundToInt() / 10f) }
    }
    LabeledSlider(stringResource(R.string.settings_letter_spacing), String.format(Locale.US, "%.1f px", s.letterSpacingPx), s.letterSpacingPx, -0.5f..4.0f) { v ->
        onUpdateSettings { it.copy(letterSpacingPx = (v * 10).roundToInt() / 10f) }
    }
    Text(stringResource(R.string.settings_first_indent), style = MaterialTheme.typography.labelMedium)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        (0..3).forEach { em ->
            FilterChip(
                selected = s.textIndentEm == em,
                onClick = { onUpdateSettings { it.copy(textIndentEm = em) } },
                label = { Text("${em}em") },
            )
        }
    }
    Text(stringResource(R.string.settings_alignment), style = MaterialTheme.typography.labelMedium)
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        FilterChip(
            selected = s.textAlignment == "justify",
            onClick = { onUpdateSettings { it.copy(textAlignment = "justify") } },
            label = { Text(stringResource(R.string.settings_align_justify)) },
        )
        FilterChip(
            selected = s.textAlignment == "left",
            onClick = { onUpdateSettings { it.copy(textAlignment = "left") } },
            label = { Text(stringResource(R.string.settings_align_left)) },
        )
    }
    SwitchRow(stringResource(R.string.settings_hyphenation), s.hyphenation) { c -> onUpdateSettings { it.copy(hyphenation = c) } }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun LayoutTab(
    settings: ViewSettingsState,
    isGlobalDefaultMode: Boolean,
    isPdf: Boolean,
    pdfFitWidth: Boolean,
    pdfKeepCoverSpread: Boolean,
    onUpdateSettings: ((ViewSettingsState) -> ViewSettingsState) -> Unit,
    onTogglePdfFitWidth: () -> Unit,
    onTogglePdfKeepCover: () -> Unit,
) {
    val s = settings
    var advancedExpanded by rememberSaveable { mutableStateOf(false) }

    if (!isGlobalDefaultMode && isPdf) {
        Text(
            stringResource(R.string.settings_reading_flow),
            style = MaterialTheme.typography.labelLarge,
            fontWeight = FontWeight.SemiBold,
        )
        SwitchRow(stringResource(R.string.settings_pdf_fit_width), pdfFitWidth) { onTogglePdfFitWidth() }
        SwitchRow(stringResource(R.string.settings_pdf_cover_solo), pdfKeepCoverSpread) { onTogglePdfKeepCover() }
        return
    }

    Text(stringResource(R.string.settings_columns_writing), style = MaterialTheme.typography.labelMedium)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        listOf(
            "auto" to R.string.settings_col_auto,
            "single" to R.string.settings_col_single,
            "double" to R.string.settings_col_double,
        ).forEach { (k, labelRes) ->
            FilterChip(
                selected = s.columnMode == k,
                onClick = { onUpdateSettings { it.copy(columnMode = k) } },
                label = { Text(stringResource(labelRes)) },
            )
        }
    }

    val currentPreset = remember(s.marginTopDp, s.marginBottomDp, s.marginLeftDp, s.marginRightDp) {
        when {
            s.marginTopDp == 4 && s.marginBottomDp == 8 && s.marginLeftDp == 12 && s.marginRightDp == 12 -> "compact"
            s.marginTopDp == 12 && s.marginBottomDp == 14 && s.marginLeftDp == 18 && s.marginRightDp == 18 -> "standard"
            s.marginTopDp == 28 && s.marginBottomDp == 24 && s.marginLeftDp == 32 && s.marginRightDp == 32 -> "wide"
            else -> "custom"
        }
    }
    Text(stringResource(R.string.settings_margins), style = MaterialTheme.typography.labelMedium)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        listOf(
            "compact" to R.string.settings_margin_compact,
            "standard" to R.string.settings_margin_standard,
            "wide" to R.string.settings_margin_wide,
        ).forEach { (k, labelRes) ->
            FilterChip(
                selected = currentPreset == k,
                onClick = {
                    when (k) {
                        "compact" -> onUpdateSettings { it.copy(marginTopDp = 4, marginBottomDp = 8, marginLeftDp = 12, marginRightDp = 12) }
                        "standard" -> onUpdateSettings { it.copy(marginTopDp = 12, marginBottomDp = 14, marginLeftDp = 18, marginRightDp = 18) }
                        else -> onUpdateSettings { it.copy(marginTopDp = 28, marginBottomDp = 24, marginLeftDp = 32, marginRightDp = 32) }
                    }
                },
                label = { Text(stringResource(labelRes)) },
            )
        }
        if (currentPreset == "custom") {
            FilterChip(selected = true, onClick = {}, label = { Text(stringResource(R.string.settings_margin_custom)) })
        }
    }

    ExpandableSection(
        title = stringResource(R.string.settings_advanced_label),
        expanded = advancedExpanded,
        onToggle = { advancedExpanded = !advancedExpanded },
    ) {
        LabeledSlider(stringResource(R.string.settings_margin_top), "${s.marginTopDp} dp", s.marginTopDp.toFloat(), 0f..72f) { v ->
            onUpdateSettings { it.copy(marginTopDp = v.roundToInt()) }
        }
        LabeledSlider(stringResource(R.string.settings_margin_bottom), "${s.marginBottomDp} dp", s.marginBottomDp.toFloat(), 0f..72f) { v ->
            onUpdateSettings { it.copy(marginBottomDp = v.roundToInt()) }
        }
        LabeledSlider(stringResource(R.string.settings_margin_left), "${s.marginLeftDp} dp", s.marginLeftDp.toFloat(), 8f..72f) { v ->
            onUpdateSettings { it.copy(marginLeftDp = v.roundToInt()) }
        }
        LabeledSlider(stringResource(R.string.settings_margin_right), "${s.marginRightDp} dp", s.marginRightDp.toFloat(), 8f..72f) { v ->
            onUpdateSettings { it.copy(marginRightDp = v.roundToInt()) }
        }

        HorizontalDivider()
        Text(
            stringResource(R.string.settings_page_numbering),
            style = MaterialTheme.typography.labelLarge,
            fontWeight = FontWeight.SemiBold,
        )
        SwitchRow(stringResource(R.string.settings_show_header), s.showHeader) { c -> onUpdateSettings { it.copy(showHeader = c) } }
        SwitchRow(stringResource(R.string.settings_show_footer), s.showFooter) { c -> onUpdateSettings { it.copy(showFooter = c) } }
        LabeledSlider(stringResource(R.string.settings_hf_font_size), "${s.headerFooterFontSizeSp.roundToInt()} sp", s.headerFooterFontSizeSp, 10f..18f) { v ->
            onUpdateSettings { it.copy(headerFooterFontSizeSp = v.roundToInt().toFloat()) }
        }
    }
}

/**
 * Theme picks a paint job; TXT encoding / chapter regex / EPUB overrides change what is
 * displayed, not how it looks. They were crowding the typography screen, so they live
 * together in their own tab on book-scoped panels.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ThemeAndBookTab(
    settings: ViewSettingsState,
    isGlobalDefaultMode: Boolean,
    isTxt: Boolean,
    isPdf: Boolean,
    txtEncoding: String,
    txtCustomRegex: String?,
    onUpdateSettings: ((ViewSettingsState) -> ViewSettingsState) -> Unit,
    onTxtEncodingChange: (String) -> Unit,
    onTxtReindexRegex: (String?) -> Unit,
) {
    ThemeTab(settings = settings, onUpdateSettings = onUpdateSettings)

    if (isGlobalDefaultMode) return

    HorizontalDivider()
    Text(
        stringResource(R.string.settings_content_ops),
        style = MaterialTheme.typography.labelLarge,
        fontWeight = FontWeight.SemiBold,
    )
    Text(
        stringResource(R.string.settings_book_ops_desc),
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )

    if (!isTxt) {
        Text(stringResource(R.string.settings_epub_overrides), style = MaterialTheme.typography.labelMedium)
        SwitchRow(stringResource(R.string.settings_override_font), settings.overrideBookFont) { c ->
            onUpdateSettings { it.copy(overrideBookFont = c) }
        }
        SwitchRow(stringResource(R.string.settings_override_layout), settings.overrideBookLayout) { c ->
            onUpdateSettings { it.copy(overrideBookLayout = c) }
        }
        SwitchRow(stringResource(R.string.settings_override_color), settings.overrideBookColor) { c ->
            onUpdateSettings { it.copy(overrideBookColor = c) }
        }
    }

    if (isTxt) {
        Text(
            stringResource(R.string.settings_txt_encoding_fmt, txtEncoding),
            style = MaterialTheme.typography.labelMedium,
        )
        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            listOf("UTF-8", "GB18030", "Big5", "Shift_JIS", "UTF-16LE").forEach { enc ->
                FilterChip(
                    selected = txtEncoding.equals(enc, ignoreCase = true),
                    onClick = { onTxtEncodingChange(enc) },
                    label = { Text(enc) },
                )
            }
        }
        var regexInput by remember(txtCustomRegex) { mutableStateOf(txtCustomRegex.orEmpty()) }
        OutlinedTextField(
            value = regexInput,
            onValueChange = { regexInput = it },
            label = { Text(stringResource(R.string.settings_txt_regex_label)) },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        Button(onClick = { onTxtReindexRegex(regexInput) }) {
            Text(stringResource(R.string.settings_txt_reindex_btn))
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ThemeTab(
    settings: ViewSettingsState,
    onUpdateSettings: ((ViewSettingsState) -> ViewSettingsState) -> Unit,
) {
    val s = settings
    var showCustomThemeDialog by remember { mutableStateOf(false) }
    var customThemeCreatorIsDark by remember { mutableStateOf(false) }

    Text(stringResource(R.string.settings_color_mode), style = MaterialTheme.typography.labelMedium)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        listOf(
            "system" to R.string.settings_color_system,
            "light" to R.string.settings_color_light,
            "dark" to R.string.settings_color_dark,
        ).forEach { (k, labelRes) ->
            FilterChip(
                selected = s.colorMode == k,
                onClick = { onUpdateSettings { it.copy(colorMode = k) } },
                label = { Text(stringResource(labelRes)) },
            )
        }
    }

    ThemeModeRow(
        title = stringResource(R.string.settings_light_theme),
        isDarkMode = false,
        selectedPresetId = s.lightThemePreset,
        selectedCustomId = s.lightCustomThemeId,
        customThemes = s.customThemes,
        onSelectBuiltin = { presetId ->
            onUpdateSettings { it.copy(lightThemePreset = presetId, lightCustomThemeId = null) }
        },
        onSelectCustom = { customId ->
            onUpdateSettings { it.copy(lightThemePreset = "custom", lightCustomThemeId = customId) }
        },
        onNewTheme = {
            customThemeCreatorIsDark = false
            showCustomThemeDialog = true
        },
    )

    ThemeModeRow(
        title = stringResource(R.string.settings_dark_theme),
        isDarkMode = true,
        selectedPresetId = s.darkThemePreset,
        selectedCustomId = s.darkCustomThemeId,
        customThemes = s.customThemes,
        onSelectBuiltin = { presetId ->
            onUpdateSettings { it.copy(darkThemePreset = presetId, darkCustomThemeId = null) }
        },
        onSelectCustom = { customId ->
            onUpdateSettings { it.copy(darkThemePreset = "custom", darkCustomThemeId = customId) }
        },
        onNewTheme = {
            customThemeCreatorIsDark = true
            showCustomThemeDialog = true
        },
    )

    SwitchRow(stringResource(R.string.settings_dim_images), s.dimImagesInDark) { c ->
        onUpdateSettings { it.copy(dimImagesInDark = c) }
    }
    SwitchRow(stringResource(R.string.settings_invert_transparent), s.invertTransparentImagesInDark) { c ->
        onUpdateSettings { it.copy(invertTransparentImagesInDark = c) }
    }

    if (showCustomThemeDialog) {
        CustomThemeCreatorDialog(
            initialIsDark = customThemeCreatorIsDark,
            onDismiss = { showCustomThemeDialog = false },
            onCreate = { item ->
                showCustomThemeDialog = false
                onUpdateSettings {
                    if (item.isDark) {
                        it.copy(
                            customThemes = it.customThemes + item,
                            darkThemePreset = "custom",
                            darkCustomThemeId = item.id,
                        )
                    } else {
                        it.copy(
                            customThemes = it.customThemes + item,
                            lightThemePreset = "custom",
                            lightCustomThemeId = item.id,
                        )
                    }
                }
            },
        )
    }
}

@Composable
private fun ExpandableSection(
    title: String,
    expanded: Boolean,
    onToggle: () -> Unit,
    content: @Composable ColumnScope.() -> Unit,
) {
    Column {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(8.dp))
                .clickable(onClick = onToggle)
                .padding(vertical = 6.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(title, style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold)
            Icon(
                imageVector = if (expanded) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.7f),
            )
        }
        if (expanded) {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) { content() }
        }
    }
}

@Composable
private fun LabeledSlider(
    label: String,
    valueText: String,
    value: Float,
    range: ClosedFloatingPointRange<Float>,
    onChange: (Float) -> Unit,
) {
    Column {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text(label, style = MaterialTheme.typography.labelMedium)
            Text(
                valueText,
                style = MaterialTheme.typography.labelMedium,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onSurface,
            )
        }
        Slider(value = value.coerceIn(range.start, range.endInclusive), onValueChange = onChange, valueRange = range)
    }
}

@Composable
private fun SwitchRow(
    label: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.weight(1f))
        Switch(checked = checked, onCheckedChange = onCheckedChange)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ThemeModeRow(
    title: String,
    isDarkMode: Boolean,
    selectedPresetId: String,
    selectedCustomId: String?,
    customThemes: List<CustomThemeItem>,
    onSelectBuiltin: (String) -> Unit,
    onSelectCustom: (String) -> Unit,
    onNewTheme: () -> Unit,
) {
    val builtins = BUILTIN_THEME_PRESETS.filter { it.isDark == isDarkMode }
    val customs = customThemes.filter { it.isDark == isDarkMode }
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            title,
            style = MaterialTheme.typography.labelMedium,
            fontWeight = FontWeight.Medium,
        )
        TextButton(onClick = onNewTheme) {
            Icon(Icons.Outlined.Add, contentDescription = null, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(4.dp))
            Text(stringResource(R.string.settings_theme_new))
        }
    }
    if (builtins.isEmpty() && customs.isEmpty()) {
        Text(
            stringResource(if (isDarkMode) R.string.settings_theme_none_dark else R.string.settings_theme_none_light),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
    FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        builtins.forEach { preset ->
            ThemeCircleItem(
                label = themePresetLabel(preset.id),
                bgHex = preset.bgHex,
                fgHex = preset.fgHex,
                selected = selectedPresetId == preset.id,
                onClick = { onSelectBuiltin(preset.id) },
            )
        }
        customs.forEach { ct ->
            ThemeCircleItem(
                label = ct.name,
                bgHex = ct.backgroundHex,
                fgHex = ct.textHex,
                selected = selectedPresetId == "custom" && selectedCustomId == ct.id,
                onClick = { onSelectCustom(ct.id) },
            )
        }
    }
}

@Composable
private fun ThemeCircleItem(
    label: String,
    bgHex: String,
    fgHex: String,
    selected: Boolean,
    onClick: () -> Unit,
) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier.clickable(onClick = onClick),
    ) {
        Box(
            modifier = Modifier
                .size(40.dp)
                .shadow(elevation = if (selected) 6.dp else 0.dp, shape = CircleShape)
                .clip(CircleShape)
                .background(parseHexColor(bgHex))
                .border(
                    width = if (selected) 2.5.dp else 1.dp,
                    color = if (selected) MaterialTheme.colorScheme.onSurface else Color.Gray.copy(alpha = 0.55f),
                    shape = CircleShape,
                ),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                "Aa",
                color = parseHexColor(fgHex),
                style = MaterialTheme.typography.labelMedium,
                fontWeight = if (selected) FontWeight.Bold else FontWeight.Normal,
            )
        }
        Text(
            label,
            style = MaterialTheme.typography.labelSmall,
            fontWeight = if (selected) FontWeight.Bold else FontWeight.Normal,
        )
    }
}

@Composable
private fun CustomThemeCreatorDialog(
    initialIsDark: Boolean,
    onDismiss: () -> Unit,
    onCreate: (CustomThemeItem) -> Unit,
) {
    val defaultName = stringResource(R.string.custom_theme_default_name)
    var name by remember { mutableStateOf(defaultName) }
    var bgHex by remember { mutableStateOf(if (initialIsDark) "#181A1F" else "#F2EAD8") }
    var fgHex by remember { mutableStateOf(if (initialIsDark) "#D6DAE0" else "#2E261E") }
    var accentHex by remember { mutableStateOf(if (initialIsDark) "#EAECEF" else "#1A1A1A") }
    var isDark by remember { mutableStateOf(initialIsDark) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.custom_theme_title)) },
        text = {
            Column(
                modifier = Modifier.verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                OutlinedTextField(value = name, onValueChange = { name = it }, label = { Text(stringResource(R.string.custom_theme_name_label)) }, singleLine = true)
                ThemeColorRow(stringResource(R.string.custom_theme_bg_label), bgHex) { bgHex = it }
                ThemeColorRow(stringResource(R.string.custom_theme_fg_label), fgHex) { fgHex = it }
                ThemeColorRow(stringResource(R.string.custom_theme_accent_label), accentHex) { accentHex = it }
                SwitchRow(stringResource(R.string.custom_theme_dark_switch), isDark) { isDark = it }
            }
        },
        confirmButton = {
            Button(
                onClick = {
                    onCreate(
                        CustomThemeItem(
                            id = UUID.randomUUID().toString().take(8),
                            name = name.trim().ifEmpty { defaultName },
                            backgroundHex = bgHex.trim(),
                            textHex = fgHex.trim(),
                            accentHex = accentHex.trim(),
                            isDark = isDark,
                        ),
                    )
                },
            ) {
                Text(stringResource(R.string.action_save))
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.action_cancel)) } },
    )
}

/** Color picker row: tapping a swatch is far friendlier than typing `#RRGGBB` by hand. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ThemeColorRow(label: String, hex: String, onChange: (String) -> Unit) {
    Text(label, style = MaterialTheme.typography.labelMedium)
    FlowRow(
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        THEME_SWATCHES.forEach { swatch ->
            val selected = hex.equals(swatch, ignoreCase = true)
            Box(
                modifier = Modifier
                    .size(28.dp)
                    .clip(CircleShape)
                    .background(parseHexColor(swatch, Color.White))
                    .border(
                        width = if (selected) 2.5.dp else 1.dp,
                        color = if (selected) MaterialTheme.colorScheme.onSurface else Color.Gray.copy(alpha = 0.45f),
                        shape = CircleShape,
                    )
                    .clickable { onChange(swatch) },
            )
        }
        OutlinedTextField(
            value = hex,
            onValueChange = onChange,
            singleLine = true,
            modifier = Modifier.width(140.dp),
        )
    }
}

private val THEME_SWATCHES = listOf(
    "#FFFFFF", "#F2EAD8", "#E8F0E4", "#F0F0F0",
    "#181A1F", "#000000", "#2E261E", "#D6DAE0",
)

fun parseHexColor(hex: String, fallback: Color = Color(0xFFF6EFE1)): Color =
    runCatching { Color(android.graphics.Color.parseColor(hex.trim())) }.getOrDefault(fallback)

