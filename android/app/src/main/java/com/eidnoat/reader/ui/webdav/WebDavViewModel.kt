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
        syncVocabulary = true,
        syncBooks = true,
        conflictPolicy = "silent",
    ),
    val persistedConfig: WebDavConfigDto? = null,
    val loaded: Boolean = false,
    val busy: Boolean = false,
    val toastEvent: Pair<Long, String>? = null,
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
            _state.update {
                it.copy(
                    config = cfg ?: it.config,
                    persistedConfig = cfg,
                    loaded = true,
                )
            }
        }
    }

    fun updateConfig(transform: (WebDavConfigDto) -> WebDavConfigDto) {
        _state.update { it.copy(config = transform(it.config)) }
    }

    /**
     * Reverts unsaved edits to the last persisted configuration.
     *
     * The settings sub-page is swapped by a state variable rather than a nav
     * destination, so this ViewModel outlives a visit and a half-edited form
     * came back on the next one looking like stored configuration.
     */
    fun reloadFromPersisted() {
        val persisted = _state.value.persistedConfig ?: return
        _state.update { it.copy(config = persisted) }
    }

    fun setCloudSyncEnabled(enabled: Boolean) {
        if (enabled) {
            _state.update { it.copy(config = it.config.copy(enabled = true)) }
            return
        }
        val persisted = _state.value.persistedConfig
        _state.update { it.copy(config = it.config.copy(enabled = false)) }
        if (persisted != null && persisted.enabled) {
            val disabledCfg = persisted.copy(enabled = false)
            _state.update { it.copy(persistedConfig = disabledCfg) }
            viewModelScope.launch {
                runCatching { WebDavActions.saveConfig(getApplication(), disabledCfg) }
            }
        }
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

    fun save(onSynced: () -> Unit = {}) = run(R.string.sync_label_save, onSuccessAfter = onSynced) {
        val draft = _state.value.config.copy(enabled = true)
        ReaderCoreHolder.engine().testWebdavConnection(draft)
        WebDavActions.saveConfig(getApplication(), draft)
        _state.update { it.copy(config = draft, persistedConfig = draft) }
        val o = WebDavActions.syncNow(getApplication())
        str(
            R.string.sync_done_fmt,
            o.totalBooks.toInt(),
            o.booksAdded.toInt(),
            o.filesUploaded.toInt(),
            o.statesUploaded.toInt(),
            o.statesDownloaded.toInt(),
        ) + if (o.failures.isNotEmpty()) str(R.string.sync_done_failures_fmt, o.failures.size) else ""
    }
}
