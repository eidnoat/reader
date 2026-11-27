package com.eidnoat.reader.tts

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.eidnoat.reader.core.ReaderCoreHolder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.TtsVoiceDto
import kotlin.math.roundToInt

private val VOICE_GROUPS = listOf("全部", "中文", "English", "日韩", "其他")

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun TtsPanel(
    bookId: String,
    bookTitle: String,
    section: Int,
    onDismiss: () -> Unit,
) {
    val ctx = LocalContext.current
    val st by TtsPlayer.state.collectAsState()
    var settings by remember { mutableStateOf(TtsPlayer.loadSettings(ctx)) }
    var voices by remember { mutableStateOf<List<TtsVoiceDto>>(emptyList()) }
    var selectedGroup by remember { mutableStateOf("全部") }
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    LaunchedEffect(Unit) {
        voices = withContext(Dispatchers.IO) {
            runCatching { ReaderCoreHolder.engine().ttsListVoices() }.getOrDefault(emptyList())
        }
    }

    val filteredVoices = remember(voices, selectedGroup) {
        if (selectedGroup == "全部") voices
        else voices.filter { voiceLocaleGroup(it.lang) == selectedGroup }
    }

    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = sheetState) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .windowInsetsPadding(WindowInsets.navigationBars)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp)
                .padding(bottom = 20.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("语音朗读 (Edge TTS)", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                TextButton(onClick = onDismiss) { Text("关闭") }
            }

            val status = when {
                st.error != null && !st.active -> "错误: ${st.error}"
                st.previewing -> "正在试听…"
                st.active && st.preparing -> "正在合成语音…"
                st.active -> "第 ${st.section + 1} 节 · ${st.sentence + 1}/${st.total}：${st.currentText}"
                else -> "未在朗读"
            }
            Text(status, style = MaterialTheme.typography.bodySmall, maxLines = 3)

            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = {
                    TtsPlayer.saveSettings(ctx, settings)
                    TtsPlayer.start(ctx, bookId, bookTitle, section, settings)
                }) { Text(if (st.active) "从本页重读" else "开始朗读") }
                if (st.active) {
                    OutlinedButton(onClick = TtsPlayer::togglePause) {
                        Text(if (st.playing) "暂停" else "继续")
                    }
                    OutlinedButton(onClick = { TtsPlayer.stop(ctx) }) { Text("停止") }
                }
            }
            if (st.active) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    TextButton(onClick = TtsPlayer::prevSentence) { Text("上一句") }
                    TextButton(onClick = TtsPlayer::nextSentence) { Text("下一句") }
                }
            }

            HorizontalDivider()
            val rateDisplay = (settings.rate * 100.0).roundToInt() / 100.0
            Text("语速 ${rateDisplay}x（本地实时变速）", style = MaterialTheme.typography.labelLarge)
            Slider(
                value = settings.rate.toFloat(),
                onValueChange = { v ->
                    val stepped = ((v * 20).roundToInt() / 20.0)
                    settings = settings.copy(rate = clampTtsRate(stepped))
                    TtsPlayer.setPlaybackSpeed(ctx, settings.rate)
                },
                valueRange = MIN_TTS_RATE.toFloat()..MAX_TTS_RATE.toFloat(),
                onValueChangeFinished = { TtsPlayer.saveSettings(ctx, settings) },
            )

            Text("睡眠定时", style = MaterialTheme.typography.labelLarge)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                SLEEP_TIMER_OPTIONS.forEach { (key, label) ->
                    val chipLabel = if (key == st.sleepMode && st.sleepRemainingMs != null) {
                        "$label (${formatRemainingTimer(st.sleepRemainingMs ?: 0L)})"
                    } else {
                        label
                    }
                    FilterChip(
                        selected = st.sleepMode == key,
                        onClick = { TtsPlayer.setSleepTimer(key) },
                        label = { Text(chipLabel) },
                    )
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("音色列表", style = MaterialTheme.typography.labelLarge)
                TextButton(
                    enabled = !st.active && !st.previewing,
                    onClick = { TtsPlayer.previewVoice(ctx, settings.voiceId, settings.lang) },
                ) { Text(if (st.previewing) "试听中…" else "试听") }
            }

            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                VOICE_GROUPS.forEach { grp ->
                    FilterChip(
                        selected = selectedGroup == grp,
                        onClick = { selectedGroup = grp },
                        label = { Text(grp) },
                    )
                }
            }

            LazyColumn(modifier = Modifier.heightIn(max = 200.dp)) {
                items(filteredVoices, key = { it.id }) { v ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable {
                                settings = settings.copy(voiceId = v.id, lang = v.lang)
                                TtsPlayer.saveSettings(ctx, settings)
                            }
                            .padding(vertical = 4.dp),
                    ) {
                        RadioButton(selected = settings.voiceId == v.id, onClick = null)
                        Text(
                            "${v.name} · ${v.localeDisplay} · ${v.gender}",
                            modifier = Modifier.padding(start = 8.dp),
                            style = MaterialTheme.typography.bodyMedium,
                        )
                    }
                }
            }
        }
    }
}
