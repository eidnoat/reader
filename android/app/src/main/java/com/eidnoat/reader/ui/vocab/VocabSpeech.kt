package com.eidnoat.reader.ui.vocab

import android.content.Context
import android.media.MediaPlayer
import android.speech.tts.TextToSpeech
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import com.eidnoat.reader.core.ReaderCoreHolder
import com.eidnoat.reader.core.SecureCredentialStore
import com.eidnoat.reader.ui.settings.TranslationHelpers
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.TranslationHeaderDto
import uniffi.reader_ffi.TranslationSecretsDto
import java.util.Locale
import java.util.UUID

/**
 * Lightweight standalone TTS wrapper for speaking words and example sentences
 * inside the word card without disturbing the book's `TtsPlayer`.
 *
 * Uses system `TextToSpeech` first (requires `<queries>` for `TTS_SERVICE` on
 * Android 11+) and falls back to `ReaderCoreHolder.engine().ttsSynthesize` if
 * the device has no working system TTS engine.
 */
class VocabSpeaker(context: Context) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var ready = false
    private var initFailed = false
    private var pendingText: String? = null
    private var tts: TextToSpeech? = null
    private var mediaPlayer: MediaPlayer? = null
    private var synthJob: Job? = null

    init {
        val appContext = context.applicationContext
        tts = TextToSpeech(appContext) { status ->
            if (status == TextToSpeech.SUCCESS) {
                val engine = tts ?: return@TextToSpeech
                val langRes = engine.setLanguage(Locale.US)
                if (langRes == TextToSpeech.LANG_MISSING_DATA || langRes == TextToSpeech.LANG_NOT_SUPPORTED) {
                    engine.setLanguage(Locale.ENGLISH)
                }
                ready = true
                pendingText?.let { queued ->
                    pendingText = null
                    speak(queued)
                }
            } else {
                initFailed = true
                pendingText?.let { queued ->
                    pendingText = null
                    speakWithCoreFallback(queued)
                }
            }
        }
    }

    fun speak(text: String) {
        val clean = text.trim()
        if (clean.isEmpty()) return
        if (initFailed) {
            speakWithCoreFallback(clean)
            return
        }
        if (!ready) {
            pendingText = clean
            return
        }
        val res = tts?.speak(clean, TextToSpeech.QUEUE_FLUSH, null, "vocab-${UUID.randomUUID()}")
        if (res != TextToSpeech.SUCCESS) {
            speakWithCoreFallback(clean)
        }
    }

    private fun speakWithCoreFallback(text: String) {
        synthJob?.cancel()
        synthJob = scope.launch {
            val audio = withContext(Dispatchers.IO) {
                runCatching {
                    ReaderCoreHolder.engine().ttsSynthesize(text, "en-US-AriaNeural", "en-US", 1.0)
                }.getOrNull()
            } ?: return@launch
            runCatching {
                mediaPlayer?.release()
                mediaPlayer = MediaPlayer().apply {
                    setDataSource(audio.audioPath)
                    setOnCompletionListener { mp ->
                        mp.release()
                        if (mediaPlayer === mp) mediaPlayer = null
                    }
                    prepare()
                    start()
                }
            }
        }
    }

    fun shutdown() {
        pendingText = null
        ready = false
        synthJob?.cancel()
        synthJob = null
        scope.cancel()
        runCatching {
            mediaPlayer?.stop()
            mediaPlayer?.release()
        }
        mediaPlayer = null
        tts?.stop()
        tts?.shutdown()
        tts = null
    }
}

@Composable
fun rememberVocabSpeaker(): VocabSpeaker {
    val context = LocalContext.current
    val speaker = remember(context.applicationContext) { VocabSpeaker(context) }
    DisposableEffect(speaker) {
        onDispose { speaker.shutdown() }
    }
    return speaker
}

suspend fun isVocabTranslationAvailable(context: Context): Boolean = withContext(Dispatchers.IO) {
    runCatching {
        val cfg = ReaderCoreHolder.engine().translationLoadConfig()
        if (!cfg.enabled || !cfg.lastTestOk) return@runCatching false
        val sec = SecureCredentialStore(context.applicationContext).loadTranslationSecrets()
        TranslationHelpers.isTranslationAvailable(cfg, sec.apiKey)
    }.getOrDefault(false)
}

suspend fun translateVocabSentence(
    context: Context,
    bookId: String,
    text: String,
): Result<String> = withContext(Dispatchers.IO) {
    runCatching {
        val sec = SecureCredentialStore(context.applicationContext).loadTranslationSecrets()
        val secretsDto = TranslationSecretsDto(
            apiKey = sec.apiKey,
            extraHeaders = sec.extraHeaders.map { TranslationHeaderDto(it.name, it.value) },
        )
        val reqId = "vocab-tr-${UUID.randomUUID()}"
        ReaderCoreHolder.engine()
            .translateSelection(reqId, bookId, text, false, secretsDto)
            .text
    }
}
