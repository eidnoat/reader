package com.eidnoat.reader

import com.eidnoat.reader.tts.MAX_TTS_RATE
import com.eidnoat.reader.tts.MIN_TTS_RATE
import com.eidnoat.reader.tts.clampTtsRate
import com.eidnoat.reader.tts.formatRemainingTimer
import com.eidnoat.reader.tts.previewSampleText
import com.eidnoat.reader.tts.sleepDurationMs
import com.eidnoat.reader.tts.voiceLocaleGroup
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TtsHelpersTest {
    @Test
    fun clampsPlaybackRateToSupportedRange() {
        assertEquals(MIN_TTS_RATE, clampTtsRate(0.1), 1e-6)
        assertEquals(2.5, clampTtsRate(2.5), 1e-6)
        assertEquals(MAX_TTS_RATE, clampTtsRate(4.5), 1e-6)
    }

    @Test
    fun mapsSleepTimerModesAndFormatsCountdown() {
        assertNull(sleepDurationMs("off"))
        assertNull(sleepDurationMs("chapter"))
        assertEquals(15L * 60_000L, sleepDurationMs("15m"))
        assertEquals(30L * 60_000L, sleepDurationMs("30m"))
        assertEquals(60L * 60_000L, sleepDurationMs("60m"))
        assertEquals("00:00", formatRemainingTimer(0L))
        assertEquals("01:05", formatRemainingTimer(65_000L))
    }

    @Test
    fun groupsVoiceLocalesAndBuildsPreviewText() {
        assertEquals("中文", voiceLocaleGroup("zh-CN"))
        assertEquals("English", voiceLocaleGroup("en-GB"))
        assertEquals("日韩", voiceLocaleGroup("ja-JP"))
        assertEquals("其他", voiceLocaleGroup("de-DE"))
        assertTrue(previewSampleText("zh-TW").isNotBlank())
        assertTrue(previewSampleText("en-US").contains("Hello"))
    }
}
