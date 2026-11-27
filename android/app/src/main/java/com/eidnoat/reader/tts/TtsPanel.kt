package com.eidnoat.reader.tts

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import androidx.compose.ui.unit.dp
import com.eidnoat.reader.core.ReaderCoreHolder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.TtsVoiceDto
import kotlin.math.roundToInt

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

    LaunchedEffect(Unit) {
        voices = withContext(Dispatchers.IO) {
            runCatching { ReaderCoreHolder.engine().ttsListVoices() }.getOrDefault(emptyList())
        }
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("语音朗读 (Microsoft Edge TTS)") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                val status = when {
                    st.error != null && !st.active -> "错误: ${st.error}"
                    st.active && st.preparing -> "正在合成语音…"
                    st.active -> "第 ${st.section + 1} 节 · ${st.sentence + 1}/${st.total}\n${st.currentText}"
                    else -> "未在朗读"
                }
                Text(status, style = MaterialTheme.typography.bodySmall, maxLines = 4)
                Text("语速 ${((settings.rate * 100).roundToInt() / 100.0)}x", style = MaterialTheme.typography.labelLarge)
                Slider(
                    value = settings.rate.toFloat(),
                    onValueChange = { v -> settings = settings.copy(rate = (v * 20).roundToInt() / 20.0) },
                    valueRange = 0.5f..2.0f,
                    onValueChangeFinished = { TtsPlayer.saveSettings(ctx, settings) },
                )
                Text("声音", style = MaterialTheme.typography.labelLarge)
                LazyColumn(modifier = Modifier.heightIn(max = 220.dp)) {
                    items(voices, key = { it.id }) { v ->
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable {
                                    settings = settings.copy(voiceId = v.id, lang = v.lang)
                                    TtsPlayer.saveSettings(ctx, settings)
                                },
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
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(onClick = {
                        TtsPlayer.saveSettings(ctx, settings)
                        TtsPlayer.start(ctx, bookId, bookTitle, section, settings)
                    }) { Text(if (st.active) "从当前位置重读" else "开始朗读") }
                    if (st.active) {
                        OutlinedButton(onClick = { TtsPlayer.togglePause() }) {
                            Text(if (st.playing) "暂停" else "继续")
                        }
                        OutlinedButton(onClick = { TtsPlayer.stop(ctx) }) { Text("停止") }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("关闭") } },
    )
}
