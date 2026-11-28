package com.eidnoat.reader.ui.webdav

import android.app.Application
import androidx.annotation.StringRes
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.eidnoat.reader.R
import com.eidnoat.reader.core.ReaderCoreHolder
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import uniffi.reader_ffi.ProgressConflictDto
import uniffi.reader_ffi.WebDavConfigDto
import uniffi.reader_ffi.WebDavEntryDto

data class BrowserState(
    val path: String = "/",
    val entries: List<WebDavEntryDto> = emptyList(),
    val loading: Boolean = false,
    val error: String? = null,
    val importing: Boolean = false,
)

data class WebDavUiState(
    val config: WebDavConfigDto = WebDavConfigDto(
        enabled = false,
        serverUrl = "",
        username = "",
        password = "",
        rootPath = "/",
        syncProgress = true,
        syncNotes = true,
        syncBooks = true,
        conflictPolicy = "silent",
    ),
    val loaded: Boolean = false,
    val busy: Boolean = false,
    val message: String? = null,
    val logs: List<String> = emptyList(),
    val conflicts: List<ProgressConflictDto> = emptyList(),
    val browser: BrowserState? = null,
)

class WebDavViewModel(app: Application) : AndroidViewModel(app) {
    private val _state = MutableStateFlow(WebDavUiState())
    val state: StateFlow<WebDavUiState> = _state.asStateFlow()

    private fun str(@StringRes id: Int, vararg args: Any): String =
        getApplication<Application>().getString(id, *args)

    init {
        viewModelScope.launch {
            val cfg = runCatching { WebDavActions.loadConfig(getApplication()) }.getOrNull()
            _state.update { it.copy(config = cfg ?: it.config, loaded = true) }
            refreshLogs()
        }
    }

    fun updateConfig(transform: (WebDavConfigDto) -> WebDavConfigDto) {
        _state.update { it.copy(config = transform(it.config)) }
    }

    fun dismissMessage() = _state.update { it.copy(message = null) }

    private suspend fun refreshLogs() {
        val logs = runCatching { ReaderCoreHolder.engine().getSyncLogs() }.getOrDefault(emptyList())
        _state.update { it.copy(logs = logs.reversed()) }
    }

    private fun run(@StringRes labelRes: Int, block: suspend () -> String) {
        if (_state.value.busy) return
        _state.update { it.copy(busy = true, message = null) }
        viewModelScope.launch {
            val label = str(labelRes)
            val msg = runCatching { block() }.getOrElse {
                str(R.string.sync_failed_fmt, label, it.message.orEmpty())
            }
            _state.update { it.copy(busy = false, message = msg) }
            refreshLogs()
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

    fun syncNow() = run(R.string.sync_label_sync) {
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

    fun resolveConflict(c: ProgressConflictDto, useRemote: Boolean) = run(R.string.sync_label_conflict) {
        ReaderCoreHolder.engine().resolveSyncConflict(_state.value.config, c.bookId, useRemote)
        _state.update { s -> s.copy(conflicts = s.conflicts.filterNot { it.bookId == c.bookId }) }
        str(if (useRemote) R.string.sync_applied_cloud else R.string.sync_applied_local)
    }

    // ---- remote directory browser ----
    fun openBrowser() {
        val start = normalizeRemoteDir(_state.value.config.rootPath)
        _state.update { it.copy(browser = BrowserState(path = start)) }
        browse(start)
    }

    fun closeBrowser() = _state.update { it.copy(browser = null) }

    fun browse(path: String) {
        val target = normalizeRemoteDir(path)
        _state.update { it.copy(browser = (it.browser ?: BrowserState()).copy(path = target, loading = true, error = null)) }
        viewModelScope.launch {
            val res = runCatching { ReaderCoreHolder.engine().browseWebdavDir(_state.value.config, target) }
            _state.update {
                val b = it.browser ?: return@update it
                it.copy(
                    browser = res.fold(
                        { list -> b.copy(entries = list, loading = false, error = null) },
                        { e -> b.copy(entries = emptyList(), loading = false, error = e.message) },
                    ),
                )
            }
        }
    }

    fun importRemote(entry: WebDavEntryDto, onImported: () -> Unit) {
        _state.update { it.copy(browser = it.browser?.copy(importing = true)) }
        viewModelScope.launch {
            val res = runCatching {
                ReaderCoreHolder.engine().importWebdavFile(_state.value.config, entry.path, entry.name)
            }
            _state.update {
                it.copy(
                    browser = it.browser?.copy(importing = false),
                    message = res.fold(
                        { b -> str(R.string.sync_imported_fmt, b.title) },
                        { e -> str(R.string.sync_import_failed_fmt, e.message.orEmpty()) },
                    ),
                )
            }
            if (res.isSuccess) onImported()
        }
    }
}
