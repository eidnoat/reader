package com.eidnoat.reader.tts

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.core.content.ContextCompat
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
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
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ExpandLess
import androidx.compose.material.icons.outlined.ExpandMore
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
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.eidnoat.reader.R
import com.eidnoat.reader.core.ReaderCoreHolder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.TtsVoiceDto
import kotlin.math.roundToInt
import java.util.Locale

// No "All" option: an ungrouped list duplicated entries and hid which language a
// voice belonged to, which the group chips already say.
private val VOICE_GROUP_KEYS = listOf(
    "中文" to R.string.tts_voice_group_zh,
    "English" to R.string.tts_voice_group_en,
)

/** Section heading, matching the settings sheet's SectionHeading. */
@Composable
private fun TtsSectionLabel(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.labelLarge,
        fontWeight = FontWeight.SemiBold,
        color = MaterialTheme.colorScheme.primary.copy(alpha = 0.9f),
        modifier = Modifier.padding(top = 6.dp),
    )
}

/** Stepper row, matching the settings sheet's numeric controls. */
@Composable
private fun LabeledTtsStepper(
    label: String,
    valueText: String,
    canDec: Boolean,
    canInc: Boolean,
    onDec: () -> Unit,
    onInc: () -> Unit,
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            label,
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.85f),
        )
        Row(verticalAlignment = Alignment.CenterVertically) {
            TtsStepperButton("\u2212", canDec, onDec)
            Text(
                valueText,
                style = MaterialTheme.typography.bodyMedium,
                fontWeight = FontWeight.SemiBold,
                textAlign = TextAlign.Center,
                modifier = Modifier.widthIn(min = 64.dp),
            )
            TtsStepperButton("+", canInc, onInc)
        }
    }
}

@Composable
private fun TtsStepperButton(symbol: String, enabled: Boolean, onClick: () -> Unit) {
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
            color = MaterialTheme.colorScheme.onSurface.copy(alpha = if (enabled) 1f else 0.3f),
        )
    }
}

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
    var selectedGroup by remember { mutableStateOf("") }
    var showVoices by rememberSaveable { mutableStateOf(false) }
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
        // Open on the current voice's language. A group outside the two offered falls
        // back to Chinese, or the chips would show nothing selected.
        if (selectedGroup.isEmpty()) {
            voices.firstOrNull { it.id == settings.voiceId }?.let {
                val group = voiceLocaleGroup(it.lang)
                selectedGroup = if (VOICE_GROUP_KEYS.any { k -> k.first == group }) group else "中文"
            }
        }
    }

    val filteredVoices = remember(voices, selectedGroup) {
        if (selectedGroup.isEmpty()) voices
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
            // No close button: the sheet is dismissed by swiping down, and the only
            // explicit exit is starting playback, which closes it for you.
            Text(
                stringResource(R.string.tts_panel_title),
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.fillMaxWidth(),
            )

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

                        TtsSectionLabel(stringResource(R.string.tts_playback_section))
                        Surface(
                            shape = RoundedCornerShape(14.dp),
                            color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.045f),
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
                        LabeledTtsStepper(
                            label = stringResource(R.string.tts_rate),
                            valueText = String.format(Locale.US, "%.2fx", settings.rate),
                            canDec = settings.rate > MIN_TTS_RATE,
                            canInc = settings.rate < MAX_TTS_RATE,
                            onDec = {
                                settings = settings.copy(rate = clampTtsRate(((settings.rate - 0.05) * 20).roundToInt() / 20.0))
                                TtsPlayer.setPlaybackSpeed(ctx, settings.rate)
                                TtsPlayer.saveBookRate(ctx, bookId, settings.rate)
                            },
                            onInc = {
                                settings = settings.copy(rate = clampTtsRate(((settings.rate + 0.05) * 20).roundToInt() / 20.0))
                                TtsPlayer.setPlaybackSpeed(ctx, settings.rate)
                                TtsPlayer.saveBookRate(ctx, bookId, settings.rate)
                            },
                        )

                        TtsSectionLabel(stringResource(R.string.tts_sleep_timer))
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

                        TtsSectionLabel(stringResource(R.string.tts_voice_section))
                        val currentVoiceName =
                            voices.firstOrNull { it.id == settings.voiceId }?.name ?: settings.voiceId
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(10.dp))
                                .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.045f))
                                .clickable { showVoices = !showVoices }
                                .padding(horizontal = 12.dp, vertical = 12.dp),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    stringResource(R.string.tts_voices),
                                    style = MaterialTheme.typography.bodyMedium,
                                    fontWeight = FontWeight.Medium,
                                    color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.9f),
                                )
                                Text(
                                    currentVoiceName,
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.55f),
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            Icon(
                                imageVector = if (showVoices) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                                contentDescription = null,
                                modifier = Modifier.size(20.dp),
                                tint = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.5f),
                            )
                        }

                        if (showVoices) {
                            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                VOICE_GROUP_KEYS.forEach { (key, labelRes) ->
                                    FilterChip(
                                        selected = selectedGroup == key,
                                        onClick = { selectedGroup = key },
                                        label = { Text(stringResource(labelRes)) },
                                    )
                                }
                            }

                            // No standalone Preview button: it could only ever hear the
                            // voice already selected, and it floated above the list with
                            // nothing to attach to. Each row carries its own play control
                            // instead, matching the Apple panel.
                            filteredVoices.forEach { v ->
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clip(RoundedCornerShape(8.dp))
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
                                        .padding(vertical = 6.dp, horizontal = 8.dp),
                                ) {
                                    RadioButton(selected = settings.voiceId == v.id, onClick = null)
                                    Text(
                                        "${v.name} · ${v.localeDisplay} · ${v.gender}",
                                        modifier = Modifier
                                            .padding(start = 8.dp)
                                            .weight(1f),
                                        style = MaterialTheme.typography.bodyMedium,
                                    )
                                    // Preview this specific voice. Always present at the
                                    // row's end so the play buttons form one column.
                                    // No size override: IconButton already provides a
                                    // 48dp touch target, and shrinking it would drop
                                    // below the platform's minimum.
                                    IconButton(
                                        enabled = !st.active && !st.previewing,
                                        onClick = { TtsPlayer.previewVoice(ctx, v.id, v.lang) },
                                    ) {
                                        Icon(
                                            imageVector = Icons.Rounded.PlayArrow,
                                            contentDescription = stringResource(R.string.tts_preview_btn),
                                            modifier = Modifier.size(20.dp),
                                            tint = if (st.active || st.previewing) {
                                                MaterialTheme.colorScheme.onSurface.copy(alpha = 0.35f)
                                            } else {
                                                MaterialTheme.colorScheme.primary
                                            },
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
