package com.eidnoat.reader

import com.eidnoat.reader.ui.library.MAX_IMPORT_FILENAME_BYTES
import com.eidnoat.reader.ui.library.coverPaletteIndex
import com.eidnoat.reader.ui.library.formatFileSize
import com.eidnoat.reader.ui.library.sanitizeAssetImportName
import com.eidnoat.reader.ui.library.sanitizeImportFileName
import com.eidnoat.reader.ui.library.stripHtmlTagsForPreview
import com.eidnoat.reader.ui.library.truncateFileNameBytes
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class LibraryHelpersTest {
    @Test
    fun coverPaletteIndexIsDeterministicAndBounded() {
        val idx1 = coverPaletteIndex("0123456789abcdef0123456789abcdef", 6)
        val idx2 = coverPaletteIndex("0123456789abcdef0123456789abcdef", 6)
        assertEquals(idx1, idx2)
        assertTrue(idx1 in 0 until 6)
        assertTrue(coverPaletteIndex("", 6) in 0 until 6)
    }

    @Test
    fun sanitizeImportFileNameStripsPathAndInfersExtension() {
        assertEquals(
            "three_body.epub",
            sanitizeImportFileName("/storage/emulated/0/Download/three_body", "application/epub+zip"),
        )
        assertEquals(
            "manual.pdf",
            sanitizeImportFileName("manual.pdf", "application/pdf"),
        )
        assertEquals(
            "notes_test.txt",
            sanitizeImportFileName("notes:test", "text/plain"),
        )
        assertEquals(
            "imported_book.txt",
            sanitizeImportFileName(null, null),
        )
    }

    @Test
    fun sanitizeImportFileNameCapsUtf8ByteLength() {
        val longChinese = "三体".repeat(120) + ".txt"
        val result = sanitizeImportFileName(longChinese, "text/plain")
        assertTrue(result.toByteArray(Charsets.UTF_8).size <= MAX_IMPORT_FILENAME_BYTES)
        assertTrue(result.endsWith(".txt"))
        assertTrue(result.startsWith("三体"))

        val longAscii = "a".repeat(300) + ".epub"
        val asciiResult = sanitizeImportFileName(longAscii, null)
        assertTrue(asciiResult.toByteArray(Charsets.UTF_8).size <= MAX_IMPORT_FILENAME_BYTES)
        assertTrue(asciiResult.endsWith(".epub"))
    }

    @Test
    fun sanitizeImportFileNameKeepsShortNamesIntact() {
        val name = "三体 第一部：黑暗森林.txt"
        assertEquals(name, sanitizeImportFileName(name, "text/plain"))
    }

    @Test
    fun truncateFileNameBytesNeverSplitsCodePoints() {
        // "é" is 2 UTF-8 bytes and ".pdf" leaves a 3-byte stem budget: a naive byte cut would
        // split the second "é", so exactly one whole character must survive.
        val result = truncateFileNameBytes("é".repeat(10) + ".pdf", 7)
        assertEquals("é.pdf", result)
    }

    @Test
    fun truncateFileNameBytesReplacesEmptyStemWithFallback() {
        // A 3-byte CJK char does not fit in the 1-byte stem budget left by ".txt".
        assertEquals("imported_book.txt", truncateFileNameBytes("字".repeat(10) + ".txt", 4))
    }

    @Test
    fun sanitizeAssetImportNameKeepsExtensionAndCapsLength() {
        assertEquals("font ttf", "思源宋体.ttf", sanitizeAssetImportName("font", "思源宋体.ttf"))
        assertEquals("texture tex:png", "tex_png.png", sanitizeAssetImportName("texture", "tex:png"))
        assertEquals("font imported", "imported.ttf", sanitizeAssetImportName("font", "imported"))
        assertEquals("font null", "custom.ttf", sanitizeAssetImportName("font", null))
        assertEquals("texture blank", "custom.png", sanitizeAssetImportName("texture", "   "))

        val long = "字体".repeat(120) + ".otf"
        val result = sanitizeAssetImportName("font", long)
        assertTrue(result.toByteArray(Charsets.UTF_8).size <= MAX_IMPORT_FILENAME_BYTES)
        assertTrue(result.endsWith(".otf"))
        assertTrue(result.startsWith("字体"))
    }

    @Test
    fun formatFileSizeMatchesExpected() {
        assertEquals("512 B", formatFileSize(512))
        assertEquals("2.0 KB", formatFileSize(2048))
        assertEquals("1.5 MB", formatFileSize(1572864))
    }

    @Test
    fun stripHtmlTagsForPreviewExtractsReadableParagraphs() {
        val xhtml = "<article><h1>第一章</h1><p>你好 &amp; 欢迎</p><p>第二行内容</p></article>"
        val preview = stripHtmlTagsForPreview(xhtml, maxChars = 100)
        assertEquals("第一章\n\n你好 & 欢迎\n\n第二行内容", preview)
    }
}
