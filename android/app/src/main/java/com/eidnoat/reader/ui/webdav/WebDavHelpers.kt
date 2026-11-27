package com.eidnoat.reader.ui.webdav

/** Pure helpers (unit-tested) for the WebDAV screens. */

fun normalizeRemoteDir(path: String): String {
    val t = path.trim().trim('/')
    return if (t.isEmpty()) "/" else "/$t"
}

fun parentRemoteDir(path: String): String {
    val n = normalizeRemoteDir(path)
    if (n == "/") return "/"
    val idx = n.lastIndexOf('/')
    return if (idx <= 0) "/" else n.substring(0, idx)
}

fun isImportableName(name: String): Boolean {
    val ext = name.substringAfterLast('.', "").lowercase()
    return ext == "txt" || ext == "epub" || ext == "pdf"
}

val conflictPolicies: List<Pair<String, String>> = listOf(
    "silent" to "自动(以最新为准)",
    "prompt" to "冲突时询问",
    "send" to "始终以本机为准",
    "receive" to "始终以云端为准",
)

fun formatBytes(size: ULong?): String {
    if (size == null) return ""
    val b = size.toDouble()
    return when {
        b < 1024 -> "${size} B"
        b < 1024 * 1024 -> "${(b / 1024).toInt()} KB"
        else -> "${(b * 10 / (1024 * 1024)).toInt() / 10.0} MB"
    }
}
