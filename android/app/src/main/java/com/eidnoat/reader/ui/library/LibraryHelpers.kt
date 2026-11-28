package com.eidnoat.reader.ui.library

import androidx.compose.runtime.Composable
import androidx.compose.ui.res.stringResource
import com.eidnoat.reader.R
import java.util.Locale

private val HTML_TAG_REGEX = Regex("<[^>]+>")
private val WHITESPACE_REGEX = Regex("\\s+")

fun coverPaletteIndex(bookId: String, paletteSize: Int): Int {
    if (paletteSize <= 0) return 0
    val hash = bookId.fold(0) { acc, ch -> (acc * 31 + ch.code) }
    return (hash and Int.MAX_VALUE) % paletteSize
}

fun sanitizeImportFileName(rawName: String?, mimeType: String?): String {
    val base = rawName
        ?.substringAfterLast('/')
        ?.substringAfterLast('\\')
        ?.trim()
        .orEmpty()
        .replace(Regex("[\\x00-\\x1F:*?\"<>|]"), "_")
        .ifBlank { "imported_book" }

    val lower = base.lowercase(Locale.ROOT)
    if (lower.endsWith(".txt") || lower.endsWith(".epub") || lower.endsWith(".pdf")) {
        return base
    }
    val inferredExt = when (mimeType?.lowercase(Locale.ROOT)?.substringBefore(';')?.trim()) {
        "application/epub+zip" -> ".epub"
        "application/pdf" -> ".pdf"
        "text/plain" -> ".txt"
        else -> ".txt"
    }
    return "$base$inferredExt"
}

fun formatFileSize(bytes: Long): String {
    if (bytes < 0L) return "0 B"
    if (bytes < 1024L) return "$bytes B"
    val kb = bytes / 1024.0
    if (kb < 1024.0) return String.format(Locale.US, "%.1f KB", kb)
    val mb = kb / 1024.0
    if (mb < 1024.0) return String.format(Locale.US, "%.1f MB", mb)
    val gb = mb / 1024.0
    return String.format(Locale.US, "%.2f GB", gb)
}

fun readingStatusLabel(status: String): String = when (status.lowercase(Locale.ROOT)) {
    "reading" -> "在读"
    "finished" -> "已读"
    "abandoned" -> "弃读"
    else -> "未读"
}

@Composable
fun localizedReadingStatus(status: String): String = when (status.lowercase(Locale.ROOT)) {
    "reading" -> stringResource(R.string.status_reading)
    "finished" -> stringResource(R.string.status_finished)
    "abandoned" -> stringResource(R.string.status_abandoned)
    else -> stringResource(R.string.status_unread)
}

fun stripHtmlTagsForPreview(xhtml: String, maxChars: Int = 500): String {
    val normalized = xhtml
        .replace(Regex("(?i)<br\\s*/?>"), "\n")
        .replace(Regex("(?i)</(?:p|div|h[1-6]|li)>"), "\n")
        .replace(HTML_TAG_REGEX, "")
        .replace("&amp;", "&")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&nbsp;", " ")
        .lines()
        .map { it.replace(WHITESPACE_REGEX, " ").trim() }
        .filter { it.isNotEmpty() }
        .joinToString("\n\n")

    return if (normalized.length <= maxChars) {
        normalized
    } else {
        normalized.take(maxChars).trimEnd() + "…"
    }
}
