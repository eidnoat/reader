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
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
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
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import java.util.Locale
import java.util.UUID
import kotlin.math.roundToInt

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReaderSettingsPanel(
    state: ReaderUiState,
    isTabletDocked: Boolean,
    onUpdateSettings: ((ViewSettingsState) -> ViewSettingsState) -> Unit,
    onEnableBookOverride: (Boolean) -> Unit,
    onImportCustomAsset: (String, Uri) -> Unit,
    onDeleteCustomAsset: (uniffi.reader_ffi.CustomAssetDto) -> Unit,
    onTxtEncodingChange: (String) -> Unit,
    onTxtReindexRegex: (String?) -> Unit,
    onTogglePdfFitWidth: () -> Unit,
    onTogglePdfKeepCover: () -> Unit,
    onDismiss: () -> Unit,
) {
    if (isTabletDocked) {
        Surface(
            tonalElevation = 3.dp,
            shadowElevation = 6.dp,
            modifier = Modifier
                .width(360.dp)
                .fillMaxHeight()
                .windowInsetsPadding(androidx.compose.foundation.layout.WindowInsets.safeDrawing)
                .padding(top = 12.dp, bottom = 12.dp, end = 12.dp)
                .clip(RoundedCornerShape(16.dp)),
        ) {
            SettingsPanelBody(
                state = state,
                isTabletDocked = true,
                onUpdateSettings = onUpdateSettings,
                onEnableBookOverride = onEnableBookOverride,
                onImportCustomAsset = onImportCustomAsset,
                onDeleteCustomAsset = onDeleteCustomAsset,
                onTxtEncodingChange = onTxtEncodingChange,
                onTxtReindexRegex = onTxtReindexRegex,
                onTogglePdfFitWidth = onTogglePdfFitWidth,
                onTogglePdfKeepCover = onTogglePdfKeepCover,
                onDismiss = onDismiss,
            )
        }
    } else {
        val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = false)
        ModalBottomSheet(onDismissRequest = onDismiss, sheetState = sheetState) {
            SettingsPanelBody(
                state = state,
                isTabletDocked = false,
                onUpdateSettings = onUpdateSettings,
                onEnableBookOverride = onEnableBookOverride,
                onImportCustomAsset = onImportCustomAsset,
                onDeleteCustomAsset = onDeleteCustomAsset,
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
private fun SettingsPanelBody(
    state: ReaderUiState,
    isTabletDocked: Boolean,
    onUpdateSettings: ((ViewSettingsState) -> ViewSettingsState) -> Unit,
    onEnableBookOverride: (Boolean) -> Unit,
    onImportCustomAsset: (String, Uri) -> Unit,
    onDeleteCustomAsset: (uniffi.reader_ffi.CustomAssetDto) -> Unit,
    onTxtEncodingChange: (String) -> Unit,
    onTxtReindexRegex: (String?) -> Unit,
    onTogglePdfFitWidth: () -> Unit,
    onTogglePdfKeepCover: () -> Unit,
    onDismiss: (() -> Unit)?,
) {
    var selectedTab by remember { mutableIntStateOf(0) }
    val tabs = listOf("排版", "主题", "版面", "交互")
    val isPdf = state.book?.format.equals("PDF", ignoreCase = true)
    val isTxt = state.book?.format.equals("TXT", ignoreCase = true)

    Column(
        modifier = if (isTabletDocked) {
            Modifier.fillMaxWidth().fillMaxHeight()
        } else {
            Modifier.fillMaxWidth().heightIn(max = 520.dp)
        },
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                FilterChip(
                    selected = !state.hasBookOverride,
                    onClick = { if (state.hasBookOverride) onEnableBookOverride(false) },
                    label = { Text(if (state.isTablet) "平板全局" else "手机全局") },
                )
                FilterChip(
                    selected = state.hasBookOverride,
                    onClick = { if (!state.hasBookOverride) onEnableBookOverride(true) },
                    label = { Text("仅本书设置") },
                )
            }
            if (onDismiss != null) {
                IconButton(onClick = onDismiss) {
                    Icon(Icons.Outlined.Close, contentDescription = "关闭设置")
                }
            }
        }

        TabRow(selectedTabIndex = selectedTab) {
            tabs.forEachIndexed { idx, title ->
                Tab(
                    selected = selectedTab == idx,
                    onClick = { selectedTab = idx },
                    text = { Text(title) },
                )
            }
        }

        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            when (selectedTab) {
                0 -> TypographyTab(
                    state = state,
                    isTxt = isTxt,
                    isPdf = isPdf,
                    onUpdateSettings = onUpdateSettings,
                    onImportCustomAsset = onImportCustomAsset,
                    onDeleteCustomAsset = onDeleteCustomAsset,
                    onTxtEncodingChange = onTxtEncodingChange,
                    onTxtReindexRegex = onTxtReindexRegex,
                )
                1 -> ThemeTab(
                    state = state,
                    onUpdateSettings = onUpdateSettings,
                    onImportCustomAsset = onImportCustomAsset,
                )
                2 -> LayoutTab(
                    state = state,
                    isPdf = isPdf,
                    onUpdateSettings = onUpdateSettings,
                    onTogglePdfFitWidth = onTogglePdfFitWidth,
                    onTogglePdfKeepCover = onTogglePdfKeepCover,
                )
                3 -> InteractionTab(
                    state = state,
                    onUpdateSettings = onUpdateSettings,
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TypographyTab(
    state: ReaderUiState,
    isTxt: Boolean,
    isPdf: Boolean,
    onUpdateSettings: ((ViewSettingsState) -> ViewSettingsState) -> Unit,
    onImportCustomAsset: (String, Uri) -> Unit,
    onDeleteCustomAsset: (uniffi.reader_ffi.CustomAssetDto) -> Unit,
    onTxtEncodingChange: (String) -> Unit,
    onTxtReindexRegex: (String?) -> Unit,
) {
    val s = state.settings
    val fontPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) onImportCustomAsset("font", uri)
    }

    if (isPdf) {
        Text("PDF 为固定版式文档，字排选项仅适用于 TXT / EPUB。", style = MaterialTheme.typography.bodySmall)
        return
    }

    Text("字体与导入字体", style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        listOf("serif" to "系统衬线", "sans-serif" to "无衬线", "monospace" to "等宽").forEach { (id, lbl) ->
            FilterChip(
                selected = s.customFontId == null && s.fontFamily == id,
                onClick = { onUpdateSettings { it.copy(customFontId = null, fontFamily = id) } },
                label = { Text(lbl) },
            )
        }
        state.customFonts.forEach { font ->
            FilterChip(
                selected = s.customFontId == font.assetId,
                onClick = { onUpdateSettings { it.copy(customFontId = font.assetId) } },
                label = { Text(font.name) },
                trailingIcon = {
                    Icon(
                        Icons.Outlined.Close,
                        contentDescription = "删除字体",
                        modifier = Modifier
                            .size(16.dp)
                            .clickable { onDeleteCustomAsset(font) },
                    )
                },
            )
        }
        OutlinedButton(onClick = { fontPicker.launch(arrayOf("font/*", "*/*")) }) {
            Icon(Icons.Outlined.Add, contentDescription = null, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(4.dp))
            Text("导入字体")
        }
    }

    LabeledSlider("字号", "${s.fontSizeSp.roundToInt()} sp", s.fontSizeSp, 12f..40f) { v ->
        onUpdateSettings { it.copy(fontSizeSp = v.roundToInt().toFloat()) }
    }
    Text("字重", style = MaterialTheme.typography.labelMedium)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        listOf(300, 400, 500, 600, 700).forEach { w ->
            FilterChip(
                selected = s.fontWeight == w,
                onClick = { onUpdateSettings { it.copy(fontWeight = w) } },
                label = { Text("$w") },
            )
        }
    }
    LabeledSlider("行高", String.format(Locale.US, "%.2f", s.lineHeight), s.lineHeight, 1.1f..2.4f) { v ->
        onUpdateSettings { it.copy(lineHeight = (v * 20).roundToInt() / 20f) }
    }
    LabeledSlider("段距", String.format(Locale.US, "%.1f em", s.paragraphSpacingEm), s.paragraphSpacingEm, 0f..2.0f) { v ->
        onUpdateSettings { it.copy(paragraphSpacingEm = (v * 10).roundToInt() / 10f) }
    }
    LabeledSlider("字间距", String.format(Locale.US, "%.1f px", s.letterSpacingPx), s.letterSpacingPx, -0.5f..4.0f) { v ->
        onUpdateSettings { it.copy(letterSpacingPx = (v * 10).roundToInt() / 10f) }
    }
    Text("首行缩进", style = MaterialTheme.typography.labelMedium)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        (0..3).forEach { em ->
            FilterChip(
                selected = s.textIndentEm == em,
                onClick = { onUpdateSettings { it.copy(textIndentEm = em) } },
                label = { Text("${em}em") },
            )
        }
    }
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        FilterChip(
            selected = s.textAlignment == "justify",
            onClick = { onUpdateSettings { it.copy(textAlignment = "justify") } },
            label = { Text("两端对齐") },
        )
        FilterChip(
            selected = s.textAlignment == "left",
            onClick = { onUpdateSettings { it.copy(textAlignment = "left") } },
            label = { Text("左对齐") },
        )
    }
    SwitchRow("英文连字符 (Hyphens)", s.hyphenation) { c -> onUpdateSettings { it.copy(hyphenation = c) } }

    Text("简繁转换", style = MaterialTheme.typography.labelMedium)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        listOf("none" to "原样", "t2s" to "繁转简", "s2t" to "简转繁").forEach { (k, l) ->
            FilterChip(
                selected = s.chineseConversion == k,
                onClick = { onUpdateSettings { it.copy(chineseConversion = k) } },
                label = { Text(l) },
            )
        }
    }

    if (!isTxt) {
        HorizontalDivider()
        Text("EPUB 原书样式覆盖", style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold)
        SwitchRow("覆盖原书字体", s.overrideBookFont) { c -> onUpdateSettings { it.copy(overrideBookFont = c) } }
        SwitchRow("覆盖原书行距/段落排版", s.overrideBookLayout) { c -> onUpdateSettings { it.copy(overrideBookLayout = c) } }
        SwitchRow("覆盖原书颜色", s.overrideBookColor) { c -> onUpdateSettings { it.copy(overrideBookColor = c) } }
    } else {
        HorizontalDivider()
        Text("TXT 编码 (${state.txtEncoding})", style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            listOf("UTF-8", "GB18030", "Big5", "Shift_JIS", "UTF-16LE").forEach { enc ->
                FilterChip(
                    selected = state.txtEncoding.equals(enc, ignoreCase = true),
                    onClick = { onTxtEncodingChange(enc) },
                    label = { Text(enc) },
                )
            }
        }
        var regexInput by remember(state.txtCustomRegex) { mutableStateOf(state.txtCustomRegex.orEmpty()) }
        OutlinedTextField(
            value = regexInput,
            onValueChange = { regexInput = it },
            label = { Text("自定义分章正则（留空使用内置规则）") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        Button(onClick = { onTxtReindexRegex(regexInput) }) {
            Text("应用并重新分章")
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ThemeTab(
    state: ReaderUiState,
    onUpdateSettings: ((ViewSettingsState) -> ViewSettingsState) -> Unit,
    onImportCustomAsset: (String, Uri) -> Unit,
) {
    val s = state.settings
    var showCustomThemeDialog by remember { mutableStateOf(false) }
    val texPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) onImportCustomAsset("texture", uri)
    }

    Text("色彩模式", style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        listOf("system" to "跟随系统", "light" to "浅色", "dark" to "深色", "oled" to "OLED黑").forEach { (k, l) ->
            FilterChip(
                selected = s.colorMode == k,
                onClick = { onUpdateSettings { it.copy(colorMode = k) } },
                label = { Text(l) },
            )
        }
    }

    Text("精选主题与自定义主题", style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        BUILTIN_THEME_PRESETS.forEach { preset ->
            val selected = s.themePreset == preset.id
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                modifier = Modifier.clickable {
                    onUpdateSettings {
                        it.copy(
                            themePreset = preset.id,
                            activeCustomThemeId = null,
                            colorMode = if (preset.isDark) "dark" else "light",
                        )
                    }
                },
            ) {
                Box(
                    modifier = Modifier
                        .size(40.dp)
                        .clip(CircleShape)
                        .background(parseHexColor(preset.bgHex))
                        .border(
                            width = if (selected) 3.dp else 1.dp,
                            color = if (selected) MaterialTheme.colorScheme.primary else Color.Gray,
                            shape = CircleShape,
                        ),
                    contentAlignment = Alignment.Center,
                ) {
                    Text("Aa", color = parseHexColor(preset.fgHex), style = MaterialTheme.typography.labelMedium)
                }
                Text(preset.name, style = MaterialTheme.typography.labelSmall)
            }
        }
        s.customThemes.forEach { ct ->
            val selected = s.themePreset == "custom" && s.activeCustomThemeId == ct.id
            FilterChip(
                selected = selected,
                onClick = {
                    onUpdateSettings {
                        it.copy(
                            themePreset = "custom",
                            activeCustomThemeId = ct.id,
                            colorMode = if (ct.isDark) "dark" else "light",
                        )
                    }
                },
                label = { Text(ct.name) },
            )
        }
        OutlinedButton(onClick = { showCustomThemeDialog = true }) {
            Icon(Icons.Outlined.Add, contentDescription = null, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(4.dp))
            Text("新建主题")
        }
    }

    SwitchRow("夜间柔光降低图片亮度", s.dimImagesInDark) { c -> onUpdateSettings { it.copy(dimImagesInDark = c) } }
    SwitchRow("透明底图夜间反色", s.invertTransparentImagesInDark) { c ->
        onUpdateSettings { it.copy(invertTransparentImagesInDark = c) }
    }

    Text("纸张背景纹理", style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        listOf("none" to "无", "paper-warm" to "暖纹纸", "linen" to "布纹", "kraft" to "牛皮纸").forEach { (id, label) ->
            FilterChip(
                selected = s.backgroundTextureId == id,
                onClick = { onUpdateSettings { it.copy(backgroundTextureId = id) } },
                label = { Text(label) },
            )
        }
        state.customTextures.forEach { tex ->
            FilterChip(
                selected = s.backgroundTextureId == tex.assetId,
                onClick = { onUpdateSettings { it.copy(backgroundTextureId = tex.assetId) } },
                label = { Text(tex.name) },
            )
        }
        OutlinedButton(onClick = { texPicker.launch(arrayOf("image/*")) }) {
            Text("自定义底图")
        }
    }
    if (s.backgroundTextureId != "none") {
        LabeledSlider(
            "纹理不透明度",
            "${(s.backgroundTextureOpacity * 100).roundToInt()}%",
            s.backgroundTextureOpacity,
            0.05f..1.0f,
        ) { v -> onUpdateSettings { it.copy(backgroundTextureOpacity = v) } }
    }

    if (showCustomThemeDialog) {
        CustomThemeCreatorDialog(
            onDismiss = { showCustomThemeDialog = false },
            onCreate = { item ->
                showCustomThemeDialog = false
                onUpdateSettings {
                    it.copy(
                        customThemes = it.customThemes + item,
                        themePreset = "custom",
                        activeCustomThemeId = item.id,
                        colorMode = if (item.isDark) "dark" else "light",
                    )
                }
            },
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun LayoutTab(
    state: ReaderUiState,
    isPdf: Boolean,
    onUpdateSettings: ((ViewSettingsState) -> ViewSettingsState) -> Unit,
    onTogglePdfFitWidth: () -> Unit,
    onTogglePdfKeepCover: () -> Unit,
) {
    val s = state.settings
    Text("阅读流与翻页", style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        FilterChip(
            selected = s.readingFlow == "paginated",
            onClick = { onUpdateSettings { it.copy(readingFlow = "paginated") } },
            label = { Text("左右分页") },
        )
        FilterChip(
            selected = s.readingFlow == "scrolled",
            onClick = { onUpdateSettings { it.copy(readingFlow = "scrolled") } },
            label = { Text("上下滚动") },
        )
    }

    if (isPdf) {
        SwitchRow("适配屏幕宽度", state.pdfFitWidth) { onTogglePdfFitWidth() }
        SwitchRow("双页对开保持首页封面单页", state.pdfKeepCoverSpread) { onTogglePdfKeepCover() }
    } else {
        Text("翻页动画", style = MaterialTheme.typography.labelMedium)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf("push" to "平移", "slide" to "覆盖", "curl" to "仿真", "none" to "无").forEach { (k, l) ->
                FilterChip(
                    selected = s.pageTurnAnimation == k,
                    onClick = { onUpdateSettings { it.copy(pageTurnAnimation = k) } },
                    label = { Text(l) },
                )
            }
        }

        Text("分栏与排版方向", style = MaterialTheme.typography.labelMedium)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf("auto" to "横屏自动双栏", "single" to "单栏", "double" to "双栏").forEach { (k, l) ->
                FilterChip(
                    selected = s.columnMode == k,
                    onClick = { onUpdateSettings { it.copy(columnMode = k) } },
                    label = { Text(l) },
                )
            }
        }
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf("auto" to "横排自适应", "horizontal-tb" to "强制横排", "vertical-rl" to "传统竖排").forEach { (k, l) ->
                FilterChip(
                    selected = s.writingMode == k,
                    onClick = { onUpdateSettings { it.copy(writingMode = k) } },
                    label = { Text(l) },
                )
            }
        }

        LabeledSlider("中栏间距", "${s.columnGapDp} dp", s.columnGapDp.toFloat(), 12f..72f) { v ->
            onUpdateSettings { it.copy(columnGapDp = v.roundToInt()) }
        }
        LabeledSlider("最大行宽", "${s.maxLineWidthDp} dp", s.maxLineWidthDp.toFloat(), 480f..1080f) { v ->
            onUpdateSettings { it.copy(maxLineWidthDp = v.roundToInt()) }
        }

        Text("页边距 (上/下/左/右)", style = MaterialTheme.typography.labelMedium)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            FilterChip(
                selected = false,
                onClick = { onUpdateSettings { it.copy(marginTopDp = 16, marginBottomDp = 16, marginLeftDp = 12, marginRightDp = 12) } },
                label = { Text("紧凑") },
            )
            FilterChip(
                selected = false,
                onClick = { onUpdateSettings { it.copy(marginTopDp = 28, marginBottomDp = 24, marginLeftDp = 18, marginRightDp = 18) } },
                label = { Text("标准") },
            )
            FilterChip(
                selected = false,
                onClick = { onUpdateSettings { it.copy(marginTopDp = 44, marginBottomDp = 36, marginLeftDp = 34, marginRightDp = 34) } },
                label = { Text("宽松") },
            )
        }
        LabeledSlider("上边距", "${s.marginTopDp} dp", s.marginTopDp.toFloat(), 8f..72f) { v ->
            onUpdateSettings { it.copy(marginTopDp = v.roundToInt()) }
        }
        LabeledSlider("下边距", "${s.marginBottomDp} dp", s.marginBottomDp.toFloat(), 8f..72f) { v ->
            onUpdateSettings { it.copy(marginBottomDp = v.roundToInt()) }
        }
        LabeledSlider("左边距", "${s.marginLeftDp} dp", s.marginLeftDp.toFloat(), 8f..72f) { v ->
            onUpdateSettings { it.copy(marginLeftDp = v.roundToInt()) }
        }
        LabeledSlider("右边距", "${s.marginRightDp} dp", s.marginRightDp.toFloat(), 8f..72f) { v ->
            onUpdateSettings { it.copy(marginRightDp = v.roundToInt()) }
        }
    }

    HorizontalDivider()
    Text("页眉与页脚信息", style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold)
    SwitchRow("显示页眉（书名/章节）", s.showHeader) { c -> onUpdateSettings { it.copy(showHeader = c) } }
    SwitchRow("显示页脚（进度/时间/电量）", s.showFooter) { c -> onUpdateSettings { it.copy(showFooter = c) } }
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        listOf("percentage" to "百分比", "fraction" to "页码分数", "remainingpages" to "剩余页").forEach { (k, l) ->
            FilterChip(
                selected = s.progressDisplayStyle == k,
                onClick = { onUpdateSettings { it.copy(progressDisplayStyle = k) } },
                label = { Text(l) },
            )
        }
    }
    SwitchRow("页脚显示时钟", s.showClock) { c -> onUpdateSettings { it.copy(showClock = c) } }
    SwitchRow("页脚显示电量", s.showBattery) { c -> onUpdateSettings { it.copy(showBattery = c) } }
    LabeledSlider("页眉页脚字号", "${s.headerFooterFontSizeSp.roundToInt()} sp", s.headerFooterFontSizeSp, 10f..18f) { v ->
        onUpdateSettings { it.copy(headerFooterFontSizeSp = v.roundToInt().toFloat()) }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun InteractionTab(
    state: ReaderUiState,
    onUpdateSettings: ((ViewSettingsState) -> ViewSettingsState) -> Unit,
) {
    val s = state.settings
    Text("点击翻页热区", style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        listOf("threezone" to "左前/中菜单/右后", "fullscreennext" to "全屏点按下一页", "swapped" to "左右互换").forEach { (k, l) ->
            FilterChip(
                selected = s.tapZoneMode == k,
                onClick = { onUpdateSettings { it.copy(tapZoneMode = k) } },
                label = { Text(l) },
            )
        }
    }
    SwitchRow("音量键上下翻页", s.volumeKeysToFlip) { c -> onUpdateSettings { it.copy(volumeKeysToFlip = c) } }
    SwitchRow("屏幕左侧上下滑动调节亮度", s.leftEdgeBrightnessGesture) { c ->
        onUpdateSettings { it.copy(leftEdgeBrightnessGesture = c) }
    }
    SwitchRow("阅读时保持屏幕常亮", s.keepScreenOn) { c -> onUpdateSettings { it.copy(keepScreenOn = c) } }

    Text("屏幕方向锁定", style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        listOf("auto" to "跟随系统", "portrait" to "锁定竖屏", "landscape" to "锁定横屏").forEach { (k, l) ->
            FilterChip(
                selected = s.orientationLock == k,
                onClick = { onUpdateSettings { it.copy(orientationLock = k) } },
                label = { Text(l) },
            )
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
            Text(valueText, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary)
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

@Composable
private fun CustomThemeCreatorDialog(
    onDismiss: () -> Unit,
    onCreate: (CustomThemeItem) -> Unit,
) {
    var name by remember { mutableStateOf("护眼自定义") }
    var bgHex by remember { mutableStateOf("#F2EAD8") }
    var fgHex by remember { mutableStateOf("#2E261E") }
    var accentHex by remember { mutableStateOf("#FF7F00") }
    var isDark by remember { mutableStateOf(false) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("创建自定义主题") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(value = name, onValueChange = { name = it }, label = { Text("主题名称") }, singleLine = true)
                OutlinedTextField(value = bgHex, onValueChange = { bgHex = it }, label = { Text("背景色 Hex") }, singleLine = true)
                OutlinedTextField(value = fgHex, onValueChange = { fgHex = it }, label = { Text("文字色 Hex") }, singleLine = true)
                OutlinedTextField(value = accentHex, onValueChange = { accentHex = it }, label = { Text("强调色 Hex") }, singleLine = true)
                SwitchRow("属于深色模式", isDark) { isDark = it }
            }
        },
        confirmButton = {
            Button(
                onClick = {
                    onCreate(
                        CustomThemeItem(
                            id = UUID.randomUUID().toString().take(8),
                            name = name.trim().ifEmpty { "自定义" },
                            backgroundHex = bgHex.trim(),
                            textHex = fgHex.trim(),
                            accentHex = accentHex.trim(),
                            isDark = isDark,
                        ),
                    )
                },
            ) {
                Text("保存")
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
    )
}

fun parseHexColor(hex: String, fallback: Color = Color(0xFFF6EFE1)): Color =
    runCatching { Color(android.graphics.Color.parseColor(hex.trim())) }.getOrDefault(fallback)
