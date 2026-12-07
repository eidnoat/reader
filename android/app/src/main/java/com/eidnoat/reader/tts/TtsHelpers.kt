package com.eidnoat.reader.tts

/** Pure Kotlin helpers for TTS speed bounds, locale grouping, and sleep timers. */

const val MIN_TTS_RATE: Double = 0.5
const val MAX_TTS_RATE: Double = 3.0

fun clampTtsRate(rate: Double): Double = rate.coerceIn(MIN_TTS_RATE, MAX_TTS_RATE)

val SLEEP_TIMER_OPTIONS: List<Pair<String, String>> = listOf(
    "off" to "关闭",
    "15m" to "15分钟",
    "30m" to "30分钟",
    "60m" to "60分钟",
    "chapter" to "读完本章",
)

fun sleepDurationMs(mode: String): Long? = when (mode) {
    "15m" -> 15L * 60_000L
    "30m" -> 30L * 60_000L
    "60m" -> 60L * 60_000L
    else -> null
}

fun voiceLocaleGroup(lang: String): String {
    val low = lang.trim().lowercase()
    return when {
        low.startsWith("zh") -> "中文"
        low.startsWith("en") -> "English"
        low.startsWith("ja") || low.startsWith("ko") -> "日韩"
        else -> "其他"
    }
}

fun previewSampleText(lang: String): String {
    val low = lang.trim().lowercase()
    return when {
        low.startsWith("zh") -> "你好，欢迎使用轻量电子书阅读器语音朗读功能。"
        low.startsWith("ja") -> "こんにちは、音声読み上げ機能のテストです。"
        low.startsWith("ko") -> "안녕하세요, 음성 읽기 기능 테스트입니다."
        low.startsWith("fr") -> "Bonjour, ceci est un test de lecture vocale."
        low.startsWith("de") -> "Hallo, dies ist ein Test der Vorlesefunktion."
        low.startsWith("es") -> "Hola, esta es una prueba de lectura en voz alta."
        low.startsWith("ru") -> "Здравствуйте, это проверка функции чтения вслух."
        else -> "Hello, this is a voice preview from Reader."
    }
}

fun formatRemainingTimer(ms: Long): String {
    val totalSec = (ms.coerceAtLeast(0L) + 999L) / 1000L
    val mins = totalSec / 60L
    val secs = totalSec % 60L
    val mm = if (mins < 10L) "0$mins" else "$mins"
    val ss = if (secs < 10L) "0$secs" else "$secs"
    return "$mm:$ss"
}

private val TTS_NORM_REGEX = Regex("[\\s\\u00AD\\u200B-\\u200D\\uFEFF]+")
private val TTS_PUNCT_REGEX = Regex("[\\p{P}\\p{S}]+")

fun findStartingSentenceIndex(sentences: List<String>, visibleSnippet: String?): Int {
    if (sentences.isEmpty() || visibleSnippet.isNullOrBlank()) return 0
    val normSnippet = visibleSnippet.replace(TTS_NORM_REGEX, "").lowercase()
    if (normSnippet.length < 2) return 0
    val probes = listOf(16, 10, 5)
        .filter { normSnippet.length >= it }
        .map { normSnippet.take(it) } + listOf(normSnippet)

    val normSentences = sentences.map { it.replace(TTS_NORM_REGEX, "").lowercase() }
    for (probe in probes) {
        val exact = normSentences.indexOfFirst { it.contains(probe) }
        if (exact >= 0) return exact
    }
    if (normSentences.size >= 2) {
        for (probe in probes.take(2)) {
            for (i in 0 until normSentences.size - 1) {
                val joined = normSentences[i] + normSentences[i + 1]
                val offset = joined.indexOf(probe)
                if (offset >= 0) {
                    return if (offset < normSentences[i].length) i else i + 1
                }
            }
        }
    }
    val strippedSnippet = normSnippet.replace(TTS_PUNCT_REGEX, "")
    if (strippedSnippet.length >= 4) {
        val strippedProbes = listOf(16, 10, 5)
            .filter { strippedSnippet.length >= it }
            .map { strippedSnippet.take(it) } + listOf(strippedSnippet)
        val strippedSentences = normSentences.map { it.replace(TTS_PUNCT_REGEX, "") }
        for (probe in strippedProbes) {
            val exact = strippedSentences.indexOfFirst { it.contains(probe) }
            if (exact >= 0) return exact
        }
    }
    return 0
}

data class TtsPlaylistEntry(
    val sectionIndex: Int,
    val sentenceIndex: Int,
    val sentenceTotal: Int,
)

fun encodeTtsMediaId(sectionIndex: Int, sentenceIndex: Int, sentenceTotal: Int): String =
    "$sectionIndex:$sentenceIndex:$sentenceTotal"

fun parseTtsMediaId(mediaId: String?): TtsPlaylistEntry? {
    val raw = mediaId?.trim() ?: return null
    if (raw.isEmpty()) return null
    val parts = raw.split(':')
    if (parts.size != 3) return null
    val section = parts[0].toIntOrNull() ?: return null
    val sentence = parts[1].toIntOrNull() ?: return null
    val total = parts[2].toIntOrNull() ?: return null
    if (section < 0 || sentence < 0 || total <= 0 || sentence >= total) return null
    return TtsPlaylistEntry(
        sectionIndex = section,
        sentenceIndex = sentence,
        sentenceTotal = total,
    )
}
