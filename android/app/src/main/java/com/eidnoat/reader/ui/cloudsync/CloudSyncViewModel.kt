package com.eidnoat.reader.ui.cloudsync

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
import uniffi.reader_ffi.SyncConfigDto

data class CloudSyncUiState(
    val config: SyncConfigDto = CloudSyncActions.emptyConfig(),
    val persistedConfig: SyncConfigDto? = null,
    val loaded: Boolean = false,
    val busy: Boolean = false,
    val toastEvent: Pair<Long, String>? = null,
)

class CloudSyncViewModel(app: Application) : AndroidViewModel(app) {
    private val _state = MutableStateFlow(CloudSyncUiState())
    val state: StateFlow<CloudSyncUiState> = _state.asStateFlow()
    private var toastSeq = 0L

    private fun str(@StringRes id: Int, vararg args: Any): String =
        AppLocaleManager.localizedContext(getApplication()).getString(id, *args)

    init {
        viewModelScope.launch {
            val cfg = runCatching { CloudSyncActions.loadConfig(getApplication()) }
                .getOrNull() ?: CloudSyncActions.emptyConfig()
            _state.update {
                it.copy(
                    config = cfg,
                    persistedConfig = cfg.takeIf { active -> active.enabled },
                    loaded = true,
                )
            }
        }
    }

    fun updateConfig(transform: (SyncConfigDto) -> SyncConfigDto) {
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
        val persisted = _state.value.persistedConfig
        _state.update { it.copy(config = persisted ?: CloudSyncActions.emptyConfig()) }
    }

    fun setCloudSyncEnabled(enabled: Boolean) {
        if (enabled) {
            _state.update { it.copy(config = it.config.copy(enabled = true)) }
        }
    }

    /**
     * Turning sync off deletes the stored configuration and credentials, then
     * resets the whole form (including the selected provider) to defaults.
     *
     * Only updates the UI after the clear succeeds so a failed write cannot
     * leave the screen claiming sync is off while the old config still syncs.
     */
    fun disableCloudSync() {
        if (_state.value.busy) return
        _state.update { it.copy(busy = true) }
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching { CloudSyncActions.clearConfig(getApplication()) }
            }
            result.onSuccess {
                _state.update {
                    it.copy(
                        config = CloudSyncActions.emptyConfig(),
                        persistedConfig = null,
                        busy = false,
                    )
                }
                emitToast(str(R.string.sync_disabled))
            }.onFailure { error ->
                _state.update { it.copy(busy = false) }
                emitToast(
                    str(
                        R.string.sync_failed_fmt,
                        str(R.string.sync_label_turn_off),
                        error.message.orEmpty(),
                    ),
                )
            }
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
        ReaderCoreHolder.engine().testSyncConnection(draft)
        CloudSyncActions.saveConfig(getApplication(), draft)
        _state.update { it.copy(config = draft, persistedConfig = draft) }
        // Saving already succeeded; a sync/network failure must not be reported
        // as a failed save, or the user retries a configuration that is stored.
        runCatching { CloudSyncActions.syncNow(getApplication()) }.fold(
            onSuccess = { o ->
                str(
                    R.string.sync_done_fmt,
                    o.totalBooks.toInt(),
                    o.booksAdded.toInt(),
                    o.filesUploaded.toInt(),
                    o.statesUploaded.toInt(),
                    o.statesDownloaded.toInt(),
                ) + if (o.failures.isNotEmpty()) str(R.string.sync_done_failures_fmt, o.failures.size) else ""
            },
            onFailure = { error ->
                str(R.string.sync_saved_sync_failed_fmt, error.message.orEmpty())
            },
        )
    }
}
