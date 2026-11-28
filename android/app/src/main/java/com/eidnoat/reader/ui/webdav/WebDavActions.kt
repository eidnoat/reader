package com.eidnoat.reader.ui.webdav

import android.content.Context
import com.eidnoat.reader.core.ReaderCoreHolder
import com.eidnoat.reader.core.SecureCredentialStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.BookSummaryDto
import uniffi.reader_ffi.SyncOutcomeDto
import uniffi.reader_ffi.WebDavConfigDto

/** Glue between the Rust sync engine and the Keystore-encrypted password. */
object WebDavActions {
    suspend fun loadConfig(ctx: Context): WebDavConfigDto = withContext(Dispatchers.IO) {
        val cfg = ReaderCoreHolder.engine().loadWebdavSettings()
        cfg.copy(password = SecureCredentialStore(ctx).loadPassword())
    }

    suspend fun saveConfig(ctx: Context, cfg: WebDavConfigDto) = withContext(Dispatchers.IO) {
        SecureCredentialStore(ctx).savePassword(cfg.password)
        ReaderCoreHolder.engine().saveWebdavSettings(cfg.copy(password = ""))
    }

    suspend fun syncNow(ctx: Context): SyncOutcomeDto {
        val cfg = loadConfig(ctx)
        return ReaderCoreHolder.engine().syncWebdav(cfg)
    }

    /** Sync only when WebDAV is configured and enabled. Never throws. */
    suspend fun syncIfEnabled(ctx: Context): SyncOutcomeDto? {
        val cfg = runCatching { loadConfig(ctx) }.getOrNull() ?: return null
        if (!cfg.enabled || cfg.serverUrl.isBlank()) return null
        return runCatching { ReaderCoreHolder.engine().syncWebdav(cfg) }.getOrNull()
    }

    suspend fun isCloudSyncEnabled(ctx: Context): Boolean {
        val cfg = runCatching { loadConfig(ctx) }.getOrNull() ?: return false
        return cfg.enabled && cfg.serverUrl.isNotBlank()
    }

    suspend fun downloadBook(ctx: Context, bookId: String): BookSummaryDto {
        val cfg = loadConfig(ctx)
        return ReaderCoreHolder.engine().downloadRemoteBook(cfg, bookId)
    }

    suspend fun deleteRemoteBook(ctx: Context, bookId: String) {
        val cfg = loadConfig(ctx)
        if (!cfg.enabled || cfg.serverUrl.isBlank()) {
            error("Cloud sync is not enabled")
        }
        ReaderCoreHolder.engine().deleteRemoteBook(cfg, bookId)
    }
}
