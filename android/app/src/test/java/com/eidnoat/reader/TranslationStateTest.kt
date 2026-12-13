package com.eidnoat.reader.ui.settings

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.reader_ffi.TranslationConfigDto
import uniffi.reader_ffi.TranslationFfiException

class TranslationStateTest {
    private fun baseConfig(
        enabled: Boolean = true,
        preset: String = "openai",
        baseUrl: String = "https://api.openai.com/v1",
        model: String = "gpt-4o-mini",
        lastTestOk: Boolean = true,
        syncState: String = "localOnly",
    ) = TranslationConfigDto(
        enabled = enabled,
        preset = preset,
        baseUrl = baseUrl,
        model = model,
        defaultTargetLang = "zh-Hans",
        lastTestOk = lastTestOk,
        syncState = syncState,
        updatedAt = 100L,
        clearedAt = 0L,
    )

    @Test
    fun availabilityRequiresEnabledTestedAndValidCredentials() {
        assertTrue(TranslationHelpers.isTranslationAvailable(baseConfig(), "sk-123"))
        assertFalse(TranslationHelpers.isTranslationAvailable(baseConfig(enabled = false), "sk-123"))
        assertFalse(TranslationHelpers.isTranslationAvailable(baseConfig(lastTestOk = false), "sk-123"))
        assertFalse(TranslationHelpers.isTranslationAvailable(baseConfig(), ""))
        // custom preset allows empty key
        assertTrue(TranslationHelpers.isTranslationAvailable(baseConfig(preset = "custom"), ""))
        // needsPassphraseUnlock hides entry
        assertFalse(
            TranslationHelpers.isTranslationAvailable(
                baseConfig(syncState = "needsPassphraseUnlock"),
                "sk-123",
            ),
        )
    }

    @Test
    fun retestGatingDetectsConnectionChangesAndAllowsSaveOnlyAfterTest() {
        val saved = baseConfig()
        assertFalse(
            TranslationHelpers.connectionFieldsChanged(
                saved = saved,
                savedApiKey = "sk-1",
                savedHeadersSignature = "",
                draftPreset = "openai",
                draftBaseUrl = "https://api.openai.com/v1",
                draftModel = "gpt-4o-mini",
                draftApiKey = "sk-1",
                draftHeadersSignature = "",
            ),
        )
        assertTrue(
            TranslationHelpers.connectionFieldsChanged(
                saved = saved,
                savedApiKey = "sk-1",
                savedHeadersSignature = "",
                draftPreset = "openai",
                draftBaseUrl = "https://api.openai.com/v1",
                draftModel = "gpt-4o",
                draftApiKey = "sk-1",
                draftHeadersSignature = "",
            ),
        )

        assertFalse(
            TranslationHelpers.canSaveDraft(
                draftPreset = "openai",
                draftBaseUrl = "https://api.openai.com/v1",
                draftModel = "gpt-4o-mini",
                draftApiKey = "sk-1",
                testedOkForCurrentDraft = false,
            ),
        )
        assertTrue(
            TranslationHelpers.canSaveDraft(
                draftPreset = "openai",
                draftBaseUrl = "https://api.openai.com/v1",
                draftModel = "gpt-4o-mini",
                draftApiKey = "sk-1",
                testedOkForCurrentDraft = true,
            ),
        )
    }

    @Test
    fun mapsTargetLangNamesAndErrorCodes() {
        assertEquals("中文（简体）", TranslationHelpers.targetLangDisplayName("zh-Hans", isZh = true))
        assertEquals("Japanese", TranslationHelpers.targetLangDisplayName("ja", isZh = false))
        assertEquals("auth", TranslationHelpers.mapErrorCode(TranslationFfiException.Auth("bad")))
        assertEquals("quota", TranslationHelpers.mapErrorCode(TranslationFfiException.Quota("429")))
        assertEquals("badPassphrase", TranslationHelpers.mapErrorCode(TranslationFfiException.BadPassphrase("bad")))
    }
}
