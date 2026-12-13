package com.eidnoat.reader

import com.eidnoat.reader.ui.reader.BookProgressPersistenceCoordinator
import com.eidnoat.reader.ui.reader.shouldRestoreUserNavigationAfterFlush
import java.util.Collections
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class BookProgressPersistenceTest {
    @Test
    fun awaitPendingSavesWaitsForInFlightSaveToFinish() = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val coordinator = BookProgressPersistenceCoordinator(scope = scope)
            val entered = CompletableDeferred<Unit>()
            val release = CompletableDeferred<Unit>()
            val finished = AtomicBoolean(false)
            val log = Collections.synchronizedList(mutableListOf<String>())

            coordinator.enqueueSave("b1") {
                entered.complete(Unit)
                release.await()
                log.add("saved")
            }
            withTimeout(5_000L) { entered.await() }

            val waiter = async {
                coordinator.awaitPendingSaves("b1")
                finished.set(true)
            }
            delay(40L)
            assertFalse(finished.get())

            release.complete(Unit)
            withTimeout(5_000L) { waiter.await() }

            assertTrue(finished.get())
            assertEquals(listOf("saved"), log.toList())
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun enqueueSaveExecutesSameBookSavesInFifoOrder() = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val coordinator = BookProgressPersistenceCoordinator(scope = scope)
            val entered = CompletableDeferred<Unit>()
            val release = CompletableDeferred<Unit>()
            val log = Collections.synchronizedList(mutableListOf<String>())

            coordinator.enqueueSave("b1") {
                entered.complete(Unit)
                release.await()
                log.add("first")
            }
            withTimeout(5_000L) { entered.await() }

            coordinator.enqueueSave("b1") {
                log.add("second")
            }
            coordinator.enqueueSave("b1") {
                log.add("third")
            }

            release.complete(Unit)
            withTimeout(5_000L) { coordinator.awaitPendingSaves("b1") }

            assertEquals(listOf("first", "second", "third"), log.toList())
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun distinctBooksDoNotBlockEachOther() = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val coordinator = BookProgressPersistenceCoordinator(scope = scope)
            val entered = CompletableDeferred<Unit>()
            val release = CompletableDeferred<Unit>()
            val log1 = Collections.synchronizedList(mutableListOf<String>())
            val log2 = Collections.synchronizedList(mutableListOf<String>())

            coordinator.enqueueSave("b1") {
                entered.complete(Unit)
                release.await()
                log1.add("b1")
            }
            withTimeout(5_000L) { entered.await() }

            coordinator.enqueueSave("b2") {
                log2.add("b2")
            }
            withTimeout(5_000L) { coordinator.awaitPendingSaves("b2") }

            assertEquals(listOf("b2"), log2.toList())
            assertEquals(emptyList<String>(), log1.toList())

            release.complete(Unit)
            withTimeout(5_000L) { coordinator.awaitPendingSaves("b1") }

            assertEquals(listOf("b1"), log1.toList())
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun awaitAllPendingSavesDrainsAllBooks() = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val coordinator = BookProgressPersistenceCoordinator(scope = scope)
            val entered1 = CompletableDeferred<Unit>()
            val release1 = CompletableDeferred<Unit>()
            val entered2 = CompletableDeferred<Unit>()
            val release2 = CompletableDeferred<Unit>()
            val finished = AtomicBoolean(false)
            val log1 = Collections.synchronizedList(mutableListOf<String>())
            val log2 = Collections.synchronizedList(mutableListOf<String>())

            coordinator.enqueueSave("b1") {
                entered1.complete(Unit)
                release1.await()
                log1.add("b1")
            }
            coordinator.enqueueSave("b2") {
                entered2.complete(Unit)
                release2.await()
                log2.add("b2")
            }
            withTimeout(5_000L) {
                entered1.await()
                entered2.await()
            }

            val waitAll = async {
                coordinator.awaitAllPendingSaves()
                finished.set(true)
            }
            delay(40L)
            assertFalse(finished.get())

            release1.complete(Unit)
            release2.complete(Unit)
            withTimeout(5_000L) { waitAll.await() }

            assertTrue(finished.get())
            assertEquals(listOf("b1"), log1.toList())
            assertEquals(listOf("b2"), log2.toList())
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun shouldRestoreUserNavigationAfterFlushRespectsWindow() {
        assertFalse(shouldRestoreUserNavigationAfterFlush(lastUserNavElapsedMs = -1L, nowElapsedMs = 1_000L))
        assertTrue(shouldRestoreUserNavigationAfterFlush(lastUserNavElapsedMs = 1_000L, nowElapsedMs = 1_250L))
        assertFalse(shouldRestoreUserNavigationAfterFlush(lastUserNavElapsedMs = 1_000L, nowElapsedMs = 2_500L))
        assertFalse(shouldRestoreUserNavigationAfterFlush(lastUserNavElapsedMs = 1_000L, nowElapsedMs = 3_000L))
        assertFalse(shouldRestoreUserNavigationAfterFlush(lastUserNavElapsedMs = 1_000L, nowElapsedMs = 500L))
    }
}
