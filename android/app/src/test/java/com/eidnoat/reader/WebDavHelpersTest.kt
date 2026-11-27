package com.eidnoat.reader

import com.eidnoat.reader.ui.webdav.isImportableName
import com.eidnoat.reader.ui.webdav.normalizeRemoteDir
import com.eidnoat.reader.ui.webdav.parentRemoteDir
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WebDavHelpersTest {
    @Test
    fun normalizesDirs() {
        assertEquals("/", normalizeRemoteDir(""))
        assertEquals("/", normalizeRemoteDir("/"))
        assertEquals("/a/b", normalizeRemoteDir(" a/b/ "))
    }

    @Test
    fun computesParent() {
        assertEquals("/", parentRemoteDir("/"))
        assertEquals("/", parentRemoteDir("/a"))
        assertEquals("/a", parentRemoteDir("/a/b"))
    }

    @Test
    fun importableExtensions() {
        assertTrue(isImportableName("Book.EPUB"))
        assertTrue(isImportableName("a.txt"))
        assertFalse(isImportableName("a.zip"))
        assertFalse(isImportableName("noext"))
    }
}
