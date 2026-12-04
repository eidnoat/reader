package com.eidnoat.reader.ui.webdav

import android.content.Context
import android.os.SystemClock
import com.eidnoat.reader.core.ReaderCoreHolder
import com.eidnoat.reader.core.SecureCredentialStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import uniffi.reader_ffi.BookSummaryDto
import uniffi.reader_ffi.SyncOutcomeDto
import uniffi.reader_ffi.WebDavConfigDto

/** Glue between the Rust sync engine and the Keystore-encrypted password. */
object WebDavActions {
    const val FOREGROUND_SYNC_COOLDOWN_MS = 45_000L

    private val backgroundScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val syncRunning = AtomicBoolean(false)
    private val syncPending = AtomicBoolean(false)
    private val foregroundSyncInFlight = AtomicBoolean(false)
    private val lastFullSyncElapsedMs = AtomicLong(-1L)

    fun recordFullSyncCompleted() {
        lastFullSyncElapsedMs.set(SystemClock.elapsedRealtime())
    }

    fun hasRemoteChanges(outcome: SyncOutcomeDto): Boolean =
        outcome.booksAdded.toInt() > 0 ||
            outcome.booksDeleted.toInt() > 0 ||
            outcome.metadataUpdated.toInt() > 0 ||
            outcome.statesDownloaded.toInt() > 0 ||
            outcome.coversSynced.toInt() > 0

    fun isSyncConfigured(cfg: WebDavConfigDto): Boolean =
        if (cfg.backend == "s3") {
            cfg.s3Endpoint.isNotBlank() &&
                cfg.s3Bucket.isNotBlank() &&
                cfg.s3AccessKey.isNotBlank() &&
                cfg.s3SecretKey.isNotEmpty()
        } else {
            cfg.serverUrl.isNotBlank()
        }

    fun syncTargetLabel(cfg: WebDavConfigDto): String =
        if (cfg.backend == "s3") {
            val bucket = cfg.s3Bucket.trim()
            val endpoint = cfg.s3Endpoint.trim()
            if (bucket.isEmpty()) endpoint else "$endpoint/$bucket"
        } else {
            cfg.serverUrl
        }

    suspend fun loadConfig(ctx: Context): WebDavConfigDto = withContext(Dispatchers.IO) {
        val store = SecureCredentialStore(ctx)
        val cfg = ReaderCoreHolder.engine().loadWebdavSettings()
        cfg.copy(
            password = store.loadPassword(),
            s3SecretKey = store.loadS3SecretKey(),
        )
    }

    suspend fun saveConfig(ctx: Context, cfg: WebDavConfigDto) = withContext(Dispatchers.IO) {
        val store = SecureCredentialStore(ctx)
        store.savePassword(cfg.password)
        store.saveS3SecretKey(cfg.s3SecretKey)
        ReaderCoreHolder.engine().saveWebdavSettings(cfg.copy(password = "", s3SecretKey = ""))
    }

    suspend fun syncNow(ctx: Context): SyncOutcomeDto {
        val cfg = loadConfig(ctx)
        val outcome = ReaderCoreHolder.engine().syncWebdav(cfg)
        recordFullSyncCompleted()
        return outcome
    }

    /** Sync only when cloud sync is configured and enabled. Never throws. */
    suspend fun syncIfEnabled(ctx: Context): SyncOutcomeDto? {
        val cfg = runCatching { loadConfig(ctx) }.getOrNull() ?: return null
        if (!cfg.enabled || !isSyncConfigured(cfg)) return null
        val outcome = runCatching { ReaderCoreHolder.engine().syncWebdav(cfg) }.getOrNull() ?: return null
        recordFullSyncCompleted()
        return outcome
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
        backgroundScope.launch {
            syncBookStateIfEnabled(appCtx, bookId)
            if (onSynced != null) {
                withContext(Dispatchers.Main.immediate) {
                    onSynced()
                }
            }
        }
    }

    /** Cooldown-throttled full sync for cold launch & foreground resume (only called outside reading). */
    fun triggerForegroundSyncIfNeeded(
        ctx: Context,
        cooldownMs: Long = FOREGROUND_SYNC_COOLDOWN_MS,
        onRemoteChanges: (() -> Unit)? = null,
    ) {
        val now = SystemClock.elapsedRealtime()
        val last = lastFullSyncElapsedMs.get()
        if (last >= 0L && now - last < cooldownMs) return
        if (!foregroundSyncInFlight.compareAndSet(false, true)) return
        val appCtx = ctx.applicationContext
        backgroundScope.launch {
            var shouldRecordCooldown = false
            var outcome: SyncOutcomeDto? = null
            try {
                val cfg = runCatching { loadConfig(appCtx) }.getOrNull()
                if (cfg != null && cfg.enabled && isSyncConfigured(cfg)) {
                    outcome = runCatching { ReaderCoreHolder.engine().syncWebdav(cfg) }.getOrNull()
                    shouldRecordCooldown = outcome != null
                }
            } finally {
                if (shouldRecordCooldown) {
                    recordFullSyncCompleted()
                }
                foregroundSyncInFlight.set(false)
            }
            if (outcome != null && hasRemoteChanges(outcome) && onRemoteChanges != null) {
                withContext(Dispatchers.Main.immediate) {
                    onRemoteChanges()
                }
            }
        }
    }

    /** Debounced, coalesced background sync used after local edits (bookmarks, shelf, notes). */
    fun triggerBackgroundSync(ctx: Context, onSynced: (() -> Unit)? = null) {
        val appCtx = ctx.applicationContext
        syncPending.set(true)
        if (!syncRunning.compareAndSet(false, true)) return
        backgroundScope.launch {
            try {
                while (syncPending.getAndSet(false)) {
                    delay(500)
                    syncIfEnabled(appCtx)
                }
            } finally {
                syncRunning.set(false)
            }
            onSynced?.invoke()
        }
    }

    suspend fun isCloudSyncEnabled(ctx: Context): Boolean {
        val cfg = runCatching { loadConfig(ctx) }.getOrNull() ?: return false
        return cfg.enabled && isSyncConfigured(cfg)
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
