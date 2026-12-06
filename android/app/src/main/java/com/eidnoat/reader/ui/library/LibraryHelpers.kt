package com.eidnoat.reader.ui.library

import java.util.Locale

private val HTML_TAG_REGEX = Regex("<[^>]+>")
private val WHITESPACE_REGEX = Regex("\\s+")
private val IMPORT_EXTENSION_REGEX = Regex("\\.[A-Za-z0-9]{1,10}$")
private val ILLEGAL_FILE_CHARS_REGEX = Regex("[\\x00-\\x1F:*?\"<>|]")
private val KNOWN_IMPORT_EXTENSIONS = setOf(".txt", ".epub", ".pdf")

/**
 * Keeps the full file name (stem + extension) under 200 UTF-8 bytes, so it fits Linux's 255-byte
 * name limit and the stricter character limits of other platforms once it is synced as metadata.
 */
const val MAX_IMPORT_FILENAME_BYTES = 200

fun coverPaletteIndex(bookId: String, paletteSize: Int): Int {
    if (paletteSize <= 0) return 0
    val hash = bookId.fold(0) { acc, ch -> (acc * 31 + ch.code) }
    return (hash and Int.MAX_VALUE) % paletteSize
}

/**
 * Builds the file name handed to the Rust engine, which sniffs the format from it. The engine
 * keeps only its basename, so the Chinese display name Android reports (which contains no path
 * separators) is preserved instead of being replaced by `imported_book`. Path separators and
 * file-illegal characters are replaced, and the result is capped at [MAX_IMPORT_FILENAME_BYTES].
 */
fun sanitizeImportFileName(rawName: String?, mimeType: String?): String {
    val cleaned = rawName
        ?.replace(ILLEGAL_FILE_CHARS_REGEX, "_")
        ?.substringAfterLast('/')
        ?.substringAfterLast('\\')
        ?.trim()
        .orEmpty()
        .ifBlank { "imported_book" }
    val extMatch = knownExtensionMatch(cleaned)
    val stem = if (extMatch != null) cleaned.substring(0, extMatch.range.first) else cleaned
    val ext = extMatch?.value ?: mimeTypeDefaultExtension(mimeType)
    return truncateFileNameBytes(stem.ifBlank { "imported_book" } + ext, MAX_IMPORT_FILENAME_BYTES)
}

private fun knownExtensionMatch(name: String): MatchResult? =
    IMPORT_EXTENSION_REGEX.find(name)
        ?.takeIf { it.value.lowercase(Locale.ROOT) in KNOWN_IMPORT_EXTENSIONS }

fun mimeTypeDefaultExtension(mimeType: String?): String =
    when (mimeType?.lowercase(Locale.ROOT)?.substringBefore(';')?.trim()) {
        "application/epub+zip" -> ".epub"
        "application/pdf" -> ".pdf"
        "text/plain" -> ".txt"
        else -> ".txt"
    }

/**
 * Name for a custom font/texture import. The Rust engine rejects the file unless the path carries
 * a supported extension, so the (already sanitized) name is kept here and the caller's temp file
 * must preserve it; the same name is stored as the asset's display name.
 */
fun sanitizeAssetImportName(kind: String, rawName: String?): String {
    val fallback = when (kind) {
        "font" -> ".ttf"
        "texture" -> ".png"
        else -> ".txt"
    }
    val cleaned = rawName
        ?.replace(ILLEGAL_FILE_CHARS_REGEX, "_")
        ?.substringAfterLast('/')
        ?.substringAfterLast('\\')
        ?.trim()
        .orEmpty()
        .ifBlank { "custom$fallback" }
    val base = if (IMPORT_EXTENSION_REGEX.containsMatchIn(cleaned)) cleaned else cleaned + fallback
    return truncateFileNameBytes(base, MAX_IMPORT_FILENAME_BYTES)
}

/**
 * Truncates [name] to [maxBytes] UTF-8 bytes, keeping its extension and never splitting a code point.
 * Any extension-like suffix is kept, not just the book formats: fonts and textures carry `.ttf`,
 * `.otf`, `.woff2` and similar, and dropping them would leave the engine unable to detect a format.
 */
fun truncateFileNameBytes(name: String, maxBytes: Int): String {
    if (name.toByteArray(Charsets.UTF_8).size <= maxBytes) return name
    val extMatch = IMPORT_EXTENSION_REGEX.find(name)?.takeIf { it.range.first > 0 }
    val ext = extMatch?.value.orEmpty()
    val stem = if (extMatch != null) name.substring(0, extMatch.range.first) else name
    val stemBudget = maxBytes - ext.toByteArray(Charsets.UTF_8).size
    val sb = StringBuilder()
    var used = 0
    val iter = stem.codePoints().iterator()
    while (iter.hasNext()) {
        val cp = iter.next()
        val bytes = String(Character.toChars(cp)).toByteArray(Charsets.UTF_8).size
        if (used + bytes > stemBudget) break
        sb.appendCodePoint(cp)
        used += bytes
    }
    return sb.toString().ifBlank { "imported_book" } + ext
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
