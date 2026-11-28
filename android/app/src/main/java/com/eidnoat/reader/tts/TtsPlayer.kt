package com.eidnoat.reader.tts

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.PowerManager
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
import kotlinx.coroutines.currentCoroutineContext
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
import java.util.concurrent.ConcurrentHashMap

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
    private const val MAX_AHEAD = 8
    private const val MAX_CONSECUTIVE_FAILURES = 12
    private const val WAKE_LOCK_TIMEOUT_MS = 20L * 60_000L
    private val SYNTH_RETRY_BACKOFF_MS = longArrayOf(1_000L, 2_500L)

    private val _state = MutableStateFlow(TtsState())
    val state: StateFlow<TtsState> = _state.asStateFlow()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val playerFlow = MutableStateFlow<ExoPlayer?>(null)
    private var job: Job? = null
    private var sleepJob: Job? = null

    private val wakeLockGuard = Any()

    @Volatile
    private var appContextRef: Context? = null
    private var cpuWakeLock: PowerManager.WakeLock? = null

    @Volatile
    private var userPaused: Boolean = false

    @Volatile
    private var chapterSleepOriginSection: Int? = null

    private val sentencesBySection = ConcurrentHashMap<Int, List<String>>()

    private fun renewWakeLock(ctx: Context?) {
        val resolvedCtx = ctx?.applicationContext ?: appContextRef ?: return
        appContextRef = resolvedCtx
        synchronized(wakeLockGuard) {
            val wl = cpuWakeLock ?: run {
                val pm = resolvedCtx.getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
                pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "reader:tts_playback").apply {
                    setReferenceCounted(false)
                    cpuWakeLock = this
                }
            }
            runCatching { wl.acquire(WAKE_LOCK_TIMEOUT_MS) }
        }
    }

    private fun releaseWakeLock() {
        synchronized(wakeLockGuard) {
            val wl = cpuWakeLock ?: return
            runCatching {
                if (wl.isHeld) wl.release()
            }
        }
    }

    private val listener = object : Player.Listener {
        override fun onIsPlayingChanged(isPlaying: Boolean) {
            _state.update { it.copy(playing = isPlaying) }
            if (isPlaying) {
                renewWakeLock(null)
            }
        }

        override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
            val cur = _state.value
            if (cur.active && !cur.preparing) {
                userPaused = !playWhenReady
                if (userPaused) {
                    releaseWakeLock()
                } else {
                    renewWakeLock(null)
                }
            }
        }

        override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
            val entry = parseTtsMediaId(mediaItem?.mediaId) ?: return
            val titleText = mediaItem?.mediaMetadata?.title?.toString().orEmpty()
            val curState = _state.value

            if (curState.sleepMode == "chapter") {
                val origin = chapterSleepOriginSection
                if (origin != null && entry.sectionIndex != origin) {
                    if (reason == Player.MEDIA_ITEM_TRANSITION_REASON_SEEK) {
                        chapterSleepOriginSection = entry.sectionIndex
                    } else {
                        userPaused = true
                        playerFlow.value?.let { p ->
                            p.playWhenReady = false
                            p.pause()
                        }
                        chapterSleepOriginSection = null
                        releaseWakeLock()
                        _state.update {
                            it.copy(
                                section = entry.sectionIndex,
                                sentence = entry.sentenceIndex,
                                total = entry.sentenceTotal,
                                currentText = titleText,
                                playing = false,
                                sleepMode = "off",
                                sleepRemainingMs = null,
                            )
                        }
                        return
                    }
                }
            }

            if (!userPaused) {
                renewWakeLock(null)
            }
            _state.update {
                it.copy(
                    section = entry.sectionIndex,
                    sentence = entry.sentenceIndex,
                    total = entry.sentenceTotal,
                    currentText = titleText,
                )
            }

            val oldestKeptSection = (entry.sectionIndex - 2).coerceAtLeast(0)
            for (k in sentencesBySection.keys) {
                if (k < oldestKeptSection) sentencesBySection.remove(k)
            }

            val p = playerFlow.value
            if (p != null && p.currentMediaItemIndex > 24) {
                scope.launch(Dispatchers.Main) {
                    val live = playerFlow.value ?: return@launch
                    if (live.currentMediaItemIndex > 24) {
                        live.removeMediaItems(0, live.currentMediaItemIndex - 8)
                    }
                }
            }
        }

        override fun onPlayerError(error: PlaybackException) {
            _state.update { it.copy(error = error.message ?: "Playback error") }
            val p = playerFlow.value ?: return
            if (p.hasNextMediaItem()) {
                p.seekToNextMediaItem()
                p.prepare()
                if (!userPaused) {
                    p.playWhenReady = true
                }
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
        userPaused = false
        chapterSleepOriginSection = null
        sentencesBySection.clear()
        releaseWakeLock()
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
        chapterSleepOriginSection = if (mode == "chapter") _state.value.section else null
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
                userPaused = true
                releaseWakeLock()
                withContext(Dispatchers.Main) {
                    playerFlow.value?.let { p ->
                        p.playWhenReady = false
                        p.pause()
                    }
                }
                _state.update { it.copy(sleepMode = "off", sleepRemainingMs = null) }
            }
        }
    }

    fun previewVoice(ctx: Context, voiceId: String, lang: String) {
        val app = ctx.applicationContext
        appContextRef = app
        app.startService(Intent(app, TtsPlaybackService::class.java))
        val sample = previewSampleText(lang)
        val speed = loadSettings(app).rate
        val previous = job
        job = scope.launch {
            previous?.cancelAndJoin()
            userPaused = false
            chapterSleepOriginSection = null
            sentencesBySection.clear()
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
        appContextRef = app
        val sanitized = settings.copy(rate = clampTtsRate(settings.rate))
        saveSettings(app, sanitized)
        app.startService(Intent(app, TtsPlaybackService::class.java))
        val previous = job
        job = scope.launch {
            previous?.cancelAndJoin()
            userPaused = false
            sentencesBySection.clear()
            renewWakeLock(app)
            val curSleep = _state.value.sleepMode
            val curRemaining = _state.value.sleepRemainingMs
            chapterSleepOriginSection = if (curSleep == "chapter") section else null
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
            try {
                produce(app, bookId, bookTitle, section, startSnippet, sanitized)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                _state.update { it.copy(error = e.message ?: app.getString(R.string.tts_playback_failed)) }
            } finally {
                releaseWakeLock()
                withContext(Dispatchers.Main) { playerFlow.value?.stop() }
                chapterSleepOriginSection = null
                _state.update {
                    it.copy(
                        active = false,
                        playing = false,
                        preparing = false,
                        sleepMode = if (it.sleepMode == "chapter") "off" else it.sleepMode,
                        sleepRemainingMs = if (it.sleepMode == "chapter") null else it.sleepRemainingMs,
                    )
                }
            }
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
        val totalSections = withContext(Dispatchers.IO) {
            runCatching { engine.getBookSectionWeights(bookId).size }.getOrNull()
        }

        withContext(Dispatchers.Main) {
            player.stop()
            player.clearMediaItems()
        }

        var section = firstSection
        var emptySections = 0
        var sectionLoadFailures = 0
        var failures = 0
        var firstEnqueued = false
        var lastError: String? = null

        outer@ while (currentCoroutineContext().isActive) {
            if (totalSections != null && section >= totalSections) break
            renewWakeLock(app)

            val sentencesRes = withContext(Dispatchers.IO) {
                runCatching { engine.ttsSectionSentences(bookId, section.toUInt()) }
            }
            val sentences = sentencesRes.getOrNull()
            if (sentences == null) {
                val errMsg = sentencesRes.exceptionOrNull()?.message ?: app.getString(R.string.tts_playback_failed)
                lastError = errMsg
                if (++sectionLoadFailures >= 3 || totalSections == null) {
                    if (firstEnqueued) break@outer else error(errMsg)
                }
                section += 1
                continue
            }
            sectionLoadFailures = 0

            if (sentences.isEmpty()) {
                emptySections += 1
                if (totalSections == null && emptySections > 10) break@outer
                section += 1
                continue
            }
            emptySections = 0
            sentencesBySection[section] = sentences

            val startIdx = if (section == firstSection) findStartingSentenceIndex(sentences, startSnippet) else 0
            if (!firstEnqueued) {
                _state.update {
                    it.copy(
                        section = section,
                        total = sentences.size,
                        sentence = startIdx,
                        currentText = sentences[startIdx],
                        preparing = true,
                    )
                }
            }

            for (index in startIdx until sentences.size) {
                if (!currentCoroutineContext().isActive) return
                val text = sentences[index]

                while (currentCoroutineContext().isActive) {
                    val ahead = withContext(Dispatchers.Main) {
                        (player.mediaItemCount - player.currentMediaItemIndex).coerceAtLeast(0)
                    }
                    if (ahead < MAX_AHEAD) break
                    delay(250L)
                }
                if (!currentCoroutineContext().isActive) return
                renewWakeLock(app)

                var audioPath: String? = null
                var attemptErr: String? = null
                for (attempt in 0..SYNTH_RETRY_BACKOFF_MS.size) {
                    if (!currentCoroutineContext().isActive) return
                    val synthRes = withContext(Dispatchers.IO) {
                        runCatching { engine.ttsSynthesize(text, s.voiceId, s.lang, 1.0) }
                    }
                    audioPath = synthRes.getOrNull()?.audioPath
                    if (audioPath != null) break
                    attemptErr = synthRes.exceptionOrNull()?.message ?: app.getString(R.string.tts_synth_failed)
                    val waitMs = SYNTH_RETRY_BACKOFF_MS.getOrNull(attempt) ?: break
                    delay(waitMs)
                }

                if (audioPath == null) {
                    lastError = attemptErr ?: app.getString(R.string.tts_synth_failed)
                    _state.update { it.copy(error = lastError) }
                    if (++failures >= MAX_CONSECUTIVE_FAILURES) break@outer
                    continue
                }
                failures = 0

                val item = MediaItem.Builder()
                    .setMediaId(encodeTtsMediaId(section, index, sentences.size))
                    .setUri(Uri.fromFile(File(audioPath)))
                    .setMediaMetadata(
                        MediaMetadata.Builder().setTitle(text).setArtist(bookTitle).build(),
                    )
                    .build()

                val liveSpeed = clampTtsRate(_state.value.rate).toFloat()
                val shouldActivateNow = !firstEnqueued
                withContext(Dispatchers.Main) {
                    val shouldPlayNow = !userPaused
                    player.addMediaItem(item)
                    if (shouldActivateNow) {
                        player.setPlaybackSpeed(liveSpeed)
                        player.prepare()
                        player.playWhenReady = shouldPlayNow
                    } else if (player.playbackState == Player.STATE_IDLE) {
                        player.prepare()
                        player.playWhenReady = shouldPlayNow
                    } else if (player.playbackState == Player.STATE_ENDED) {
                        val lastIdx = (player.mediaItemCount - 1).coerceAtLeast(0)
                        player.seekTo(lastIdx, 0L)
                        player.prepare()
                        player.playWhenReady = shouldPlayNow
                    }
                }

                if (!firstEnqueued) {
                    firstEnqueued = true
                    _state.update {
                        it.copy(
                            section = section,
                            total = sentences.size,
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
            section += 1
        }

        if (!firstEnqueued) {
            if (lastError != null) {
                _state.update { it.copy(error = lastError) }
            }
            return
        }

        while (currentCoroutineContext().isActive) {
            if (!userPaused) {
                renewWakeLock(app)
            }
            val finished = withContext(Dispatchers.Main) {
                player.playbackState == Player.STATE_ENDED ||
                    (player.playbackState == Player.STATE_IDLE && player.mediaItemCount == 0)
            }
            if (finished) break
            delay(300L)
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
        scope.launch(Dispatchers.Main) {
            val shouldPlay = !p.playWhenReady
            userPaused = !shouldPlay
            p.playWhenReady = shouldPlay
            if (shouldPlay) {
                renewWakeLock(null)
            } else {
                releaseWakeLock()
            }
        }
    }

    fun stop(ctx: Context) {
        job?.cancel()
        sleepJob?.cancel()
        userPaused = false
        chapterSleepOriginSection = null
        sentencesBySection.clear()
        releaseWakeLock()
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
