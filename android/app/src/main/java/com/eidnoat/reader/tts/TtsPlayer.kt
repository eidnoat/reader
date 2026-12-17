package com.eidnoat.reader.tts

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Shader
import android.net.ConnectivityManager
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.PowerManager
import androidx.core.content.ContextCompat
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import com.eidnoat.reader.R
import com.eidnoat.reader.core.ReaderCoreHolder
import com.eidnoat.reader.ui.cloudsync.CloudSyncActions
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
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong
import kotlin.coroutines.resume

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
    val voiceId: String = "zh-CN-YunjianNeural",
    val rate: Double = 1.0,
    val sleepMode: String = "off",
    val sleepRemainingMs: Long? = null,
    val autoFollow: Boolean = true,
    val previewing: Boolean = false,
    val error: String? = null,
    val artworkVersion: Int = 0,
)

data class TtsSettings(val voiceId: String, val lang: String, val rate: Double)

/** Process-wide TTS controller: synthesizes sentences at 1.0x via Rust and applies local ExoPlayer speed. */
object TtsPlayer {
    private const val PREFS = "reader_tts_prefs"
    private const val MAX_AHEAD = 16
    private const val MAX_CONSECUTIVE_FAILURES = 20
    private const val WAKE_LOCK_TIMEOUT_MS = 20L * 60_000L
    private val SYNTH_RETRY_BACKOFF_MS = longArrayOf(1_000L, 2_000L, 4_000L, 8_000L, 12_000L, 15_000L)

    private val _state = MutableStateFlow(TtsState())
    val state: StateFlow<TtsState> = _state.asStateFlow()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val playerFlow = MutableStateFlow<ExoPlayer?>(null)
    private var job: Job? = null
    private var sleepJob: Job? = null
    private val sessionSeq = AtomicLong(0L)

    private val wakeLockGuard = Any()

    @Volatile
    private var appContextRef: Context? = null
    private var cpuWakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    @Volatile
    private var userPaused: Boolean = false

    @Volatile
    private var chapterSleepOriginSection: Int? = null

    @Volatile
    var currentArtworkBitmap: Bitmap? = null
        private set

    @Volatile
    private var currentArtworkBytes: ByteArray? = null

    @Volatile
    private var currentArtworkBookId: String? = null

    private val sentencesBySection = ConcurrentHashMap<Int, List<String>>()

    private fun loadOrRenderBookArtwork(bookId: String, coverPath: String?, bookTitle: String): Pair<Bitmap, ByteArray> {
        if (currentArtworkBookId == bookId) {
            val bmp = currentArtworkBitmap
            val bytes = currentArtworkBytes
            if (bmp != null && bytes != null) {
                return bmp to bytes
            }
        }
        val decoded: Bitmap? = coverPath?.takeIf { it.isNotBlank() }?.let { path ->
            runCatching {
                val file = File(path)
                if (!file.exists()) return@runCatching null
                val boundsOpts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeFile(path, boundsOpts)
                val maxDim = maxOf(boundsOpts.outWidth, boundsOpts.outHeight)
                var sample = 1
                while (maxDim / (sample * 2) >= 512) {
                    sample *= 2
                }
                val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sample }
                val raw = BitmapFactory.decodeFile(path, decodeOpts) ?: return@runCatching null
                val rawMax = maxOf(raw.width, raw.height)
                if (rawMax > 512) {
                    val scale = 512f / rawMax.toFloat()
                    val w = (raw.width * scale).toInt().coerceAtLeast(1)
                    val h = (raw.height * scale).toInt().coerceAtLeast(1)
                    Bitmap.createScaledBitmap(raw, w, h, true).also {
                        if (it !== raw) raw.recycle()
                    }
                } else {
                    raw
                }
            }.getOrNull()
        }
        val bitmap = decoded ?: renderFallbackCoverBitmap(bookTitle)
        val out = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.JPEG, 86, out)
        val bytes = out.toByteArray()
        currentArtworkBitmap = bitmap
        currentArtworkBytes = bytes
        currentArtworkBookId = bookId
        return bitmap to bytes
    }

    private fun renderFallbackCoverBitmap(title: String): Bitmap {
        val size = 512
        val bmp = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)
        val bgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            shader = LinearGradient(
                0f,
                0f,
                size.toFloat(),
                size.toFloat(),
                Color.rgb(61, 69, 87),
                Color.rgb(36, 41, 56),
                Shader.TileMode.CLAMP,
            )
        }
        canvas.drawRect(0f, 0f, size.toFloat(), size.toFloat(), bgPaint)
        val textPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(235, 255, 255, 255)
            textSize = 44f
            isFakeBoldText = true
        }
        val label = title.ifBlank { "Reader" }
        val textWidth = size - 96
        val layout = StaticLayout.Builder.obtain(label, 0, label.length, textPaint, textWidth)
            .setAlignment(Layout.Alignment.ALIGN_CENTER)
            .setMaxLines(4)
            .build()
        canvas.save()
        canvas.translate(48f, ((size - layout.height) / 2f).coerceAtLeast(48f))
        layout.draw(canvas)
        canvas.restore()
        return bmp
    }

    private fun startPlaybackService(app: Context) {
        val intent = Intent(app, TtsPlaybackService::class.java).setAction(TtsPlaybackService.ACTION_START)
        runCatching { ContextCompat.startForegroundService(app, intent) }
            .onFailure { runCatching { app.startService(intent) } }
    }

    private fun renewWakeLock(ctx: Context?) {
        val resolvedCtx = ctx?.applicationContext ?: appContextRef ?: return
        appContextRef = resolvedCtx
        synchronized(wakeLockGuard) {
            val wl = cpuWakeLock ?: run {
                val pm = resolvedCtx.getSystemService(Context.POWER_SERVICE) as? PowerManager
                pm?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "reader:tts_playback")?.apply {
                    setReferenceCounted(false)
                    cpuWakeLock = this
                }
            }
            if (wl != null) {
                runCatching { wl.acquire(WAKE_LOCK_TIMEOUT_MS) }
            }

            val wf = wifiLock ?: run {
                val wm = resolvedCtx.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                } else {
                    @Suppress("DEPRECATION")
                    WifiManager.WIFI_MODE_FULL_HIGH_PERF
                }
                wm?.createWifiLock(mode, "reader:tts_wifi")?.apply {
                    setReferenceCounted(false)
                    wifiLock = this
                }
            }
            if (wf != null && !wf.isHeld) {
                runCatching { wf.acquire() }
            }
        }
    }

    private fun releaseWakeLock() {
        synchronized(wakeLockGuard) {
            cpuWakeLock?.let { wl ->
                runCatching { if (wl.isHeld) wl.release() }
            }
            wifiLock?.let { wf ->
                runCatching { if (wf.isHeld) wf.release() }
            }
        }
    }

    private fun isNetworkAvailable(ctx: Context): Boolean {
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return true
        val active = cm.activeNetwork ?: return false
        val caps = cm.getNetworkCapabilities(active) ?: return false
        return caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
    }

    private suspend fun waitForNetworkRecovery(ctx: Context, timeoutMs: Long) {
        if (isNetworkAvailable(ctx)) return
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: run {
            delay(minOf(timeoutMs, 5_000L))
            return
        }
        withTimeoutOrNull(timeoutMs) {
            suspendCancellableCoroutine { cont ->
                val request = NetworkRequest.Builder()
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    .build()
                val callback = object : ConnectivityManager.NetworkCallback() {
                    override fun onAvailable(network: Network) {
                        if (cont.isActive) cont.resume(Unit)
                    }
                }
                val registered = runCatching { cm.registerNetworkCallback(request, callback) }.isSuccess
                if (!registered) {
                    if (cont.isActive) cont.resume(Unit)
                    return@suspendCancellableCoroutine
                }
                cont.invokeOnCancellation {
                    runCatching { cm.unregisterNetworkCallback(callback) }
                }
                if (isNetworkAvailable(ctx) && cont.isActive) {
                    runCatching { cm.unregisterNetworkCallback(callback) }
                    cont.resume(Unit)
                }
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
                if (playWhenReady) {
                    userPaused = false
                    renewWakeLock(null)
                } else {
                    val suppressed = playerFlow.value?.playbackSuppressionReason
                        ?: Player.PLAYBACK_SUPPRESSION_REASON_NONE
                    // Ignore transient audio focus loss; ExoPlayer auto-resumes when focus returns.
                    if (suppressed == Player.PLAYBACK_SUPPRESSION_REASON_NONE) {
                        userPaused = true
                        releaseWakeLock()
                    }
                }
            }
        }

        override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
            val entry = parseTtsMediaId(mediaItem?.mediaId) ?: return
            val sentenceText = sentencesBySection[entry.sectionIndex]
                ?.getOrNull(entry.sentenceIndex)
                ?.takeIf { it.isNotBlank() }
                ?: mediaItem?.mediaMetadata?.artist?.toString().orEmpty()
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
                                currentText = sentenceText,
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
                    currentText = sentenceText,
                    error = null,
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
        sessionSeq.incrementAndGet()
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
            voiceId = p.getString("voice", "zh-CN-YunjianNeural") ?: "zh-CN-YunjianNeural",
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

    fun loadBookSettings(ctx: Context, bookId: String): TtsSettings {
        val base = loadSettings(ctx)
        val bookRate = runCatching { ReaderCoreHolder.engine().getBookTtsRate(bookId) }.getOrDefault(1.0)
        return base.copy(rate = clampTtsRate(bookRate))
    }

    fun saveBookRate(ctx: Context, bookId: String, rate: Double) {
        val clamped = clampTtsRate(rate)
        scope.launch(Dispatchers.IO) {
            runCatching { ReaderCoreHolder.engine().setBookTtsRate(bookId, clamped) }
            CloudSyncActions.triggerDebouncedBookStateSync(ctx.applicationContext, bookId)
        }
    }

    fun setPlaybackSpeed(ctx: Context, rate: Double) {
        val clamped = clampTtsRate(rate)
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
        startPlaybackService(app)
        val sample = previewSampleText(lang)
        val speed = loadSettings(app).rate
        val token = sessionSeq.incrementAndGet()
        val previous = job
        job = scope.launch {
            previous?.cancelAndJoin()
            if (sessionSeq.get() != token) return@launch
            userPaused = false
            chapterSleepOriginSection = null
            sentencesBySection.clear()
            renewWakeLock(app)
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
            try {
                val player = playerFlow.filterNotNull().first()
                val audio = withContext(Dispatchers.IO) {
                    ReaderCoreHolder.engine().ttsSynthesize(sample, voiceId, lang, 1.0)
                }
                withContext(Dispatchers.Main) {
                    if (sessionSeq.get() != token) return@withContext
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
                while (isActive && sessionSeq.get() == token) {
                    val done = withContext(Dispatchers.Main) {
                        player.playbackState == Player.STATE_ENDED ||
                            (!player.playWhenReady && player.playbackState != Player.STATE_BUFFERING)
                    }
                    if (done) break
                    delay(200L)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                if (sessionSeq.get() == token) {
                    _state.update { it.copy(error = e.message ?: app.getString(R.string.tts_preview_failed)) }
                }
            } finally {
                if (sessionSeq.get() == token) {
                    releaseWakeLock()
                    withContext(Dispatchers.Main) { playerFlow.value?.stop() }
                    _state.update { it.copy(previewing = false, playing = false, preparing = false) }
                    app.stopService(Intent(app, TtsPlaybackService::class.java))
                }
            }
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
        startPlaybackService(app)
        val token = sessionSeq.incrementAndGet()
        scope.launch(Dispatchers.Main) {
            playerFlow.value?.run {
                stop()
                clearMediaItems()
            }
        }
        val previous = job
        job = scope.launch {
            previous?.cancelAndJoin()
            if (sessionSeq.get() != token) return@launch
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
                produce(app, token, bookId, bookTitle, section, startSnippet, sanitized)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                if (sessionSeq.get() == token) {
                    _state.update { it.copy(error = e.message ?: app.getString(R.string.tts_playback_failed)) }
                }
            } finally {
                if (sessionSeq.get() == token) {
                    releaseWakeLock()
                    withContext(Dispatchers.Main) {
                        playerFlow.value?.run {
                            stop()
                            clearMediaItems()
                        }
                    }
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
                    app.stopService(Intent(app, TtsPlaybackService::class.java))
                }
            }
        }
    }

    private suspend fun produce(
        app: Context,
        token: Long,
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
        val artworkBytes = withContext(Dispatchers.IO) {
            runCatching {
                val coverPath = runCatching { engine.getBook(bookId)?.coverPath }.getOrNull()
                loadOrRenderBookArtwork(bookId, coverPath, bookTitle).second
            }.getOrNull()
        }
        if (artworkBytes != null && sessionSeq.get() == token) {
            _state.update { it.copy(artworkVersion = it.artworkVersion + 1) }
        }

        withContext(Dispatchers.Main) {
            if (sessionSeq.get() != token) return@withContext
            player.stop()
            player.clearMediaItems()
        }

        var section = firstSection
        var emptySections = 0
        var sectionLoadFailures = 0
        var failures = 0
        var firstEnqueued = false
        var lastError: String? = null

        outer@ while (currentCoroutineContext().isActive && sessionSeq.get() == token) {
            if (totalSections != null && section >= totalSections) break
            if (!userPaused) renewWakeLock(app)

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
                if (!currentCoroutineContext().isActive || sessionSeq.get() != token) return
                val text = sentences[index]

                var aheadPollCount = 0
                while (currentCoroutineContext().isActive && sessionSeq.get() == token) {
                    val ahead = withContext(Dispatchers.Main) {
                        (player.mediaItemCount - player.currentMediaItemIndex).coerceAtLeast(0)
                    }
                    if (ahead < MAX_AHEAD) break
                    if (++aheadPollCount % 40 == 0 && !userPaused) {
                        renewWakeLock(app)
                    }
                    delay(250L)
                }
                if (!currentCoroutineContext().isActive || sessionSeq.get() != token) return
                if (!userPaused) renewWakeLock(app)

                var audioPath: String? = null
                var attemptErr: String? = null
                var offlineWaitUsed = false
                for (attempt in 0..SYNTH_RETRY_BACKOFF_MS.size) {
                    if (!currentCoroutineContext().isActive || sessionSeq.get() != token) return
                    if (!userPaused) renewWakeLock(app)
                    val synthRes = withContext(Dispatchers.IO) {
                        runCatching { engine.ttsSynthesize(text, s.voiceId, s.lang, 1.0) }
                    }
                    audioPath = synthRes.getOrNull()?.audioPath
                    if (audioPath != null) break
                    attemptErr = synthRes.exceptionOrNull()?.message ?: app.getString(R.string.tts_synth_failed)
                    if (!offlineWaitUsed && !isNetworkAvailable(app)) {
                        offlineWaitUsed = true
                        waitForNetworkRecovery(app, 60_000L)
                        continue
                    }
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

                val metadataBuilder = MediaMetadata.Builder()
                    .setTitle(bookTitle.ifBlank { text })
                    .setArtist(text)
                    .setAlbumTitle(bookTitle.ifBlank { app.getString(R.string.app_name) })
                if (artworkBytes != null) {
                    metadataBuilder.setArtworkData(artworkBytes, MediaMetadata.PICTURE_TYPE_FRONT_COVER)
                }
                val item = MediaItem.Builder()
                    .setMediaId(encodeTtsMediaId(section, index, sentences.size))
                    .setUri(Uri.fromFile(File(audioPath)))
                    .setMediaMetadata(metadataBuilder.build())
                    .build()

                val liveSpeed = clampTtsRate(_state.value.rate).toFloat()
                val shouldActivateNow = !firstEnqueued
                withContext(Dispatchers.Main) {
                    if (sessionSeq.get() != token) return@withContext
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

        while (currentCoroutineContext().isActive && sessionSeq.get() == token) {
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

    fun stopFromService() {
        clearPlaybackState()
    }

    fun stop(ctx: Context) {
        clearPlaybackState()
        val app = ctx.applicationContext
        scope.launch(Dispatchers.Main) {
            app.stopService(Intent(app, TtsPlaybackService::class.java))
        }
    }

    private fun clearPlaybackState() {
        sessionSeq.incrementAndGet()
        job?.cancel()
        sleepJob?.cancel()
        userPaused = false
        chapterSleepOriginSection = null
        sentencesBySection.clear()
        releaseWakeLock()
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
        scope.launch(Dispatchers.Main) {
            playerFlow.value?.run {
                stop()
                clearMediaItems()
            }
        }
    }
}
