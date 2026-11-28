package com.eidnoat.reader.tts

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import com.eidnoat.reader.R
import com.eidnoat.reader.core.ReaderCoreHolder
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

data class TtsState(
    val active: Boolean = false,
    val playing: Boolean = false,
    val bookId: String? = null,
    val bookTitle: String = "",
    val section: Int = 0,
    val sentence: Int = 0,
    val total: Int = 0,
    val preparing: Boolean = false,
    val currentText: String = "",
    val voiceId: String = "zh-CN-XiaoxiaoNeural",
    val rate: Double = 1.0,
    val sleepMode: String = "off",
    val sleepRemainingMs: Long? = null,
    val autoFollow: Boolean = true,
    val previewing: Boolean = false,
    val error: String? = null,
)

data class TtsSettings(val voiceId: String, val lang: String, val rate: Double)

/** Process-wide TTS controller: synthesizes sentences at 1.0x via Rust and applies local ExoPlayer speed. */
object TtsPlayer {
    private const val PREFS = "reader_tts_prefs"
    private const val MAX_AHEAD = 5
    private const val MAX_CONSECUTIVE_FAILURES = 5

    private val _state = MutableStateFlow(TtsState())
    val state: StateFlow<TtsState> = _state.asStateFlow()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val playerFlow = MutableStateFlow<ExoPlayer?>(null)
    private var job: Job? = null
    private var sleepJob: Job? = null

    private val listener = object : Player.Listener {
        override fun onIsPlayingChanged(isPlaying: Boolean) {
            _state.update { it.copy(playing = isPlaying) }
        }

        override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
            val idx = mediaItem?.mediaId?.toIntOrNull() ?: return
            _state.update {
                it.copy(
                    sentence = idx,
                    currentText = mediaItem.mediaMetadata.title?.toString().orEmpty(),
                )
            }
        }

        override fun onPlayerError(error: PlaybackException) {
            _state.update { it.copy(error = error.message ?: "Playback error") }
            val p = playerFlow.value ?: return
            if (p.hasNextMediaItem()) {
                p.seekToNextMediaItem()
                p.prepare()
                p.playWhenReady = true
            }
        }
    }

    fun attach(player: ExoPlayer) {
        player.addListener(listener)
        playerFlow.value = player
    }

    fun detach() {
        playerFlow.value?.removeListener(listener)
        playerFlow.value = null
        job?.cancel()
        sleepJob?.cancel()
        _state.value = TtsState()
    }

    fun loadSettings(ctx: Context): TtsSettings {
        val p = ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val savedRate = clampTtsRate(p.getFloat("rate", 1.0f).toDouble())
        return TtsSettings(
            voiceId = p.getString("voice", "zh-CN-XiaoxiaoNeural") ?: "zh-CN-XiaoxiaoNeural",
            lang = p.getString("lang", "zh-CN") ?: "zh-CN",
            rate = savedRate,
        )
    }

    fun saveSettings(ctx: Context, s: TtsSettings) {
        val clamped = s.copy(rate = clampTtsRate(s.rate))
        ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString("voice", clamped.voiceId)
            .putString("lang", clamped.lang)
            .putFloat("rate", clamped.rate.toFloat())
            .apply()
    }

    fun setPlaybackSpeed(ctx: Context, rate: Double) {
        val clamped = clampTtsRate(rate)
        val cur = loadSettings(ctx)
        saveSettings(ctx, cur.copy(rate = clamped))
        _state.update { it.copy(rate = clamped) }
        val p = playerFlow.value ?: return
        scope.launch(Dispatchers.Main) { p.setPlaybackSpeed(clamped.toFloat()) }
    }

    fun setAutoFollow(enabled: Boolean) {
        _state.update { it.copy(autoFollow = enabled) }
    }

    fun setSleepTimer(mode: String) {
        sleepJob?.cancel()
        val duration = sleepDurationMs(mode)
        _state.update { it.copy(sleepMode = mode, sleepRemainingMs = duration) }
        if (duration == null) return
        sleepJob = scope.launch {
            var remaining: Long = duration
            while (remaining > 0L && isActive) {
                delay(1_000L)
                remaining = (remaining - 1_000L).coerceAtLeast(0L)
                _state.update { it.copy(sleepRemainingMs = remaining) }
            }
            if (isActive) {
                withContext(Dispatchers.Main) { playerFlow.value?.playWhenReady = false }
                _state.update { it.copy(sleepMode = "off", sleepRemainingMs = null) }
            }
        }
    }

    fun previewVoice(ctx: Context, voiceId: String, lang: String) {
        val app = ctx.applicationContext
        app.startService(Intent(app, TtsPlaybackService::class.java))
        val sample = previewSampleText(lang)
        val speed = loadSettings(app).rate
        val previous = job
        job = scope.launch {
            previous?.cancelAndJoin()
            _state.update {
                it.copy(
                    active = false,
                    previewing = true,
                    preparing = true,
                    error = null,
                    voiceId = voiceId,
                    rate = speed,
                )
            }
            runCatching {
                val player = playerFlow.filterNotNull().first()
                val audio = withContext(Dispatchers.IO) {
                    ReaderCoreHolder.engine().ttsSynthesize(sample, voiceId, lang, 1.0)
                }
                withContext(Dispatchers.Main) {
                    player.stop()
                    player.clearMediaItems()
                    player.setPlaybackSpeed(speed.toFloat())
                    player.setMediaItem(
                        MediaItem.Builder()
                            .setMediaId("preview")
                            .setUri(Uri.fromFile(File(audio.audioPath)))
                            .setMediaMetadata(MediaMetadata.Builder().setTitle(sample).build())
                            .build(),
                    )
                    player.prepare()
                    player.playWhenReady = true
                }
                _state.update { it.copy(preparing = false) }
                while (isActive) {
                    val done = withContext(Dispatchers.Main) {
                        player.playbackState == Player.STATE_ENDED ||
                            (!player.playWhenReady && player.playbackState != Player.STATE_BUFFERING)
                    }
                    if (done) break
                    delay(200L)
                }
            }.onFailure { e ->
                if (e !is CancellationException) {
                    _state.update { it.copy(error = e.message ?: app.getString(R.string.tts_preview_failed)) }
                }
            }
            withContext(Dispatchers.Main) { playerFlow.value?.stop() }
            _state.update { it.copy(previewing = false, playing = false, preparing = false) }
        }
    }

    fun start(
        ctx: Context,
        bookId: String,
        bookTitle: String,
        section: Int,
        settings: TtsSettings,
        startSnippet: String? = null,
    ) {
        val app = ctx.applicationContext
        val sanitized = settings.copy(rate = clampTtsRate(settings.rate))
        saveSettings(app, sanitized)
        app.startService(Intent(app, TtsPlaybackService::class.java))
        val previous = job
        job = scope.launch {
            previous?.cancelAndJoin()
            val curSleep = _state.value.sleepMode
            val curRemaining = _state.value.sleepRemainingMs
            _state.value = TtsState(
                active = true,
                bookId = bookId,
                bookTitle = bookTitle,
                section = section,
                preparing = true,
                voiceId = sanitized.voiceId,
                rate = sanitized.rate,
                sleepMode = curSleep,
                sleepRemainingMs = curRemaining,
                autoFollow = true,
            )
            runCatching { produce(app, bookId, bookTitle, section, startSnippet, sanitized) }
                .onFailure { e ->
                    if (e !is CancellationException) {
                        _state.update { it.copy(error = e.message ?: app.getString(R.string.tts_playback_failed)) }
                    }
                }
            withContext(Dispatchers.Main) { playerFlow.value?.stop() }
            _state.update { it.copy(active = false, playing = false, preparing = false) }
        }
    }

    private suspend fun produce(
        app: Context,
        bookId: String,
        bookTitle: String,
        firstSection: Int,
        startSnippet: String?,
        s: TtsSettings,
    ) {
        val engine = ReaderCoreHolder.engine()
        val player = playerFlow.filterNotNull().first()
        var section = firstSection
        var emptySections = 0
        var failures = 0
        while (scope.isActive && job?.isActive != false) {
            val sentences = withContext(Dispatchers.IO) {
                runCatching { engine.ttsSectionSentences(bookId, section.toUInt()) }.getOrNull()
            } ?: return
            if (sentences.isEmpty()) {
                if (++emptySections > 5) return
                section += 1
                continue
            }
            emptySections = 0
            val startIdx = if (section == firstSection) findStartingSentenceIndex(sentences, startSnippet) else 0
            val initialText = sentences[startIdx]

            withContext(Dispatchers.Main) {
                player.stop()
                player.clearMediaItems()
            }
            _state.update {
                it.copy(
                    section = section,
                    total = sentences.size,
                    sentence = startIdx,
                    currentText = initialText,
                    preparing = true,
                )
            }

            var queuedAny = false
            for (index in startIdx until sentences.size) {
                if (!scope.isActive || job?.isActive == false) return
                val text = sentences[index]
                while (scope.isActive && job?.isActive != false) {
                    val ahead = withContext(Dispatchers.Main) {
                        (player.mediaItemCount - player.currentMediaItemIndex).coerceAtLeast(0)
                    }
                    if (ahead < MAX_AHEAD) break
                    delay(250L)
                }

                val synthRes = withContext(Dispatchers.IO) {
                    runCatching { engine.ttsSynthesize(text, s.voiceId, s.lang, 1.0) }
                }
                val audio = synthRes.getOrNull()
                if (audio == null) {
                    val errMsg = synthRes.exceptionOrNull()?.message ?: app.getString(R.string.tts_synth_failed)
                    _state.update { it.copy(error = errMsg) }
                    if (++failures >= MAX_CONSECUTIVE_FAILURES) return
                    delay(400L)
                    continue
                }
                failures = 0

                val item = MediaItem.Builder()
                    .setMediaId(index.toString())
                    .setUri(Uri.fromFile(File(audio.audioPath)))
                    .setMediaMetadata(
                        MediaMetadata.Builder().setTitle(text).setArtist(bookTitle).build(),
                    )
                    .build()

                val liveSpeed = clampTtsRate(_state.value.rate).toFloat()
                withContext(Dispatchers.Main) {
                    val wasEmpty = player.mediaItemCount == 0
                    val wasEnded = player.playbackState == Player.STATE_ENDED
                    val newPos = player.mediaItemCount
                    if (wasEmpty) {
                        player.setPlaybackSpeed(liveSpeed)
                        player.setMediaItem(item)
                        player.prepare()
                        player.playWhenReady = true
                    } else {
                        player.addMediaItem(item)
                        if (wasEnded) {
                            player.seekTo(newPos, 0L)
                            player.prepare()
                            player.playWhenReady = true
                        } else if (player.playbackState == Player.STATE_IDLE) {
                            player.prepare()
                        }
                    }
                }
                if (!queuedAny) {
                    queuedAny = true
                    _state.update {
                        it.copy(
                            sentence = index,
                            currentText = text,
                            preparing = false,
                            error = null,
                        )
                    }
                } else {
                    _state.update { it.copy(preparing = false, error = null) }
                }
            }

            if (queuedAny) {
                while (scope.isActive && job?.isActive != false) {
                    val finished = withContext(Dispatchers.Main) {
                        player.playbackState == Player.STATE_ENDED ||
                            (player.playbackState == Player.STATE_IDLE && player.mediaItemCount == 0)
                    }
                    if (finished) break
                    delay(300L)
                }
            }
            if (_state.value.sleepMode == "chapter") {
                _state.update { it.copy(sleepMode = "off", sleepRemainingMs = null) }
                return
            }
            section += 1
        }
    }

    fun prevSentence() {
        val p = playerFlow.value ?: return
        scope.launch(Dispatchers.Main) {
            if (p.hasPreviousMediaItem()) p.seekToPreviousMediaItem() else p.seekTo(0L)
        }
    }

    fun nextSentence() {
        val p = playerFlow.value ?: return
        scope.launch(Dispatchers.Main) {
            if (p.hasNextMediaItem()) p.seekToNextMediaItem()
        }
    }

    fun togglePause() {
        val p = playerFlow.value ?: return
        scope.launch(Dispatchers.Main) { p.playWhenReady = !p.playWhenReady }
    }

    fun stop(ctx: Context) {
        job?.cancel()
        sleepJob?.cancel()
        scope.launch(Dispatchers.Main) {
            playerFlow.value?.run {
                stop()
                clearMediaItems()
            }
            _state.update {
                it.copy(
                    active = false,
                    playing = false,
                    preparing = false,
                    previewing = false,
                    sleepMode = "off",
                    sleepRemainingMs = null,
                )
            }
            val app = ctx.applicationContext
            app.stopService(Intent(app, TtsPlaybackService::class.java))
        }
    }
}
