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
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.ExpandLess
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material.icons.outlined.FormatBold
import androidx.compose.material.icons.outlined.FitScreen
import androidx.compose.material.icons.outlined.MenuBook
import androidx.compose.material.icons.outlined.VerticalAlignTop
import androidx.compose.material.icons.outlined.VerticalAlignBottom
import androidx.compose.material.icons.outlined.FormatClear
import androidx.compose.material.icons.outlined.FormatSize
import androidx.compose.material.icons.outlined.FormatLineSpacing
import androidx.compose.material.icons.outlined.FormatAlignLeft
import androidx.compose.material.icons.outlined.FormatIndentIncrease
import androidx.compose.material.icons.outlined.SpaceBar
import androidx.compose.material.icons.outlined.BorderAll
import androidx.compose.material.icons.outlined.BorderOuter
import androidx.compose.material.icons.outlined.ArrowUpward
import androidx.compose.material.icons.outlined.ArrowDownward
import androidx.compose.material.icons.outlined.ArrowBack
import androidx.compose.material.icons.outlined.ArrowForward
import androidx.compose.material.icons.outlined.ViewColumn
import androidx.compose.material.icons.outlined.Translate
import androidx.compose.material.icons.outlined.Numbers
import androidx.compose.material.icons.outlined.Palette
import androidx.compose.material.icons.outlined.Contrast
import androidx.compose.material.icons.outlined.LightMode
import androidx.compose.material.icons.outlined.DarkMode
import androidx.compose.material.icons.outlined.TextFields
import androidx.compose.material.icons.outlined.Segment
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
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
                isTxt = isTxt,
                isPdf = isPdf,
                txtEncoding = state.txtEncoding,
                txtCustomRegex = state.txtCustomRegex,
                pdfFitWidth = state.pdfFitWidth,
                pdfKeepCoverSpread = state.pdfKeepCoverSpread,
                containerColor = containerColor,
                modifier = Modifier.fillMaxWidth().fillMaxHeight(),
                onUpdateSettings = onUpdateSettings,
                onTxtEncodingChange = onTxtEncodingChange,
                onTxtReindexRegex = onTxtReindexRegex,
                onTogglePdfFitWidth = onTogglePdfFitWidth,
                onTogglePdfKeepCover = onTogglePdfKeepCover,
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
                onTxtEncodingChange = onTxtEncodingChange,
                onTxtReindexRegex = onTxtReindexRegex,
                onTogglePdfFitWidth = onTogglePdfFitWidth,
                onTogglePdfKeepCover = onTogglePdfKeepCover,
            )
        }
    }
}

@Composable
fun ViewSettingsEditor(
    settings: ViewSettingsState,
    isGlobalDefaultMode: Boolean,
    isTablet: Boolean,
    isTxt: Boolean = false,
    isPdf: Boolean = false,
    txtEncoding: String = "UTF-8",
    txtCustomRegex: String? = null,
    pdfFitWidth: Boolean = true,
    pdfKeepCoverSpread: Boolean = true,
    containerColor: Color = MaterialTheme.colorScheme.surface,
    modifier: Modifier = Modifier,
    onUpdateSettings: ((ViewSettingsState) -> ViewSettingsState) -> Unit,
    onTxtEncodingChange: (String) -> Unit = {},
    onTxtReindexRegex: (String?) -> Unit = {},
    onTogglePdfFitWidth: () -> Unit = {},
    onTogglePdfKeepCover: () -> Unit = {},
) {
    Column(modifier = modifier) {
        // Centred with a rule beneath, so the panel's name is clearly its heading rather
        // than another row in the list. Material keeps its own title style; only the
        // placement changes.
        Text(
            text = stringResource(R.string.settings_sheet_title),
            style = MaterialTheme.typography.titleLarge,
            fontWeight = FontWeight.SemiBold,
            textAlign = TextAlign.Center,
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 20.dp, end = 20.dp, top = 16.dp, bottom = 8.dp),
        )
        HorizontalDivider(
            modifier = Modifier.padding(horizontal = 16.dp),
            thickness = 0.5.dp,
            color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.08f),
        )

        if (isGlobalDefaultMode) {
            Text(
                text = stringResource(
                    if (isTablet) R.string.settings_global_banner_tablet else R.string.settings_global_banner_phone,
                ),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 8.dp),
            )
        }

        Column(
            modifier = Modifier
                .fillMaxWidth()
                .weight(1f)
                .imePadding()
                .verticalScroll(rememberScrollState())
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            ReadingTab(
                settings = settings,
                isGlobalDefaultMode = isGlobalDefaultMode,
                isTxt = isTxt,
                isPdf = isPdf,
                txtCustomRegex = txtCustomRegex,
                pdfFitWidth = pdfFitWidth,
                pdfKeepCoverSpread = pdfKeepCoverSpread,
                onUpdateSettings = onUpdateSettings,
                onTxtReindexRegex = onTxtReindexRegex,
                onTogglePdfFitWidth = onTogglePdfFitWidth,
                onTogglePdfKeepCover = onTogglePdfKeepCover,
            )
        }
    }
}

/** Small sample paragraph rendered with the live settings, so sliders are not blind. */

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ReadingTab(
    settings: ViewSettingsState,
    isGlobalDefaultMode: Boolean,
    isTxt: Boolean,
    isPdf: Boolean,
    txtCustomRegex: String?,
    pdfFitWidth: Boolean,
    pdfKeepCoverSpread: Boolean,
    onUpdateSettings: ((ViewSettingsState) -> ViewSettingsState) -> Unit,
    onTxtReindexRegex: (String?) -> Unit,
    onTogglePdfFitWidth: () -> Unit,
    onTogglePdfKeepCover: () -> Unit,
) {
    val s = settings

    if (!isGlobalDefaultMode && isPdf) {
        Text(stringResource(R.string.settings_pdf_fixed_layout_note), style = MaterialTheme.typography.bodySmall)
        Text(
            stringResource(R.string.settings_reading_flow),
            style = MaterialTheme.typography.labelLarge,
            fontWeight = FontWeight.SemiBold,
        )
        SwitchRow(stringResource(R.string.settings_pdf_fit_width), pdfFitWidth, icon = Icons.Outlined.FitScreen) { onTogglePdfFitWidth() }
        SwitchRow(stringResource(R.string.settings_pdf_cover_solo), pdfKeepCoverSpread, icon = Icons.Outlined.MenuBook) { onTogglePdfKeepCover() }
        return
    }

    // Colour mode leads: it colours the preview above, so it is the most
    // immediate control in the sheet.
    // The theme fold leads the folds: it is the one a reader is most likely to revisit,
    // and it sits directly under the colour mode it refines.
    ThemeTab(settings = settings, onUpdateSettings = onUpdateSettings)

    // Type: one card holding the family chips and the two numeric rows, so the
    // group reads as a section rather than three unrelated controls.
    SectionHeading(stringResource(R.string.settings_font_section))
    SettingsCard {
        // A menu rather than a chip row: the family is one choice out of four, and the
        // chips made a wide block that pushed the two numeric rows apart.
        val fontOptions = listOf(
            "lxgw-wenkai" to R.string.settings_font_wenkai,
            "serif" to R.string.settings_font_serif,
            "sans-serif" to R.string.settings_font_sans,
            "monospace" to R.string.settings_font_mono,
        )
        SettingsRow(
            title = stringResource(R.string.settings_font_section),
            icon = Icons.Outlined.TextFields,
        ) {
            var fontMenuOpen by remember { mutableStateOf(false) }
            Box {
                TextButton(onClick = { fontMenuOpen = true }) {
                    MenuValueLabel(
                        stringResource(
                            fontOptions.firstOrNull { it.first == s.fontFamily }?.second
                                ?: R.string.settings_font_wenkai,
                        ),
                    )
                }
                DropdownMenu(
                    expanded = fontMenuOpen,
                    onDismissRequest = { fontMenuOpen = false },
                ) {
                    fontOptions.forEach { (id, lblRes) ->
                        DropdownMenuItem(
                            text = {
                                Text(
                                    stringResource(lblRes),
                                    fontWeight = if (s.fontFamily == id) FontWeight.SemiBold else FontWeight.Normal,
                                )
                            },
                            onClick = {
                                onUpdateSettings { it.copy(customFontId = null, fontFamily = id) }
                                fontMenuOpen = false
                            },
                        )
                    }
                }
            }
        }
        LabeledStepper(
            label = stringResource(R.string.settings_font_size),
            value = s.fontSizeSp.roundToInt(),
            range = 12..40,
            step = 1,
            suffix = "sp",
            icon = Icons.Outlined.FormatSize,
        ) { v -> onUpdateSettings { it.copy(fontSizeSp = v.toFloat()) } }
        LabeledStepper(
            label = stringResource(R.string.settings_font_weight),
            value = s.fontWeight,
            range = 300..700,
            step = 100,
            suffix = "",
            icon = Icons.Outlined.FormatBold,
        ) { v -> onUpdateSettings { it.copy(fontWeight = v) } }
    }

    // Separates the two always-visible type controls above from the folds below.
    SectionHeading(stringResource(R.string.settings_more_options))
    // One card for all the folds beneath the heading, instead of a separate rounded
    // block per fold.
    SettingsCard {
    CollapsibleSection(
        carded = false,
        title = stringResource(R.string.settings_page_margins_short),
        initiallyExpanded = false,
        icon = Icons.Outlined.BorderOuter,
        summary = "${s.marginTopDp}/${s.marginBottomDp} · ${s.marginLeftDp}/${s.marginRightDp}",
    ) {
        LabeledStepper(
            stringResource(R.string.settings_margin_top),
            s.marginTopDp,
            0..72,
            icon = Icons.Outlined.ArrowUpward,
            inset = false,
        ) { v ->
            onUpdateSettings { it.copy(marginTopDp = v) }
        }
        LabeledStepper(
            stringResource(R.string.settings_margin_bottom),
            s.marginBottomDp,
            0..72,
            icon = Icons.Outlined.ArrowDownward,
            inset = false,
        ) { v ->
            onUpdateSettings { it.copy(marginBottomDp = v) }
        }
        LabeledStepper(
            stringResource(R.string.settings_margin_left),
            s.marginLeftDp,
            8..72,
            icon = Icons.Outlined.ArrowBack,
            inset = false,
        ) { v ->
            onUpdateSettings { it.copy(marginLeftDp = v) }
        }
        LabeledStepper(
            stringResource(R.string.settings_margin_right),
            s.marginRightDp,
            8..72,
            icon = Icons.Outlined.ArrowForward,
            inset = false,
        ) { v ->
            onUpdateSettings { it.copy(marginRightDp = v) }
        }
    }

    CollapsibleSection(
        carded = false,
        title = stringResource(R.string.settings_more_spacing),
        initiallyExpanded = s.textAlignment != "justify" || s.textIndentEm != 2,
        icon = Icons.Outlined.FormatAlignLeft,
        summary = String.format(Locale.US, "%.2f", s.lineHeight),
    ) {
        LabeledDecimalStepper(
            label = stringResource(R.string.settings_line_height),
            value = s.lineHeight,
            range = 1.1f..2.4f,
            step = 0.05f,
            decimals = 2,
            suffix = "",
            icon = Icons.Outlined.FormatLineSpacing,
            inset = false,
        ) { v -> onUpdateSettings { it.copy(lineHeight = v) } }
        LabeledDecimalStepper(
            label = stringResource(R.string.settings_para_spacing),
            value = s.paragraphSpacingEm,
            range = 0f..2.0f,
            step = 0.1f,
            decimals = 1,
            suffix = " em",
            icon = Icons.Outlined.FormatAlignLeft,
            inset = false,
        ) { v -> onUpdateSettings { it.copy(paragraphSpacingEm = v) } }
        LabeledDecimalStepper(
            label = stringResource(R.string.settings_letter_spacing),
            value = s.letterSpacingPx,
            range = -0.5f..4.0f,
            step = 0.1f,
            decimals = 1,
            suffix = " px",
            icon = Icons.Outlined.FormatClear,
            inset = false,
        ) { v -> onUpdateSettings { it.copy(letterSpacingPx = v) } }
        LabeledStepper(
            label = stringResource(R.string.settings_first_indent),
            value = s.textIndentEm,
            range = 0..3,
            step = 1,
            suffix = "em",
            icon = Icons.Outlined.FormatIndentIncrease,
            inset = false,
        ) { v -> onUpdateSettings { it.copy(textIndentEm = v) } }
        // A menu like the font family, rather than a chip row: alignment is one choice
        // out of two, and chips made this row taller than every other one.
        val alignOptions = listOf(
            "justify" to R.string.settings_align_justify,
            "left" to R.string.settings_align_left,
        )
        SettingsRow(
            title = stringResource(R.string.settings_alignment),
            icon = Icons.Outlined.FormatAlignLeft,
            inset = false,
        ) {
            var alignMenuOpen by remember { mutableStateOf(false) }
            Box {
                TextButton(onClick = { alignMenuOpen = true }) {
                    MenuValueLabel(
                        stringResource(
                            alignOptions.firstOrNull { it.first == s.textAlignment }?.second
                                ?: R.string.settings_align_justify,
                        ),
                    )
                }
                DropdownMenu(
                    expanded = alignMenuOpen,
                    onDismissRequest = { alignMenuOpen = false },
                ) {
                    alignOptions.forEach { (id, lblRes) ->
                        DropdownMenuItem(
                            text = {
                                Text(
                                    stringResource(lblRes),
                                    fontWeight = if (s.textAlignment == id) FontWeight.SemiBold else FontWeight.Normal,
                                )
                            },
                            onClick = {
                                onUpdateSettings { it.copy(textAlignment = id) }
                                alignMenuOpen = false
                            },
                        )
                    }
                }
            }
        }
        SwitchRow(stringResource(R.string.settings_hyphenation), s.hyphenation, icon = Icons.Outlined.FormatClear, inset = false) { c -> onUpdateSettings { it.copy(hyphenation = c) } }
    }

    CollapsibleSection(
        carded = false,
        title = stringResource(R.string.settings_zh_conv),
        initiallyExpanded = s.chineseConversion != "none",
        icon = Icons.Outlined.Translate,
        summary = stringResource(
            when (s.chineseConversion) {
                "t2s" -> R.string.settings_zh_t2s
                "s2t" -> R.string.settings_zh_s2t
                else -> R.string.settings_zh_none
            },
        ),
    ) {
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

    CollapsibleSection(
        carded = false,
        title = stringResource(R.string.settings_page_numbering),
        initiallyExpanded = false,
        icon = Icons.Outlined.Numbers,
        summary = when {
            s.showHeader && s.showFooter -> stringResource(R.string.settings_summary_header_footer)
            s.showHeader -> stringResource(R.string.settings_summary_header_only)
            s.showFooter -> stringResource(R.string.settings_summary_footer_only)
            else -> stringResource(R.string.settings_summary_off)
        },
    ) {
        SwitchRow(stringResource(R.string.settings_show_header), s.showHeader, icon = Icons.Outlined.VerticalAlignTop, inset = false) { c -> onUpdateSettings { it.copy(showHeader = c) } }
        SwitchRow(stringResource(R.string.settings_show_footer), s.showFooter, icon = Icons.Outlined.VerticalAlignBottom, inset = false) { c -> onUpdateSettings { it.copy(showFooter = c) } }
        LabeledStepper(
            label = stringResource(R.string.settings_hf_font_size),
            value = s.headerFooterFontSizeSp.roundToInt(),
            range = 10..18,
            step = 1,
            suffix = "sp",
            icon = Icons.Outlined.FormatSize,
            inset = false,
        ) { v -> onUpdateSettings { it.copy(headerFooterFontSizeSp = v.toFloat()) } }
    }

    CollapsibleSection(
        carded = false,
        title = stringResource(R.string.settings_columns_writing),
        initiallyExpanded = s.columnMode == "double",
        icon = Icons.Outlined.ViewColumn,
        summary = stringResource(
            when (s.columnMode) {
                "single" -> R.string.settings_col_single
                "double" -> R.string.settings_col_double
                else -> R.string.settings_col_auto
            },
        ),
    ) {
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
    }

    // Chapter splitting is a TXT-only concern; the encoding picker is gone because
    // the format crate detects encoding per file.
    if (isTxt) {
        CollapsibleSection(
            carded = false,
            title = stringResource(R.string.settings_txt_chapter_split),
            initiallyExpanded = !txtCustomRegex.isNullOrBlank(),
            icon = Icons.Outlined.Segment,
            summary = stringResource(
                if (txtCustomRegex.isNullOrBlank()) R.string.settings_summary_default
                else R.string.settings_summary_custom,
            ),
        ) {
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

    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ColorModeRow(
    settings: ViewSettingsState,
    onUpdateSettings: ((ViewSettingsState) -> ViewSettingsState) -> Unit,
) {
    // Padding keeps the segmented control off the card's edges; it draws its own outline,
    // so it needs breathing room rather than a second surface.
    SingleChoiceSegmentedButtonRow(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 8.dp),
    ) {
        // Glyphs rather than words: the three choices are a visual preference, and the
        // icons read faster than the labels did. Each keeps its label as the segment's
        // accessibility description.
        val modes = listOf(
            Triple("system", Icons.Outlined.Contrast, R.string.settings_color_system),
            Triple("light", Icons.Outlined.LightMode, R.string.settings_color_light),
            Triple("dark", Icons.Outlined.DarkMode, R.string.settings_color_dark),
        )
        modes.forEachIndexed { index, (key, icon, labelRes) ->
            SegmentedButton(
                selected = settings.colorMode == key,
                onClick = { onUpdateSettings { it.copy(colorMode = key) } },
                shape = SegmentedButtonDefaults.itemShape(index = index, count = modes.size),
                label = {
                    Icon(
                        imageVector = icon,
                        contentDescription = stringResource(labelRes),
                        modifier = Modifier.size(18.dp),
                    )
                },
            )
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

    // Colour mode and the presets answer one question, so they share one card.
    SectionHeading(stringResource(R.string.settings_color_mode))
    SettingsCard {
    ColorModeRow(settings = s, onUpdateSettings = onUpdateSettings)
    CollapsibleSection(
        carded = false,
        title = stringResource(R.string.settings_themes),
        initiallyExpanded = s.lightThemePreset != "white" || s.darkThemePreset != "darkgray",
        icon = Icons.Outlined.Palette,
    ) {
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
}


@Composable
private fun CollapsibleSection(
    title: String,
    initiallyExpanded: Boolean = false,
    summary: String? = null,
    icon: ImageVector? = null,
    carded: Boolean = true,
    content: @Composable ColumnScope.() -> Unit,
) {
    var expanded by rememberSaveable(title, initiallyExpanded) { mutableStateOf(initiallyExpanded) }
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .then(
                if (carded) {
                    Modifier
                        .clip(RoundedCornerShape(10.dp))
                        .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.045f))
                } else {
                    Modifier
                },
            ),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clickable { expanded = !expanded }
                .padding(horizontal = 12.dp, vertical = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            // The glyph leads the title, as on every other row. Android puts the expand
            // chevron on the right, so a leading glyph does not repeat it the way it
            // would next to a leading chevron.
            if (icon != null) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp),
                    tint = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.55f),
                )
            }
            Text(
                title,
                style = MaterialTheme.typography.bodyLarge,
                color = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.weight(1f),
            )
            // The current value, so a folded row still says what is inside it.
            if (!expanded && !summary.isNullOrBlank()) {
                Text(
                    text = summary,
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.55f),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Icon(
                imageVector = if (expanded) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                contentDescription = null,
                modifier = Modifier.size(20.dp),
                tint = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.5f),
            )
        }
        if (expanded) {
            // The stack supplies the horizontal inset and the rows inside drop theirs, so
            // chips and other full-width children keep the card's margin while the row
            // glyphs still line up with the header's.
            Column(
                modifier = Modifier.padding(start = 12.dp, end = 12.dp, bottom = 10.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                content()
            }
        }
    }
}

/**
 * Second-level heading inside the sheet: colour mode, fonts, layout details.
 * Body colour and size made these indistinguishable from the controls they
 * label, so they carry weight, the primary tint and a little top space.
 */
@Composable
private fun SectionHeading(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.labelLarge,
        fontWeight = FontWeight.SemiBold,
        color = MaterialTheme.colorScheme.primary.copy(alpha = 0.9f),
        modifier = Modifier.padding(top = 6.dp),
    )
}

/**
 * Discrete dp values deserve a stepper, not a full-width slider: four margins as sliders
 * were four identical 16dp tracks competing for attention.
 */
@Composable
private fun LabeledStepper(
    label: String,
    value: Int,
    range: IntRange,
    step: Int = 4,
    suffix: String = "dp",
    icon: ImageVector? = null,
    inset: Boolean = true,
    onChange: (Int) -> Unit,
) {
    FloatingStepper(
        label = label,
        valueText = "$value $suffix",
        icon = icon,
        inset = inset,
        canDec = value > range.first,
        canInc = value < range.last,
        onDec = { onChange(snapToStep(value - step, range, step)) },
        onInc = { onChange(snapToStep(value + step, range, step)) },
    )
}

/**
 * Defaults such as 12dp are not multiples of the step, so a plain +/- would walk
 * 12, 16, 20 or 12, 8, 4 depending on history. Snap to the step grid instead.
 */
private fun snapToStep(next: Int, range: IntRange, step: Int): Int =
    (next / step * step).coerceIn(range.first, range.last)

/**
 * Stepper for values with decimals. [decimals] drives both rounding and how the
 * number is printed, so 1.55 and 0.2 never render as 1.6 or 0.20000001.
 */
@Composable
private fun LabeledDecimalStepper(
    label: String,
    value: Float,
    range: ClosedFloatingPointRange<Float>,
    step: Float,
    decimals: Int,
    suffix: String,
    icon: ImageVector? = null,
    inset: Boolean = true,
    onChange: (Float) -> Unit,
) {
    val factor = if (decimals == 1) 10f else 100f
    val snapped = (value * factor).roundToInt() / factor
    val fmt = "%.${decimals}f"
    FloatingStepper(
        label = label,
        valueText = String.format(Locale.US, fmt, snapped) + suffix,
        icon = icon,
        inset = inset,
        canDec = snapped > range.start,
        canInc = snapped < range.endInclusive,
        onDec = {
            val next = ((snapped - step) * factor).roundToInt() / factor
            onChange(next.coerceIn(range.start, range.endInclusive))
        },
        onInc = {
            val next = ((snapped + step) * factor).roundToInt() / factor
            onChange(next.coerceIn(range.start, range.endInclusive))
        },
    )
}

@Composable
private fun FloatingStepper(
    label: String,
    valueText: String,
    canDec: Boolean,
    canInc: Boolean,
    icon: ImageVector? = null,
    inset: Boolean = true,
    onDec: () -> Unit,
    onInc: () -> Unit,
) {
    SettingsRow(title = label, icon = icon, inset = inset) {
        StepperButton(symbol = "\u2212", enabled = canDec, onClick = onDec)
        Text(
            valueText,
            style = MaterialTheme.typography.bodyMedium,
            fontWeight = FontWeight.SemiBold,
            textAlign = TextAlign.Center,
            modifier = Modifier.widthIn(min = 64.dp),
        )
        StepperButton(symbol = "+", enabled = canInc, onClick = onInc)
    }
}

@Composable
private fun StepperButton(symbol: String, enabled: Boolean, onClick: () -> Unit) {
    val alpha = if (enabled) 1f else 0.3f
    Box(
        modifier = Modifier
            .size(32.dp)
            .clip(CircleShape)
            .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.06f))
            .clickable(enabled = enabled, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = symbol,
            style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.onSurface.copy(alpha = alpha),
        )
    }
}

@Composable
private fun SwitchRow(
    label: String,
    checked: Boolean,
    icon: ImageVector? = null,
    inset: Boolean = true,
    onCheckedChange: (Boolean) -> Unit,
) {
    SettingsRow(title = label, icon = icon, inset = inset) {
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

