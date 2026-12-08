package com.eidnoat.reader.tts

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.core.content.ContextCompat
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.MyLocation
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Stop
import androidx.compose.material.icons.rounded.VolumeUp
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.eidnoat.reader.R
import com.eidnoat.reader.core.ReaderCoreHolder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.TtsVoiceDto
import kotlin.math.roundToInt

private val VOICE_GROUP_KEYS = listOf(
    "all" to R.string.tts_voice_group_all,
    "中文" to R.string.tts_voice_group_zh,
    "English" to R.string.tts_voice_group_en,
    "日韩" to R.string.tts_voice_group_jk,
    "其他" to R.string.tts_voice_group_other,
)

@Composable
private fun sleepTimerLabel(key: String): String = when (key) {
    "15m" -> stringResource(R.string.tts_sleep_15m)
    "30m" -> stringResource(R.string.tts_sleep_30m)
    "60m" -> stringResource(R.string.tts_sleep_60m)
    "chapter" -> stringResource(R.string.tts_sleep_chapter)
    else -> stringResource(R.string.tts_sleep_off)
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun TtsPanel(
    bookId: String,
    bookTitle: String,
    section: Int,
    containerColor: Color = MaterialTheme.colorScheme.surface,
    contentColor: Color = MaterialTheme.colorScheme.onSurface,
    onStartFromCurrentPage: (TtsSettings) -> Unit = {},
    onLocateReadingPosition: () -> Unit = {},
    onDismiss: () -> Unit,
) {
    val ctx = LocalContext.current
    val st by TtsPlayer.state.collectAsState()
    var settings by remember { mutableStateOf(TtsPlayer.loadSettings(ctx)) }
    var voices by remember { mutableStateOf<List<TtsVoiceDto>>(emptyList()) }
    var selectedGroup by remember { mutableStateOf("all") }
    var promptedNotificationPerm by remember { mutableStateOf(false) }
    val notifPermLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission(),
    ) {}
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = false)

    LaunchedEffect(bookId) {
        val loaded = withContext(Dispatchers.IO) {
            val bookSettings = TtsPlayer.loadBookSettings(ctx, bookId)
            val voiceList = runCatching { ReaderCoreHolder.engine().ttsListVoices() }.getOrDefault(emptyList())
            bookSettings to voiceList
        }
        val activeForBook = st.active && st.bookId == bookId
        settings = if (activeForBook) loaded.first.copy(rate = st.rate) else loaded.first
        voices = loaded.second
    }

    val filteredVoices = remember(voices, selectedGroup) {
        if (selectedGroup == "all") voices
        else voices.filter { voiceLocaleGroup(it.lang) == selectedGroup }
    }

    val status = when {
        st.error != null && !st.active -> stringResource(R.string.tts_error_fmt, st.error.orEmpty())
        st.previewing -> stringResource(R.string.tts_previewing)
        st.active && st.preparing -> stringResource(R.string.tts_synthesizing)
        st.active -> "${stringResource(R.string.tts_minibar_reading_sec_fmt, st.section + 1)} · ${st.sentence + 1}/${st.total.coerceAtLeast(1)}"
        else -> stringResource(R.string.tts_idle)
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = containerColor,
        contentColor = contentColor,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .fillMaxHeight(0.88f)
                .navigationBarsPadding()
                .padding(horizontal = 20.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    stringResource(R.string.tts_panel_title),
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                )
                TextButton(onClick = onDismiss) { Text(stringResource(R.string.action_close)) }
            }

            LazyColumn(
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f),
                contentPadding = PaddingValues(bottom = 20.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                item(key = "controls") {
                    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        val triggerStartOrRestart = {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                                !promptedNotificationPerm &&
                                ContextCompat.checkSelfPermission(
                                    ctx,
                                    Manifest.permission.POST_NOTIFICATIONS,
                                ) != PackageManager.PERMISSION_GRANTED
                            ) {
                                promptedNotificationPerm = true
                                notifPermLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
                            }
                            TtsPlayer.saveSettings(ctx, settings)
                            onStartFromCurrentPage(settings)
                            onDismiss()
                        }

                        Surface(
                            shape = RoundedCornerShape(14.dp),
                            color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f),
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            if (st.active) {
                                Column(
                                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp),
                                    verticalArrangement = Arrangement.spacedBy(10.dp),
                                ) {
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        horizontalArrangement = Arrangement.SpaceBetween,
                                        verticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        Row(
                                            modifier = Modifier.weight(1f).padding(end = 8.dp),
                                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                        ) {
                                            Icon(
                                                imageVector = Icons.Rounded.VolumeUp,
                                                contentDescription = null,
                                                tint = MaterialTheme.colorScheme.primary,
                                                modifier = Modifier.size(18.dp),
                                            )
                                            Text(
                                                text = status,
                                                style = MaterialTheme.typography.bodyMedium,
                                                fontWeight = FontWeight.Medium,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                            )
                                        }
                                        if (st.bookId == bookId) {
                                            FilledTonalButton(
                                                onClick = onLocateReadingPosition,
                                                contentPadding = PaddingValues(horizontal = 10.dp, vertical = 4.dp),
                                            ) {
                                                Icon(
                                                    imageVector = Icons.Outlined.MyLocation,
                                                    contentDescription = null,
                                                    modifier = Modifier.size(15.dp),
                                                )
                                                Spacer(Modifier.width(4.dp))
                                                Text(
                                                    stringResource(R.string.tts_locate_reading),
                                                    style = MaterialTheme.typography.labelMedium,
                                                )
                                            }
                                        }
                                    }

                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        Button(
                                            onClick = TtsPlayer::togglePause,
                                            modifier = Modifier.weight(1f),
                                        ) {
                                            Icon(
                                                imageVector = if (st.playing) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
                                                contentDescription = null,
                                                modifier = Modifier.size(18.dp),
                                            )
                                            Spacer(Modifier.width(6.dp))
                                            Text(stringResource(if (st.playing) R.string.tts_pause else R.string.tts_resume))
                                        }
                                        FilledTonalButton(
                                            onClick = { TtsPlayer.stop(ctx) },
                                            modifier = Modifier.weight(1f),
                                            colors = ButtonDefaults.filledTonalButtonColors(
                                                containerColor = MaterialTheme.colorScheme.errorContainer,
                                                contentColor = MaterialTheme.colorScheme.onErrorContainer,
                                            ),
                                        ) {
                                            Icon(
                                                imageVector = Icons.Rounded.Stop,
                                                contentDescription = null,
                                                modifier = Modifier.size(18.dp),
                                            )
                                            Spacer(Modifier.width(6.dp))
                                            Text(stringResource(R.string.tts_stop))
                                        }
                                    }
                                }
                            } else {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(horizontal = 14.dp, vertical = 10.dp),
                                    horizontalArrangement = Arrangement.SpaceBetween,
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Row(
                                        modifier = Modifier.weight(1f).padding(end = 10.dp),
                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                    ) {
                                        Icon(
                                            imageVector = Icons.Rounded.VolumeUp,
                                            contentDescription = null,
                                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                            modifier = Modifier.size(18.dp),
                                        )
                                        Text(
                                            text = status,
                                            style = MaterialTheme.typography.bodyMedium,
                                            color = if (st.error != null) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
                                            maxLines = 2,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                    }
                                    Button(
                                        onClick = triggerStartOrRestart,
                                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp),
                                    ) {
                                        Icon(
                                            imageVector = Icons.Rounded.PlayArrow,
                                            contentDescription = null,
                                            modifier = Modifier.size(18.dp),
                                        )
                                        Spacer(Modifier.width(4.dp))
                                        Text(stringResource(R.string.tts_start))
                                    }
                                }
                            }
                        }
                        val rateDisplay = ((settings.rate * 100.0).roundToInt() / 100.0).toString()
                        Text(stringResource(R.string.tts_rate_fmt, rateDisplay), style = MaterialTheme.typography.labelLarge)
                        Slider(
                            value = settings.rate.toFloat(),
                            onValueChange = { v ->
                                val stepped = ((v * 20).roundToInt() / 20.0)
                                settings = settings.copy(rate = clampTtsRate(stepped))
                                TtsPlayer.setPlaybackSpeed(ctx, settings.rate)
                            },
                            valueRange = MIN_TTS_RATE.toFloat()..MAX_TTS_RATE.toFloat(),
                            onValueChangeFinished = { TtsPlayer.saveBookRate(ctx, bookId, settings.rate) },
                        )

                        Text(stringResource(R.string.tts_sleep_timer), style = MaterialTheme.typography.labelLarge)
                        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            SLEEP_TIMER_OPTIONS.forEach { (key, _) ->
                                val base = sleepTimerLabel(key)
                                val chipLabel = if (key == st.sleepMode && st.sleepRemainingMs != null) {
                                    "$base (${formatRemainingTimer(st.sleepRemainingMs ?: 0L)})"
                                } else {
                                    base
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
                            Text(stringResource(R.string.tts_voices), style = MaterialTheme.typography.labelLarge)
                            TextButton(
                                enabled = !st.active && !st.previewing,
                                onClick = { TtsPlayer.previewVoice(ctx, settings.voiceId, settings.lang) },
                            ) {
                                Text(stringResource(if (st.previewing) R.string.tts_previewing_btn else R.string.tts_preview_btn))
                            }
                        }

                        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            VOICE_GROUP_KEYS.forEach { (key, labelRes) ->
                                FilterChip(
                                    selected = selectedGroup == key,
                                    onClick = { selectedGroup = key },
                                    label = { Text(stringResource(labelRes)) },
                                )
                            }
                        }
                    }
                }

                items(filteredVoices, key = { it.id }) { v ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable {
                                settings = settings.copy(voiceId = v.id, lang = v.lang)
                                TtsPlayer.saveSettings(ctx, settings)
                                val activeBook = st.bookId
                                if (st.active && activeBook != null) {
                                    TtsPlayer.start(
                                        ctx = ctx,
                                        bookId = activeBook,
                                        bookTitle = st.bookTitle,
                                        section = st.section,
                                        settings = settings,
                                        startSnippet = st.currentText.ifBlank { null },
                                    )
                                }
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
