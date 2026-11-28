package com.eidnoat.reader

import com.eidnoat.reader.ui.reader.findSearchMatchRanges
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ReaderSearchHelpersTest {
    @Test
    fun findsSingleAndMultiCharCjkOccurrences() {
        val text = "许芝低声道，这事怕只有许公子与许芝自己知道。"
        val single = findSearchMatchRanges(text, "许")
        assertEquals(listOf(0..0, 11..11, 15..15), single)

        val pair = findSearchMatchRanges(text, "许芝")
        assertEquals(listOf(0..1, 15..16), pair)
    }

    @Test
    fun matchesCaseInsensitivelyWithoutOverlap() {
        val text = "Coffeehouse near Harbor vs COFFEE"
        val ranges = findSearchMatchRanges(text, "coffee")
        assertEquals(listOf(0..5, 27..32), ranges)
        assertTrue(findSearchMatchRanges(text, "   ").isEmpty())
    }
}
