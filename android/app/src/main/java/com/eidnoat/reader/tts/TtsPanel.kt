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
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.TextButton
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material.icons.outlined.Bedtime
import androidx.compose.material.icons.outlined.Speed
import androidx.compose.material.icons.outlined.RecordVoiceOver
import androidx.compose.material3.Icon
import androidx.compose.material3.HorizontalDivider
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
import androidx.compose.ui.graphics.vector.ImageVector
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
import com.eidnoat.reader.ui.reader.SettingsRow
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
    icon: ImageVector? = null,
    onDec: () -> Unit,
    onInc: () -> Unit,
) {
    SettingsRow(title = label, icon = icon) {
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

/** Whether a voice speaks Chinese or English, the only two offered. */
private fun isChineseOrEnglish(lang: String): Boolean {
    val low = lang.trim().lowercase(Locale.US)
    return low.startsWith("zh") || low.startsWith("en")
}

/** The language a voice speaks, shown beside its name in the picker. */
@Composable
private fun voiceLanguageLabel(lang: String): String {
    val low = lang.trim().lowercase(Locale.US)
    return when {
        low.startsWith("zh") -> stringResource(R.string.tts_voice_group_zh)
        low.startsWith("en") -> stringResource(R.string.tts_voice_group_en)
        else -> lang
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

@OptIn(ExperimentalMaterial3Api::class)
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
            // Centred with a rule beneath, matching the appearance panel.
            Text(
                stringResource(R.string.tts_panel_title),
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.SemiBold,
                textAlign = TextAlign.Center,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = 4.dp),
            )
            HorizontalDivider(
                thickness = 0.5.dp,
                color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.08f),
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

                        // One card for every control here, matching the Apple panel. The
                        // status block used to be the only thing inside a Surface, so the
                        // One card for the whole block. Leaving the status row on the bare
                        // sheet made the panel look like two unrelated halves.
                        // No card: every row sits directly on the sheet, so nothing in
                        // the panel is raised above anything else.
                        Column {
                            if (st.active) {
                                Column(
                                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 12.dp),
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
                                                tint = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.55f),
                                                modifier = Modifier.size(18.dp),
                                            )
                                            // Same style as every other row's label; the
                                            // medium weight made the live status look like
                                            // a different kind of element.
                                            Text(
                                                text = status,
                                                style = MaterialTheme.typography.bodyLarge,
                                                color = MaterialTheme.colorScheme.onSurface,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                            )
                                        }
                                        // The actions get their own spaced group; sitting as
                                        // siblings of the status text they were pushed against
                                        // each other with no gap at all.
                                        Row(
                                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                        ) {
                                        // Icon-only: a labelled button here squeezed the status
                                        // text, which then ellipsised away to almost nothing.
                                        if (st.bookId == bookId) {
                                            FilledTonalIconButton(
                                                onClick = onLocateReadingPosition,
                                                modifier = Modifier.size(36.dp),
                                            ) {
                                                Icon(
                                                    imageVector = Icons.Outlined.MyLocation,
                                                    contentDescription = stringResource(R.string.tts_locate_reading),
                                                    modifier = Modifier.size(18.dp),
                                                )
                                            }
                                        }

                                        // Controls share the status line. On their own
                                        // row they left a wide empty band under a short
                                        // label, which is what looked wrong.
                                        FilledIconButton(
                                            onClick = TtsPlayer::togglePause,
                                            modifier = Modifier.size(36.dp),
                                        ) {
                                            Icon(
                                                imageVector = if (st.playing) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
                                                contentDescription = stringResource(
                                                    if (st.playing) R.string.tts_pause else R.string.tts_resume,
                                                ),
                                                modifier = Modifier.size(18.dp),
                                            )
                                        }
                                        FilledTonalIconButton(
                                            onClick = { TtsPlayer.stop(ctx) },
                                            modifier = Modifier.size(36.dp),
                                            colors = IconButtonDefaults.filledTonalIconButtonColors(
                                                containerColor = MaterialTheme.colorScheme.errorContainer,
                                                contentColor = MaterialTheme.colorScheme.onErrorContainer,
                                            ),
                                        ) {
                                            Icon(
                                                imageVector = Icons.Rounded.Stop,
                                                contentDescription = stringResource(R.string.tts_stop),
                                                modifier = Modifier.size(18.dp),
                                            )
                                        }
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
                                            tint = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.55f),
                                            modifier = Modifier.size(18.dp),
                                        )
                                        Text(
                                            text = status,
                                            style = MaterialTheme.typography.bodyLarge,
                                            color = if (st.error != null) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface,
                                            maxLines = 2,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                    }
                                    FilledIconButton(
                                        onClick = triggerStartOrRestart,
                                        modifier = Modifier.size(36.dp),
                                    ) {
                                        Icon(
                                            imageVector = Icons.Rounded.PlayArrow,
                                            contentDescription = stringResource(R.string.tts_start),
                                            modifier = Modifier.size(18.dp),
                                        )
                                    }
                                }
                            }
                        LabeledTtsStepper(
                            label = stringResource(R.string.tts_rate),
                            valueText = String.format(Locale.US, "%.2fx", settings.rate),
                            canDec = settings.rate > MIN_TTS_RATE,
                            canInc = settings.rate < MAX_TTS_RATE,
                            icon = Icons.Outlined.Speed,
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

                        // Menus rather than chips and a fold: each holds one value, so
                        // both show their current choice in the row itself.
                        SettingsRow(
                            title = stringResource(R.string.tts_sleep_timer),
                            icon = Icons.Outlined.Bedtime,
                        ) {
                            var sleepMenuOpen by remember { mutableStateOf(false) }
                            Box {
                                TextButton(onClick = { sleepMenuOpen = true }) {
                                    Text(sleepTimerLabel(st.sleepMode))
                                }
                                DropdownMenu(
                                    expanded = sleepMenuOpen,
                                    onDismissRequest = { sleepMenuOpen = false },
                                ) {
                                    SLEEP_TIMER_OPTIONS.forEach { (key, _) ->
                                        DropdownMenuItem(
                                            text = { Text(sleepTimerLabel(key)) },
                                            onClick = {
                                                TtsPlayer.setSleepTimer(key)
                                                sleepMenuOpen = false
                                            },
                                        )
                                    }
                                }
                            }
                        }
                        SettingsRow(
                            title = stringResource(R.string.tts_voices),
                            icon = Icons.Outlined.RecordVoiceOver,
                        ) {
                        }
                            var voiceMenuOpen by remember { mutableStateOf(false) }
                            Box {
                                TextButton(onClick = { voiceMenuOpen = true }) {
                                    Text(
                                        voices.firstOrNull { it.id == settings.voiceId }?.name
                                            ?: stringResource(R.string.tts_voices),
                                    )
                                }
                                DropdownMenu(
                                    expanded = voiceMenuOpen,
                                    onDismissRequest = { voiceMenuOpen = false },
                                ) {
                                    // Every voice, each labelled with its language. The
                                    // separate language filter made the reader choose twice
                                    // for one thing and hid the rest of the list.
                                    // Chinese and English only, matching the other platform:
                                    // the remaining locales are a long tail that made the
                                    // menu scroll past the voices a reader actually uses.
                                    voices.filter { isChineseOrEnglish(it.lang) }.forEach { v ->
                                        DropdownMenuItem(
                                            text = {
                                                Text(
                                                    "${v.name} · ${voiceLanguageLabel(v.lang)}",
                                                    fontWeight = if (v.id == settings.voiceId) FontWeight.SemiBold else FontWeight.Normal,
                                                )
                                            },
                                            onClick = {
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
                                                voiceMenuOpen = false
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
