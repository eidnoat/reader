package com.eidnoat.reader

import com.eidnoat.reader.tts.MAX_TTS_RATE
import com.eidnoat.reader.tts.MIN_TTS_RATE
import com.eidnoat.reader.tts.TtsPlaylistEntry
import com.eidnoat.reader.tts.clampTtsRate
import com.eidnoat.reader.tts.encodeTtsMediaId
import com.eidnoat.reader.tts.findStartingSentenceIndex
import com.eidnoat.reader.tts.formatRemainingTimer
import com.eidnoat.reader.tts.parseTtsMediaId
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

    @Test
    fun findsStartingSentenceFromVisibleSnippet() {
        val sentences = listOf(
            "第一章 启程。",
            "唐肃宗应该以大军坐镇关中平原最西边的凤翔。",
            "随后以山西为根基，利用山地势进行机动战。",
        )
        assertEquals(0, findStartingSentenceIndex(sentences, null))
        assertEquals(1, findStartingSentenceIndex(sentences, "坐镇 关中 平原 最西边 的 凤翔"))
        assertEquals(2, findStartingSentenceIndex(sentences, "随后以山西为根基"))
        assertEquals(0, findStartingSentenceIndex(sentences, "完全不匹配的片段"))
    }

    @Test
    fun encodesAndParsesPlaylistMediaIdsSafely() {
        val id = encodeTtsMediaId(sectionIndex = 12, sentenceIndex = 4, sentenceTotal = 35)
        assertEquals("12:4:35", id)
        assertEquals(TtsPlaylistEntry(12, 4, 35), parseTtsMediaId(id))
        assertNull(parseTtsMediaId(null))
        assertNull(parseTtsMediaId(""))
        assertNull(parseTtsMediaId("preview"))
        assertNull(parseTtsMediaId("1:2"))
        assertNull(parseTtsMediaId("-1:0:5"))
        assertNull(parseTtsMediaId("1:5:5"))
        assertNull(parseTtsMediaId("1:0:0"))
    }
}
