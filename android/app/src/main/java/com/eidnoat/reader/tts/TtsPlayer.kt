package com.eidnoat.reader.tts

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import com.eidnoat.reader.core.ReaderCoreHolder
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
    val section: Int = 0,
    val sentence: Int = 0,
    val total: Int = 0,
    val preparing: Boolean = false,
    val currentText: String = "",
    val error: String? = null,
)

data class TtsSettings(val voiceId: String, val lang: String, val rate: Double)

/** Process-wide TTS controller: synthesizes sentences with the Rust core and feeds ExoPlayer. */
object TtsPlayer {
    private const val PREFS = "reader_tts_prefs"
    private const val MAX_AHEAD = 3
    private const val MAX_CONSECUTIVE_FAILURES = 3

    private val _state = MutableStateFlow(TtsState())
    val state: StateFlow<TtsState> = _state.asStateFlow()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val playerFlow = MutableStateFlow<ExoPlayer?>(null)
    private var job: Job? = null

    private val listener = object : Player.Listener {
        override fun onIsPlayingChanged(isPlaying: Boolean) {
            _state.update { it.copy(playing = isPlaying) }
        }

        override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
            val idx = mediaItem?.mediaId?.toIntOrNull() ?: return
            _state.update {
                it.copy(sentence = idx, currentText = mediaItem.mediaMetadata.title?.toString().orEmpty())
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
        _state.value = TtsState()
    }

    fun loadSettings(ctx: Context): TtsSettings {
        val p = ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        return TtsSettings(
            voiceId = p.getString("voice", "zh-CN-XiaoxiaoNeural") ?: "zh-CN-XiaoxiaoNeural",
            lang = p.getString("lang", "zh-CN") ?: "zh-CN",
            rate = p.getFloat("rate", 1.0f).toDouble(),
        )
    }

    fun saveSettings(ctx: Context, s: TtsSettings) {
        ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString("voice", s.voiceId)
            .putString("lang", s.lang)
            .putFloat("rate", s.rate.toFloat())
            .apply()
    }

    fun start(ctx: Context, bookId: String, bookTitle: String, section: Int, settings: TtsSettings) {
        val app = ctx.applicationContext
        app.startService(Intent(app, TtsPlaybackService::class.java))
        val previous = job
        job = scope.launch {
            previous?.cancelAndJoin()
            _state.value = TtsState(active = true, bookId = bookId, section = section, preparing = true)
            runCatching { produce(bookId, bookTitle, section, settings) }
                .onFailure { e ->
                    if (e !is kotlinx.coroutines.CancellationException) {
                        _state.update { it.copy(error = e.message ?: "朗读失败") }
                    }
                }
            withContext(Dispatchers.Main) { playerFlow.value?.stop() }
            _state.update { it.copy(active = false, playing = false, preparing = false) }
        }
    }

    private suspend fun produce(bookId: String, bookTitle: String, firstSection: Int, s: TtsSettings) {
        val engine = ReaderCoreHolder.engine()
        val player = playerFlow.filterNotNull().first()
        var section = firstSection
        var emptySections = 0
        var failures = 0
        while (scope.isActive && job?.isActive != false) {
            val sentences = runCatching { engine.ttsSectionSentences(bookId, section.toUInt()) }
                .getOrNull() ?: return
            if (sentences.isEmpty()) {
                if (++emptySections > 3) return
                section += 1
                continue
            }
            emptySections = 0
            _state.update { it.copy(section = section, total = sentences.size, sentence = 0) }
            withContext(Dispatchers.Main) {
                player.clearMediaItems()
                player.prepare()
                player.playWhenReady = true
            }
            for ((index, text) in sentences.withIndex()) {
                // Keep a small look-ahead buffer instead of synthesizing the entire chapter.
                while (true) {
                    val ahead = withContext(Dispatchers.Main) {
                        player.mediaItemCount - player.currentMediaItemIndex
                    }
                    if (ahead < MAX_AHEAD) break
                    delay(250)
                }
                val audio = runCatching { engine.ttsSynthesize(text, s.voiceId, s.lang, s.rate) }
                    .onFailure { e -> _state.update { it.copy(error = e.message) } }
                    .getOrNull()
                if (audio == null) {
                    if (++failures >= MAX_CONSECUTIVE_FAILURES) return
                    continue
                }
                failures = 0
                _state.update { it.copy(preparing = false, error = null) }
                val item = MediaItem.Builder()
                    .setMediaId(index.toString())
                    .setUri(Uri.fromFile(File(audio.audioPath)))
                    .setMediaMetadata(
                        MediaMetadata.Builder().setTitle(text).setArtist(bookTitle).build(),
                    )
                    .build()
                withContext(Dispatchers.Main) {
                    player.addMediaItem(item)
                    if (player.playbackState == Player.STATE_IDLE) player.prepare()
                }
            }
            // Wait until the whole section has been spoken.
            while (true) {
                val finished = withContext(Dispatchers.Main) {
                    player.playbackState == Player.STATE_ENDED || player.mediaItemCount == 0
                }
                if (finished) break
                delay(300)
            }
            section += 1
        }
    }

    fun togglePause() {
        val p = playerFlow.value ?: return
        scope.launch(Dispatchers.Main) { p.playWhenReady = !p.playWhenReady }
    }

    fun stop(ctx: Context) {
        job?.cancel()
        scope.launch(Dispatchers.Main) {
            playerFlow.value?.run {
                stop()
                clearMediaItems()
            }
            _state.update { it.copy(active = false, playing = false, preparing = false) }
            val app = ctx.applicationContext
            app.stopService(Intent(app, TtsPlaybackService::class.java))
        }
    }
}
