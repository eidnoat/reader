package com.eidnoat.reader

import com.eidnoat.reader.ui.library.coverPaletteIndex
import com.eidnoat.reader.ui.library.formatFileSize
import com.eidnoat.reader.ui.library.readingStatusLabel
import com.eidnoat.reader.ui.library.sanitizeImportFileName
import com.eidnoat.reader.ui.library.stripHtmlTagsForPreview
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
    fun formatFileSizeAndStatusLabelsMatchExpected() {
        assertEquals("512 B", formatFileSize(512))
        assertEquals("2.0 KB", formatFileSize(2048))
        assertEquals("1.5 MB", formatFileSize(1572864))
        assertEquals("在读", readingStatusLabel("reading"))
        assertEquals("未读", readingStatusLabel("unknown"))
    }

    @Test
    fun stripHtmlTagsForPreviewExtractsReadableParagraphs() {
        val xhtml = "<article><h1>第一章</h1><p>你好 &amp; 欢迎</p><p>第二行内容</p></article>"
        val preview = stripHtmlTagsForPreview(xhtml, maxChars = 100)
        assertEquals("第一章\n\n你好 & 欢迎\n\n第二行内容", preview)
    }
}
