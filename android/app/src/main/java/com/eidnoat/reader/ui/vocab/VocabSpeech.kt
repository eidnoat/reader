package com.eidnoat.reader.ui.vocab

import android.content.Context
import android.speech.tts.TextToSpeech
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import com.eidnoat.reader.core.ReaderCoreHolder
import com.eidnoat.reader.core.SecureCredentialStore
import com.eidnoat.reader.ui.settings.TranslationHelpers
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.TranslationHeaderDto
import uniffi.reader_ffi.TranslationSecretsDto
import java.util.Locale
import java.util.UUID

/**
 * Lightweight standalone system TTS wrapper for speaking words and example
 * sentences inside the word card without disturbing the book's `TtsPlayer`.
 */
class VocabSpeaker(context: Context) {
    private var ready = false
    private var pendingText: String? = null
    private var tts: TextToSpeech? = null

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
            }
        }
    }

    fun speak(text: String) {
        val clean = text.trim()
        if (clean.isEmpty()) return
        if (!ready) {
            pendingText = clean
            return
        }
        tts?.speak(clean, TextToSpeech.QUEUE_FLUSH, null, "vocab-${UUID.randomUUID()}")
    }

    fun shutdown() {
        pendingText = null
        ready = false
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
