package com.eidnoat.reader.ui.settings

import uniffi.reader_ffi.TranslationConfigDto
import uniffi.reader_ffi.TranslationFfiException

object TranslationHelpers {
    val COMMON_TARGET_LANGS = listOf(
        "zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "de", "es", "ru",
    )

    const val OPENAI_DEFAULT_BASE_URL = "https://api.openai.com/v1"
    const val OPENAI_DEFAULT_MODEL = "gpt-4o-mini"
    const val AZURE_DEFAULT_BASE_URL = "https://api.cognitive.microsofttranslator.com"

    fun isTranslationAvailable(cfg: TranslationConfigDto?, apiKey: String): Boolean {
        if (cfg == null || !cfg.enabled || !cfg.lastTestOk) return false
        if (cfg.baseUrl.isBlank()) return false
        if (cfg.syncState == "needsPassphraseUnlock") return false
        return if (cfg.preset == "azure") {
            apiKey.isNotBlank()
        } else {
            cfg.model.isNotBlank()
        }
    }

    fun connectionFieldsChanged(
        saved: TranslationConfigDto,
        savedApiKey: String,
        savedHeadersSignature: String,
        draftPreset: String,
        draftBaseUrl: String,
        draftModel: String,
        draftRegion: String,
        draftApiKey: String,
        draftHeadersSignature: String,
    ): Boolean {
        return saved.preset != draftPreset ||
            saved.baseUrl.trim() != draftBaseUrl.trim() ||
            saved.model.trim() != draftModel.trim() ||
            saved.region.trim() != draftRegion.trim() ||
            savedApiKey != draftApiKey ||
            savedHeadersSignature != draftHeadersSignature
    }

    fun canSaveDraft(
        draftPreset: String,
        draftBaseUrl: String,
        draftModel: String,
        draftApiKey: String,
        testedOkForCurrentDraft: Boolean,
    ): Boolean {
        if (draftBaseUrl.isBlank()) return false
        if (draftPreset == "azure") {
            if (draftApiKey.isBlank()) return false
        } else if (draftModel.isBlank()) {
            return false
        }
        return testedOkForCurrentDraft
    }

    fun targetLangDisplayName(code: String, isZh: Boolean): String = when (code) {
        "zh-Hans" -> if (isZh) "中文（简体）" else "Chinese (Simplified)"
        "zh-Hant" -> if (isZh) "中文（繁體）" else "Chinese (Traditional)"
        "en" -> if (isZh) "英语" else "English"
        "ja" -> if (isZh) "日语" else "Japanese"
        "ko" -> if (isZh) "韩语" else "Korean"
        "fr" -> if (isZh) "法语" else "French"
        "de" -> if (isZh) "德语" else "German"
        "es" -> if (isZh) "西班牙语" else "Spanish"
        "ru" -> if (isZh) "俄语" else "Russian"
        else -> code
    }

    fun mapErrorCode(err: Throwable): String = when (err) {
        is TranslationFfiException.NotConfigured -> "notConfigured"
        is TranslationFfiException.InvalidInput -> "invalidInput"
        is TranslationFfiException.Auth -> "auth"
        is TranslationFfiException.Quota -> "quota"
        is TranslationFfiException.ModelNotFound -> "modelNotFound"
        is TranslationFfiException.BadResponse -> "badResponse"
        is TranslationFfiException.Timeout -> "timeout"
        is TranslationFfiException.Cancelled -> "cancelled"
        is TranslationFfiException.BadPassphrase -> "badPassphrase"
        is TranslationFfiException.Storage -> "storage"
        else -> "network"
    }
}
