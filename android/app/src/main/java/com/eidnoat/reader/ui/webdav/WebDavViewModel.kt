package com.eidnoat.reader.ui.webdav

import android.app.Application
import androidx.annotation.StringRes
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.eidnoat.reader.R
import com.eidnoat.reader.core.AppLocaleManager
import com.eidnoat.reader.core.ReaderCoreHolder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.ProgressConflictDto
import uniffi.reader_ffi.WebDavConfigDto

data class WebDavUiState(
    val config: WebDavConfigDto = WebDavConfigDto(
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
        syncBooks = true,
        conflictPolicy = "silent",
    ),
    val loaded: Boolean = false,
    val busy: Boolean = false,
    val toastEvent: Pair<Long, String>? = null,
    val conflicts: List<ProgressConflictDto> = emptyList(),
)

class WebDavViewModel(app: Application) : AndroidViewModel(app) {
    private val _state = MutableStateFlow(WebDavUiState())
    val state: StateFlow<WebDavUiState> = _state.asStateFlow()
    private var toastSeq = 0L

    private fun str(@StringRes id: Int, vararg args: Any): String =
        AppLocaleManager.localizedContext(getApplication()).getString(id, *args)

    init {
        viewModelScope.launch {
            val cfg = runCatching { WebDavActions.loadConfig(getApplication()) }.getOrNull()
            _state.update { it.copy(config = cfg ?: it.config, loaded = true) }
        }
    }

    fun updateConfig(transform: (WebDavConfigDto) -> WebDavConfigDto) {
        _state.update { it.copy(config = transform(it.config)) }
    }

    fun updateAndPersistConfig(transform: (WebDavConfigDto) -> WebDavConfigDto) {
        val updated = transform(_state.value.config)
        _state.update { it.copy(config = updated) }
        viewModelScope.launch {
            runCatching { WebDavActions.saveConfig(getApplication(), updated) }
        }
    }

    fun consumeToast() = _state.update { it.copy(toastEvent = null) }

    private fun emitToast(msg: String) {
        toastSeq += 1L
        _state.update { it.copy(toastEvent = toastSeq to msg) }
    }

    private fun run(
        @StringRes labelRes: Int,
        onSuccessAfter: (() -> Unit)? = null,
        block: suspend () -> String,
    ) {
        if (_state.value.busy) return
        _state.update { it.copy(busy = true) }
        viewModelScope.launch {
            val label = str(labelRes)
            val result = withContext(Dispatchers.IO) { runCatching { block() } }
            val msg = result.getOrElse {
                str(R.string.sync_failed_fmt, label, it.message.orEmpty())
            }
            _state.update { it.copy(busy = false) }
            emitToast(msg)
            if (result.isSuccess) {
                onSuccessAfter?.invoke()
            }
        }
    }

    fun save() = run(R.string.sync_label_save) {
        WebDavActions.saveConfig(getApplication(), _state.value.config)
        str(R.string.sync_saved)
    }

    fun testConnection() = run(R.string.sync_label_test) {
        ReaderCoreHolder.engine().testWebdavConnection(_state.value.config)
        str(R.string.sync_test_ok)
    }

    fun syncNow(onSynced: () -> Unit = {}) = run(R.string.sync_label_sync, onSuccessAfter = onSynced) {
        WebDavActions.saveConfig(getApplication(), _state.value.config)
        val o = WebDavActions.syncNow(getApplication())
        _state.update { it.copy(conflicts = o.conflicts) }
        str(
            R.string.sync_done_fmt,
            o.totalBooks.toInt(),
            o.booksAdded.toInt(),
            o.filesUploaded.toInt(),
            o.statesUploaded.toInt(),
            o.statesDownloaded.toInt(),
        ) + if (o.failures.isNotEmpty()) str(R.string.sync_done_failures_fmt, o.failures.size) else ""
    }

    fun resolveConflict(
        c: ProgressConflictDto,
        useRemote: Boolean,
        onResolved: () -> Unit = {},
    ) = run(R.string.sync_label_conflict, onSuccessAfter = onResolved) {
        ReaderCoreHolder.engine().resolveSyncConflict(_state.value.config, c.bookId, useRemote)
        _state.update { s -> s.copy(conflicts = s.conflicts.filterNot { it.bookId == c.bookId }) }
        str(if (useRemote) R.string.sync_applied_cloud else R.string.sync_applied_local)
    }
}
