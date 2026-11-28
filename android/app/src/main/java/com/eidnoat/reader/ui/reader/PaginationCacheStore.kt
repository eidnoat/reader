package com.eidnoat.reader.ui.reader

import android.content.Context
import java.io.File
import java.security.MessageDigest

internal object PaginationCacheCodec {
    private const val MAX_ENTRIES_PER_BOOK = 4

    fun encode(entries: LinkedHashMap<String, List<Int>>): String {
        val trimmed = entries.entries.toList().takeLast(MAX_ENTRIES_PER_BOOK)
        val sb = StringBuilder(256)
        sb.append('[')
        trimmed.forEachIndexed { idx, (key, pages) ->
            if (idx > 0) sb.append(',')
            sb.append("{\"k\":")
            appendJsonString(sb, key)
            sb.append(",\"p\":[")
            pages.forEachIndexed { pIdx, p ->
                if (pIdx > 0) sb.append(',')
                sb.append(p.coerceAtLeast(1))
            }
            sb.append("]}")
        }
        sb.append(']')
        return sb.toString()
    }

    fun decode(raw: String): LinkedHashMap<String, List<Int>> {
        val result = LinkedHashMap<String, List<Int>>()
        val trimmed = raw.trim()
        if (!trimmed.startsWith("[")) return result
        val wrapped = """{"entries":$trimmed}"""
        val parsed = parseMiniJsonObject(wrapped)
        val list = parsed["entries"] as? List<*> ?: return result
        for (item in list) {
            val obj = item as? Map<*, *> ?: continue
            val key = obj["k"] as? String ?: continue
            val rawPages = obj["p"] as? List<*> ?: continue
            val pages = rawPages.mapNotNull { (it as? Number)?.toInt()?.coerceAtLeast(1) }
            if (key.isNotEmpty() && pages.isNotEmpty()) {
                result[key] = pages
            }
        }
        return result
    }

    fun putLru(
        existing: LinkedHashMap<String, List<Int>>,
        layoutKey: String,
        pages: List<Int>,
    ): LinkedHashMap<String, List<Int>> {
        val next = LinkedHashMap<String, List<Int>>(existing.size + 1)
        for ((k, v) in existing) {
            if (k != layoutKey) next[k] = v
        }
        next[layoutKey] = pages.map { it.coerceAtLeast(1) }
        while (next.size > MAX_ENTRIES_PER_BOOK) {
            val oldest = next.keys.firstOrNull() ?: break
            next.remove(oldest)
        }
        return next
    }

    private fun appendJsonString(sb: StringBuilder, s: String) {
        sb.append('"')
        for (ch in s) {
            when (ch) {
                '\\' -> sb.append("\\\\")
                '"' -> sb.append("\\\"")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                else -> sb.append(ch)
            }
        }
        sb.append('"')
    }
}

object PaginationCacheStore {
    private val lock = Any()

    private fun cacheFile(context: Context, bookId: String): File {
        val dir = File(context.applicationContext.cacheDir, "pagination_cache")
        if (!dir.exists()) dir.mkdirs()
        val digest = MessageDigest.getInstance("SHA-256").digest(bookId.toByteArray(Charsets.UTF_8))
        val hex = digest.joinToString("") { "%02x".format(it) }.take(32)
        return File(dir, "$hex.json")
    }

    fun load(context: Context, bookId: String, layoutKey: String, expectedSections: Int): List<Int>? {
        if (bookId.isBlank() || layoutKey.isBlank() || expectedSections <= 0) return null
        return synchronized(lock) {
            runCatching {
                val file = cacheFile(context, bookId)
                if (!file.exists()) return@runCatching null
                val map = PaginationCacheCodec.decode(file.readText(Charsets.UTF_8))
                val pages = map[layoutKey] ?: return@runCatching null
                if (pages.size == expectedSections) pages else null
            }.getOrNull()
        }
    }

    fun save(context: Context, bookId: String, layoutKey: String, pages: List<Int>) {
        if (bookId.isBlank() || layoutKey.isBlank() || pages.isEmpty()) return
        synchronized(lock) {
            runCatching {
                val file = cacheFile(context, bookId)
                val existing = if (file.exists()) {
                    PaginationCacheCodec.decode(file.readText(Charsets.UTF_8))
                } else {
                    LinkedHashMap()
                }
                val updated = PaginationCacheCodec.putLru(existing, layoutKey, pages)
                val tmp = File(file.parentFile, "${file.name}.tmp")
                tmp.writeText(PaginationCacheCodec.encode(updated), Charsets.UTF_8)
                if (!tmp.renameTo(file)) {
                    file.writeText(PaginationCacheCodec.encode(updated), Charsets.UTF_8)
                    tmp.delete()
                }
            }
        }
    }
}
