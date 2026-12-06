package com.eidnoat.reader

import com.eidnoat.reader.ui.webdav.BookStateSyncCoalescer
import com.eidnoat.reader.ui.webdav.isImportableName
import com.eidnoat.reader.ui.webdav.normalizeRemoteDir
import com.eidnoat.reader.ui.webdav.parentRemoteDir
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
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

    @Test
    fun bookStateCoalescerCombinesRapidDebouncedEdits() {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val coalescer = BookStateSyncCoalescer(
                scope = scope,
                debounceMs = 80L,
                dispatchCallbacksOnMain = false,
            )
            val synced = Collections.synchronizedList(mutableListOf<String>())
            val done = CountDownLatch(1)

            coalescer.trigger("b1", debounced = true) { synced.add("b1") }
            coalescer.trigger("b1", debounced = true) { synced.add("b1") }
            coalescer.trigger("b1", debounced = true, onSynced = { done.countDown() }) {
                synced.add("b1")
            }

            assertTrue(done.await(3, TimeUnit.SECONDS))
            assertEquals(listOf("b1"), synced.toList())
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun bookStateCoalescerImmediateTriggerFlushesPendingDebounce() {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val coalescer = BookStateSyncCoalescer(
                scope = scope,
                debounceMs = 5_000L,
                dispatchCallbacksOnMain = false,
            )
            val synced = Collections.synchronizedList(mutableListOf<String>())
            val done = CountDownLatch(1)

            coalescer.trigger("b1", debounced = true) { synced.add("b1") }
            Thread.sleep(30)
            coalescer.trigger("b1", debounced = false, onSynced = { done.countDown() }) {
                synced.add("b1")
            }

            assertTrue(done.await(2, TimeUnit.SECONDS))
            assertEquals(listOf("b1"), synced.toList())
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun bookStateCoalescerRunsFollowUpWhenTriggeredInFlight() = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val coalescer = BookStateSyncCoalescer(
                scope = scope,
                debounceMs = 30L,
                dispatchCallbacksOnMain = false,
            )
            val synced = Collections.synchronizedList(mutableListOf<String>())
            val entered = CompletableDeferred<Unit>()
            val release = CompletableDeferred<Unit>()
            val done = CountDownLatch(1)

            val syncAction: suspend () -> Unit = {
                val count = synchronized(synced) {
                    synced.add("b1")
                    synced.size
                }
                if (count == 1) {
                    entered.complete(Unit)
                    release.await()
                }
            }

            coalescer.trigger("b1", debounced = false, syncAction = syncAction)
            withTimeout(2_000L) {
                entered.await()
            }
            coalescer.trigger("b1", debounced = true, onSynced = { done.countDown() }, syncAction = syncAction)
            release.complete(Unit)

            assertTrue(done.await(3, TimeUnit.SECONDS))
            assertEquals(listOf("b1", "b1"), synced.toList())
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun bookStateCoalescerHandlesDistinctBooksIndependently() {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val coalescer = BookStateSyncCoalescer(
                scope = scope,
                debounceMs = 40L,
                dispatchCallbacksOnMain = false,
            )
            val synced = Collections.synchronizedList(mutableListOf<String>())
            val done = CountDownLatch(2)

            coalescer.trigger("b1", debounced = true, onSynced = { done.countDown() }) {
                synced.add("b1")
            }
            coalescer.trigger("b2", debounced = true, onSynced = { done.countDown() }) {
                synced.add("b2")
            }

            assertTrue(done.await(3, TimeUnit.SECONDS))
            assertEquals(2, synced.size)
            assertEquals(setOf("b1", "b2"), synced.toSet())
        } finally {
            scope.cancel()
        }
    }
}
