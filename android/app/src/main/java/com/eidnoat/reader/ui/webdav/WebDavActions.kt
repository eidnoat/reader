package com.eidnoat.reader.ui.webdav

import android.content.Context
import android.os.SystemClock
import com.eidnoat.reader.core.ReaderCoreHolder
import com.eidnoat.reader.core.SecureCredentialStore
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.concurrent.atomic.AtomicLong
import uniffi.reader_ffi.BookSummaryDto
import uniffi.reader_ffi.SyncOutcomeDto
import uniffi.reader_ffi.TranslationHeaderDto
import uniffi.reader_ffi.TranslationSecretsDto
import uniffi.reader_ffi.WebDavConfigDto

/** Per-book debounced & coalesced sync runner that merges rapid edits and supports immediate flushes. */
internal class BookStateSyncCoalescer(
    private val scope: CoroutineScope,
    private val debounceMs: Long = 500L,
    private val dispatchCallbacksOnMain: Boolean = true,
) {
    private class BookSlot(
        var syncAction: suspend () -> Unit,
    ) {
        var running: Boolean = false
        var pending: Boolean = false
        var immediate: Boolean = false
        var generation: Long = 0L
        var delayJob: Job? = null
        val callbacks = mutableListOf<() -> Unit>()
    }

    private val lock = Any()
    private val slots = HashMap<String, BookSlot>()

    fun trigger(
        bookId: String,
        debounced: Boolean,
        onSynced: (() -> Unit)? = null,
        syncAction: suspend () -> Unit,
    ) {
        val jobToCancel: Job?
        val shouldStart: Boolean
        synchronized(lock) {
            val slot = slots.getOrPut(bookId) { BookSlot(syncAction) }
            slot.syncAction = syncAction
            slot.pending = true
            if (!debounced) {
                slot.immediate = true
            }
            slot.generation += 1L
            if (onSynced != null) {
                slot.callbacks.add(onSynced)
            }
            jobToCancel = slot.delayJob
            slot.delayJob = null
            shouldStart = !slot.running
            if (shouldStart) {
                slot.running = true
            }
        }
        jobToCancel?.cancel()
        if (shouldStart) {
            scope.launch {
                drain(bookId)
            }
        }
    }

    private suspend fun drain(bookId: String) {
        try {
            while (true) {
                var slotMissing = false
                var action: (suspend () -> Unit)? = null
                var waitMs = 0L
                var sleepGen = 0L
                var doneCallbacks: List<() -> Unit>? = null

                synchronized(lock) {
                    val slot = slots[bookId]
                    if (slot == null) {
                        slotMissing = true
                    } else if (!slot.pending) {
                        doneCallbacks = if (slot.callbacks.isEmpty()) {
                            emptyList()
                        } else {
                            slot.callbacks.toList()
                        }
                        slots.remove(bookId)
                    } else {
                        action = slot.syncAction
                        waitMs = if (slot.immediate) 0L else debounceMs
                        sleepGen = slot.generation
                        slot.pending = false
                        slot.immediate = false
                    }
                }
                if (slotMissing) return

                val finishedCallbacks = doneCallbacks
                if (finishedCallbacks != null) {
                    if (finishedCallbacks.isNotEmpty()) {
                        if (dispatchCallbacksOnMain) {
                            withContext(Dispatchers.Main.immediate) {
                                for (cb in finishedCallbacks) {
                                    cb()
                                }
                            }
                        } else {
                            for (cb in finishedCallbacks) {
                                cb()
                            }
                        }
                    }
                    return
                }

                if (waitMs > 0L) {
                    val sleeper = scope.launch { delay(waitMs) }
                    var obsolete = false
                    synchronized(lock) {
                        val slot = slots[bookId]
                        if (slot == null || slot.generation != sleepGen) {
                            obsolete = true
                        } else {
                            slot.delayJob = sleeper
                        }
                    }
                    if (obsolete) {
                        sleeper.cancel()
                        continue
                    }
                    sleeper.join()
                    var slotMissingAfterSleep = false
                    var shouldContinue = false
                    synchronized(lock) {
                        val slot = slots[bookId]
                        if (slot == null) {
                            slotMissingAfterSleep = true
                        } else {
                            if (slot.generation == sleepGen) {
                                slot.delayJob = null
                            }
                            if (slot.pending) {
                                shouldContinue = true
                            }
                        }
                    }
                    if (slotMissingAfterSleep) return
                    if (shouldContinue) {
                        continue
                    }
                }

                action?.invoke()
            }
        } catch (t: Throwable) {
            synchronized(lock) {
                slots.remove(bookId)
            }
            throw t
        }
    }
}

/** Glue between the Rust sync engine and the Keystore-encrypted password. */
object WebDavActions {
    const val FOREGROUND_SYNC_COOLDOWN_MS = 45_000L

    private val backgroundScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val bookStateCoalescer = BookStateSyncCoalescer(scope = backgroundScope, debounceMs = 500L)
    private val libraryBgCoalescer = BookStateSyncCoalescer(scope = backgroundScope, debounceMs = 500L)
    private val fullSyncLock = Any()
    private var activeFullSync: CompletableDeferred<SyncOutcomeDto?>? = null
    private val lastFullSyncElapsedMs = AtomicLong(-1L)

    fun recordFullSyncCompleted(partialFailure: Boolean = false) {
        val now = SystemClock.elapsedRealtime()
        if (partialFailure) {
            val shortCooldownMs = 10_000L
            lastFullSyncElapsedMs.set(now - (FOREGROUND_SYNC_COOLDOWN_MS - shortCooldownMs).coerceAtLeast(0L))
        } else {
            lastFullSyncElapsedMs.set(now)
        }
    }

    private suspend fun runOrJoinFullSync(
        joinIfInFlight: Boolean,
        cooldownMs: Long,
        operation: suspend () -> SyncOutcomeDto?,
    ): SyncOutcomeDto? {
        val existing: CompletableDeferred<SyncOutcomeDto?>?
        val created: CompletableDeferred<SyncOutcomeDto?>?
        synchronized(fullSyncLock) {
            val current = activeFullSync
            if (current != null) {
                existing = current
                created = null
            } else {
                val now = SystemClock.elapsedRealtime()
                val last = lastFullSyncElapsedMs.get()
                if (cooldownMs > 0L && last >= 0L && now - last < cooldownMs) {
                    return null
                }
                val fresh = CompletableDeferred<SyncOutcomeDto?>()
                activeFullSync = fresh
                existing = null
                created = fresh
            }
        }
        if (existing != null) {
            return if (joinIfInFlight) existing.await() else null
        }
        val deferred = created ?: return null
        return try {
            val outcome = withContext(Dispatchers.IO) { operation() }
            if (outcome != null) {
                recordFullSyncCompleted(partialFailure = outcome.failures.isNotEmpty())
            }
            synchronized(fullSyncLock) {
                if (activeFullSync === deferred) {
                    activeFullSync = null
                }
            }
            deferred.complete(outcome)
            outcome
        } catch (t: Throwable) {
            synchronized(fullSyncLock) {
                if (activeFullSync === deferred) {
                    activeFullSync = null
                }
            }
            deferred.completeExceptionally(t)
            throw t
        }
    }

    fun hasRemoteChanges(outcome: SyncOutcomeDto): Boolean =
        outcome.booksAdded.toInt() > 0 ||
            outcome.booksDeleted.toInt() > 0 ||
            outcome.metadataUpdated.toInt() > 0 ||
            outcome.statesDownloaded.toInt() > 0 ||
            outcome.coversSynced.toInt() > 0

    fun effectiveS3Bucket(raw: String): String =
        raw.trim().trim('/').ifEmpty { "reader" }

    /** Off state for cloud sync: no stored configuration and no credentials. */
    fun emptyConfig(): WebDavConfigDto = WebDavConfigDto(
        enabled = false,
        backend = "webdav",
        serverUrl = "",
        username = "",
        password = "",
        rootPath = "/",
        s3Endpoint = "",
        s3Region = "auto",
        s3Bucket = "",
        s3AccessKey = "",
        s3SecretKey = "",
        s3PathStyle = true,
        syncProgress = true,
        syncBookmarks = true,
        syncNotes = true,
        syncShelf = true,
        syncVocabulary = true,
        syncBooks = true,
        conflictPolicy = "silent",
    )

    fun isSyncConfigured(cfg: WebDavConfigDto): Boolean =
        if (cfg.backend == "s3") {
            cfg.s3Endpoint.isNotBlank() &&
                cfg.s3AccessKey.isNotBlank() &&
                cfg.s3SecretKey.isNotEmpty()
        } else {
            cfg.serverUrl.isNotBlank()
        }

    fun syncTargetLabel(cfg: WebDavConfigDto): String =
        if (cfg.backend == "s3") {
            val bucket = effectiveS3Bucket(cfg.s3Bucket)
            val endpoint = cfg.s3Endpoint.trim()
            if (endpoint.isEmpty()) bucket else "$endpoint/$bucket"
        } else {
            cfg.serverUrl
        }

    suspend fun loadConfig(ctx: Context): WebDavConfigDto = withContext(Dispatchers.IO) {
        val engine = ReaderCoreHolder.engine()
        val cfg = engine.loadWebdavSettings()
        val hasWebDavAccount = cfg.serverUrl.isNotBlank() || cfg.username.isNotBlank()
        val hasS3Account = cfg.s3Endpoint.isNotBlank() || cfg.s3AccessKey.isNotBlank()
        val store = SecureCredentialStore(ctx)
        val creds = store.loadCredentials()
        val loaded = cfg.copy(
            password = if (hasWebDavAccount) creds.password else "",
            s3SecretKey = if (hasS3Account) creds.s3SecretKey else "",
        )
        // Cloud sync has only two states: active (enabled + complete) or off.
        // Any legacy disabled/incomplete record is treated as off and cleaned up.
        if (!loaded.enabled || !isSyncConfigured(loaded)) {
            val hasStored = cfg.enabled || hasWebDavAccount || hasS3Account ||
                cfg.s3Bucket.isNotBlank() || cfg.rootPath != "/" || cfg.backend != "webdav" ||
                creds.password.isNotEmpty() || creds.s3SecretKey.isNotEmpty()
            if (hasStored) {
                store.clearSyncCredentials()
                runCatching { engine.clearWebdavSettings() }
            }
            return@withContext emptyConfig()
        }
        loaded
    }

    suspend fun saveConfig(ctx: Context, cfg: WebDavConfigDto) = withContext(Dispatchers.IO) {
        val store = SecureCredentialStore(ctx)
        store.saveCredentials(cfg.password, cfg.s3SecretKey)
        ReaderCoreHolder.engine().saveWebdavSettings(cfg.copy(password = "", s3SecretKey = ""))
    }

    /** Deletes the stored configuration and sync credentials (translation secrets stay). */
    suspend fun clearConfig(ctx: Context) = withContext(Dispatchers.IO) {
        SecureCredentialStore(ctx.applicationContext).clearSyncCredentials()
        ReaderCoreHolder.engine().clearWebdavSettings()
    }

    private fun loadTranslationSyncParams(ctx: Context): Triple<TranslationSecretsDto, String?, String?> {
        val store = SecureCredentialStore(ctx)
        val ts = store.loadTranslationSecrets()
        val dto = TranslationSecretsDto(
            apiKey = ts.apiKey,
            extraHeaders = ts.extraHeaders.map { TranslationHeaderDto(it.name, it.value) },
        )
        return Triple(
            dto,
            ts.syncKeyB64.takeIf { it.isNotEmpty() },
            ts.syncSaltB64.takeIf { it.isNotEmpty() },
        )
    }

    private fun handleTranslationSyncOutcome(ctx: Context, outcome: SyncOutcomeDto) {
        if (outcome.translationClearedFromRemote) {
            SecureCredentialStore(ctx).clearTranslationSecrets()
            return
        }
        outcome.translationUnlockedSecrets?.let { unlocked ->
            SecureCredentialStore(ctx).saveTranslationSecrets(
                SecureCredentialStore.TranslationSecretsData(
                    apiKey = unlocked.apiKey,
                    extraHeaders = unlocked.extraHeaders.map {
                        SecureCredentialStore.TranslationHeaderData(it.name, it.value)
                    },
                ),
            )
        }
    }

    suspend fun syncNow(ctx: Context): SyncOutcomeDto {
        val appCtx = ctx.applicationContext
        return runOrJoinFullSync(joinIfInFlight = true, cooldownMs = 0L) {
            val cfg = loadConfig(appCtx)
            val (secrets, syncKey, syncSalt) = loadTranslationSyncParams(appCtx)
            ReaderCoreHolder.engine()
                .syncWebdavWithTranslation(cfg, secrets, syncKey, syncSalt)
                .also { handleTranslationSyncOutcome(appCtx, it) }
        } ?: error("Sync returned no outcome")
    }

    suspend fun runManualFullSync(ctx: Context): SyncOutcomeDto? {
        val appCtx = ctx.applicationContext
        return runOrJoinFullSync(joinIfInFlight = true, cooldownMs = 0L) {
            val cfg = loadConfig(appCtx)
            if (!cfg.enabled || !isSyncConfigured(cfg)) {
                return@runOrJoinFullSync null
            }
            val (secrets, syncKey, syncSalt) = loadTranslationSyncParams(appCtx)
            ReaderCoreHolder.engine()
                .syncWebdavWithTranslation(cfg, secrets, syncKey, syncSalt)
                .also { handleTranslationSyncOutcome(appCtx, it) }
        }
    }

    /** Sync only when cloud sync is configured and enabled. Never throws. */
    suspend fun syncIfEnabled(ctx: Context): SyncOutcomeDto? {
        val appCtx = ctx.applicationContext
        return runCatching {
            runOrJoinFullSync(joinIfInFlight = true, cooldownMs = 0L) {
                val cfg = runCatching { loadConfig(appCtx) }.getOrNull() ?: return@runOrJoinFullSync null
                if (!cfg.enabled || !isSyncConfigured(cfg)) return@runOrJoinFullSync null
                val (secrets, syncKey, syncSalt) = loadTranslationSyncParams(appCtx)
                runCatching {
                    ReaderCoreHolder.engine()
                        .syncWebdavWithTranslation(cfg, secrets, syncKey, syncSalt)
                        .also { handleTranslationSyncOutcome(appCtx, it) }
                }.getOrNull()
            }
        }.getOrNull()
    }

    /** Lightweight library-only sync (index/metadata/covers/files, without per-book state scan). */
    suspend fun syncLibraryIfEnabled(ctx: Context): SyncOutcomeDto? {
        val appCtx = ctx.applicationContext
        val cfg = runCatching { loadConfig(appCtx) }.getOrNull() ?: return null
        if (!cfg.enabled || !isSyncConfigured(cfg)) return null
        val (secrets, syncKey, syncSalt) = loadTranslationSyncParams(appCtx)
        return runCatching {
            ReaderCoreHolder.engine()
                .syncWebdavLibraryWithTranslation(cfg, secrets, syncKey, syncSalt)
                .also { handleTranslationSyncOutcome(appCtx, it) }
        }.getOrNull()
    }

    /** Lightweight single-book state sync (`books/<bookId>/state.json` only) on book open. */
    suspend fun syncBookStateIfEnabled(ctx: Context, bookId: String): SyncOutcomeDto? {
        val cfg = runCatching { loadConfig(ctx) }.getOrNull() ?: return null
        if (!cfg.enabled || !isSyncConfigured(cfg)) return null
        return withContext(Dispatchers.IO) {
            runCatching { ReaderCoreHolder.engine().syncWebdavBookState(cfg, bookId) }.getOrNull()
        }
    }

    /** Fire-and-forget lightweight single-book state sync on backgroundScope (survives reader exit). */
    fun triggerBookStateSync(ctx: Context, bookId: String, onSynced: (() -> Unit)? = null) {
        val appCtx = ctx.applicationContext
        bookStateCoalescer.trigger(bookId, debounced = false, onSynced = onSynced) {
            syncBookStateIfEnabled(appCtx, bookId)
        }
    }

    /** Debounced, coalesced single-book state sync after reader-local bookmark/highlight/note edits. */
    fun triggerDebouncedBookStateSync(ctx: Context, bookId: String, onSynced: (() -> Unit)? = null) {
        val appCtx = ctx.applicationContext
        bookStateCoalescer.trigger(bookId, debounced = true, onSynced = onSynced) {
            syncBookStateIfEnabled(appCtx, bookId)
        }
    }

    /** Lightweight global vocabulary mastery status sync (`vocab_status.json` only). */
    suspend fun syncVocabStatusIfEnabled(ctx: Context) {
        val cfg = runCatching { loadConfig(ctx.applicationContext) }.getOrNull() ?: return
        // Vocabulary always syncs; the toggle is gone and the core forces the flag.
        if (!cfg.enabled || !isSyncConfigured(cfg)) return
        withContext(Dispatchers.IO) {
            runCatching { ReaderCoreHolder.engine().syncWebdavVocabStatus(cfg) }
        }
    }

    /** Fire-and-forget global vocabulary mastery status sync. */
    fun triggerVocabStatusSync(ctx: Context) {
        val appCtx = ctx.applicationContext
        backgroundScope.launch {
            syncVocabStatusIfEnabled(appCtx)
        }
    }

    /** Cooldown-throttled full sync for cold launch & foreground resume (only called outside reading). */
    fun triggerForegroundSyncIfNeeded(
        ctx: Context,
        cooldownMs: Long = FOREGROUND_SYNC_COOLDOWN_MS,
        onRemoteChanges: (() -> Unit)? = null,
    ) {
        val appCtx = ctx.applicationContext
        backgroundScope.launch {
            val outcome = runCatching {
                runOrJoinFullSync(joinIfInFlight = false, cooldownMs = cooldownMs) {
                    val cfg = runCatching { loadConfig(appCtx) }.getOrNull() ?: return@runOrJoinFullSync null
                    if (!cfg.enabled || !isSyncConfigured(cfg)) return@runOrJoinFullSync null
                    val (secrets, syncKey, syncSalt) = loadTranslationSyncParams(appCtx)
                    runCatching {
                        ReaderCoreHolder.engine()
                            .syncWebdavWithTranslation(cfg, secrets, syncKey, syncSalt)
                            .also { handleTranslationSyncOutcome(appCtx, it) }
                    }.getOrNull()
                }
            }.getOrNull()
            if (outcome != null && hasRemoteChanges(outcome) && onRemoteChanges != null) {
                withContext(Dispatchers.Main.immediate) {
                    onRemoteChanges()
                }
            }
        }
    }

    /** Debounced, coalesced background sync used after local edits (imports, covers, metadata). */
    fun triggerBackgroundSync(ctx: Context, onSynced: (() -> Unit)? = null) {
        val appCtx = ctx.applicationContext
        libraryBgCoalescer.trigger(bookId = "__library__", debounced = true, onSynced = onSynced) {
            syncLibraryIfEnabled(appCtx)
        }
    }

    suspend fun isCloudSyncEnabled(ctx: Context): Boolean = withContext(Dispatchers.IO) {
        // loadConfig merges the Keystore secret before checking completeness;
        // loadWebdavSettings alone has the secret field stripped, which made S3
        // look unconfigured here.
        val cfg = runCatching { loadConfig(ctx) }.getOrNull() ?: return@withContext false
        cfg.enabled && isSyncConfigured(cfg)
    }

    suspend fun downloadBook(ctx: Context, bookId: String): BookSummaryDto {
        val cfg = loadConfig(ctx)
        return ReaderCoreHolder.engine().downloadRemoteBook(cfg, bookId)
    }

    suspend fun deleteRemoteBook(ctx: Context, bookId: String) {
        val cfg = loadConfig(ctx)
        if (!cfg.enabled || !isSyncConfigured(cfg)) {
            error("Cloud sync is not enabled")
        }
        ReaderCoreHolder.engine().deleteRemoteBook(cfg, bookId)
    }
}
