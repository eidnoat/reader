package com.eidnoat.reader.ui.library

import android.app.Application
import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import android.provider.OpenableColumns
import androidx.annotation.StringRes
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.eidnoat.reader.R
import com.eidnoat.reader.core.AppLocaleManager
import com.eidnoat.reader.core.ReaderCoreHolder
import com.eidnoat.reader.tts.TtsPlayer
import com.eidnoat.reader.ui.webdav.WebDavActions
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.BookExportInfoDto
import uniffi.reader_ffi.BookSummaryDto
import uniffi.reader_ffi.LibraryFilterDto
import uniffi.reader_ffi.TocItemDto
import java.io.File
import java.nio.ByteBuffer
import java.util.UUID

data class LibraryUiState(
    val books: List<BookSummaryDto> = emptyList(),
    /** Unfiltered snapshot used to derive the shelf counts; survives filtered refreshes. */
    val allBooksSnapshot: List<BookSummaryDto> = emptyList(),
    val allBookCount: Int = 0,
    val ungroupedCount: Int = 0,
    val groupCounts: Map<String, Int> = emptyMap(),
    val groups: List<String> = emptyList(),
    val searchQuery: String = "",
    val groupFilter: String? = null,
    /** Whether the shelf list selection targets books without any shelf. */
    val ungroupedFilter: Boolean = false,
    val sortMode: String = "updated_desc",
    val isLoading: Boolean = true,
    val isRefreshing: Boolean = false,
    val isImporting: Boolean = false,
    val isSyncing: Boolean = false,
    val cloudSyncEnabled: Boolean = false,
    val snackbarMessage: String? = null,
    val editingBook: BookSummaryDto? = null,
    val deletingBook: BookSummaryDto? = null,
    val previewBook: BookSummaryDto? = null,
    val pendingExport: BookExportInfoDto? = null,
    val downloadingBook: BookSummaryDto? = null,
    val downloadBytes: Long = 0L,
    val downloadTotalBytes: Long? = null,
)

private data class LibraryRefreshPayload(
    val books: List<BookSummaryDto>,
    val allBooksSnapshot: List<BookSummaryDto>,
    val allBookCount: Int,
    val ungroupedCount: Int,
    val groupCounts: Map<String, Int>,
    val groups: List<String>,
    val effectiveGroup: String?,
    val syncEnabled: Boolean,
)

class LibraryViewModel(app: Application) : AndroidViewModel(app) {
    private val libraryPrefs = app.getSharedPreferences("reader_library_prefs", Context.MODE_PRIVATE)
    private val keySelectedGroup = "selected_group_filter"
    private var exportDownloadJob: kotlinx.coroutines.Job? = null
    private var cancelledExportDownloadBookId: String? = null
    private var searchDebounceJob: kotlinx.coroutines.Job? = null

    private val _uiState = MutableStateFlow(
        LibraryUiState(
            groupFilter = libraryPrefs.getString(keySelectedGroup, null)?.trim()?.takeIf { it.isNotEmpty() },
        ),
    )
    val uiState: StateFlow<LibraryUiState> = _uiState.asStateFlow()

    private fun str(@StringRes id: Int, vararg args: Any): String =
        AppLocaleManager.localizedContext(getApplication()).getString(id, *args)

    @Volatile
    private var lastAppliedShelfUpdatedAt = 0L

    init {
        refreshLibrary(applyRemoteShelfState = true)
    }

    fun refreshLibrary(applyRemoteShelfState: Boolean = false) {
        viewModelScope.launch {
            _uiState.update { if (it.books.isEmpty()) it.copy(isLoading = true) else it }
            if (applyRemoteShelfState) {
                applyShelfState()
            }
            val state = _uiState.value
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val engine = ReaderCoreHolder.engine()
                    val groups = engine.listGroups()
                    val effectiveGroup = state.groupFilter?.takeIf { it in groups }
                    val effectiveUngrouped = state.ungroupedFilter
                    val filter = LibraryFilterDto(
                        search = state.searchQuery.trim().ifEmpty { null },
                        format = null,
                        status = null,
                        groupName = effectiveGroup,
                        ungroupedOnly = effectiveUngrouped,
                        sort = state.sortMode,
                    )
                    val books = engine.listBooksFiltered(filter)
                    // The sidebar shows every shelf's book count regardless of the active search/group filter,
                    // so keep an unfiltered snapshot to derive the counts from.
                    val allBooks = if (state.searchQuery.isBlank() && effectiveGroup == null && !effectiveUngrouped) {
                        books
                    } else {
                        // Never fall back to the filtered list here: it would zero out the other
                        // shelves' counts. Keep the previous snapshot when the query fails.
                        runCatching { engine.listBooks(null) }.getOrElse { state.allBooksSnapshot }
                    }
                    val groupCounts = allBooks.groupingBy { it.groupName?.trim().orEmpty() }
                        .eachCount()
                        .filterKeys { it.isNotEmpty() }
                    val syncEnabled = WebDavActions.isCloudSyncEnabled(getApplication())
                    LibraryRefreshPayload(
                        books = books,
                        allBooksSnapshot = allBooks,
                        allBookCount = allBooks.size,
                        ungroupedCount = allBooks.count { it.groupName.isNullOrBlank() },
                        groupCounts = groupCounts,
                        groups = groups,
                        effectiveGroup = effectiveGroup,
                        syncEnabled = syncEnabled,
                    )
                }
            }
            result
                .onSuccess { payload ->
                    _uiState.update { s ->
                        val sameSelection = s.groupFilter == state.groupFilter &&
                            s.ungroupedFilter == state.ungroupedFilter
                        val nextGroup = if (sameSelection) payload.effectiveGroup else s.groupFilter
                        s.copy(
                            books = payload.books,
                            allBooksSnapshot = payload.allBooksSnapshot,
                            allBookCount = payload.allBookCount,
                            ungroupedCount = payload.ungroupedCount,
                            groupCounts = payload.groupCounts,
                            groups = payload.groups,
                            groupFilter = nextGroup,
                            ungroupedFilter = s.ungroupedFilter,
                            isLoading = false,
                            cloudSyncEnabled = payload.syncEnabled,
                            previewBook = s.previewBook?.let { pb ->
                                payload.books.firstOrNull { it.bookId == pb.bookId } ?: pb
                            },
                        )
                    }
                }
                .onFailure { err ->
                    _uiState.update {
                        it.copy(
                            isLoading = false,
                            snackbarMessage = str(R.string.library_load_failed_fmt, err.message.orEmpty()),
                        )
                    }
                }
        }
    }

    /** Applies the shelf view state (group / sort / layout) persisted locally or synced from the cloud. */
    private suspend fun applyShelfState() {
        val shelf = withContext(Dispatchers.IO) {
            runCatching { ReaderCoreHolder.engine().loadShelfState() }.getOrNull()
        } ?: return
        if (shelf.updatedAt == 0L) {
            // First run after upgrade: migrate the legacy local group selection.
            val legacy = libraryPrefs.getString(keySelectedGroup, null)?.trim()?.takeIf { it.isNotEmpty() }
            if (legacy != null) persistShelfState()
            return
        }
        if (shelf.updatedAt <= lastAppliedShelfUpdatedAt) return
        lastAppliedShelfUpdatedAt = shelf.updatedAt
        _uiState.update {
            it.copy(
                groupFilter = shelf.selectedGroup,
                sortMode = shelf.sortMode ?: it.sortMode,
            )
        }
    }

    private fun persistShelfState() {
        val s = _uiState.value
        viewModelScope.launch(Dispatchers.IO) {
            runCatching {
                val saved = ReaderCoreHolder.engine().saveShelfState(s.groupFilter, s.sortMode, true)
                lastAppliedShelfUpdatedAt = saved.updatedAt
            }
        }
    }

    fun onSearchQueryChanged(query: String) {
        _uiState.update { it.copy(searchQuery = query) }
        searchDebounceJob?.cancel()
        searchDebounceJob = viewModelScope.launch {
            kotlinx.coroutines.delay(200)
            refreshLibrary()
        }
    }

    fun onGroupFilterSelected(group: String?) {
        val normalized = group?.trim()?.takeIf { it.isNotEmpty() }
        libraryPrefs.edit().apply {
            if (normalized == null) remove(keySelectedGroup) else putString(keySelectedGroup, normalized)
        }.apply()
        _uiState.update { it.copy(groupFilter = normalized, ungroupedFilter = false) }
        persistShelfState()
        refreshLibrary()
    }

    /** Selects the pseudo-shelf that lists every book not assigned to any shelf. */
    fun onUngroupedFilterSelected() {
        libraryPrefs.edit().remove(keySelectedGroup).apply()
        _uiState.update { it.copy(groupFilter = null, ungroupedFilter = true) }
        persistShelfState()
        refreshLibrary()
    }

    fun onSortModeChanged(sortMode: String) {
        _uiState.update { it.copy(sortMode = sortMode) }
        persistShelfState()
        refreshLibrary()
    }

    fun pullToRefresh(context: Context) {
        if (_uiState.value.isRefreshing || _uiState.value.isSyncing) return
        val appContext = context.applicationContext
        viewModelScope.launch {
            _uiState.update { it.copy(isRefreshing = true) }
            try {
                    _uiState.update { it.copy(isSyncing = true) }
                    val outcome = withContext(Dispatchers.IO) {
                        runCatching {
                            val cfg = WebDavActions.loadConfig(appContext)
                            if (cfg.enabled && WebDavActions.isSyncConfigured(cfg)) {
                                ReaderCoreHolder.engine().syncWebdav(cfg).also {
                                    WebDavActions.recordFullSyncCompleted()
                                }
                            } else {
                                null
                            }
                        }
                    }
                    outcome
                        .onSuccess { res ->
                            if (res == null) {
                                _uiState.update { it.copy(isSyncing = false) }
                                refreshLibrary(applyRemoteShelfState = false)
                            } else {
                                val msg = str(
                                    R.string.library_sync_done_fmt,
                                    res.booksAdded.toInt(),
                                    res.statesUploaded.toInt(),
                                    res.statesDownloaded.toInt(),
                                ) + if (res.conflicts.isNotEmpty()) {
                                    str(R.string.library_sync_conflicts_fmt, res.conflicts.size)
                                } else {
                                    ""
                                } + if (res.failures.isNotEmpty()) {
                                    str(R.string.library_sync_failures_fmt, res.failures.size)
                                } else {
                                    ""
                                }
                                _uiState.update { it.copy(isSyncing = false, snackbarMessage = msg) }
                                refreshLibrary(applyRemoteShelfState = true)
                            }
                        }
                        .onFailure { err ->
                            _uiState.update {
                                it.copy(
                                    isSyncing = false,
                                    snackbarMessage = str(R.string.library_sync_failed_fmt, err.message.orEmpty()),
                                )
                            }
                        }
            } finally {
                _uiState.update { it.copy(isRefreshing = false) }
            }
        }
    }

    fun clearSnackbar(expectedMessage: String? = null) {
        _uiState.update {
            if (expectedMessage == null || it.snackbarMessage == expectedMessage) {
                it.copy(snackbarMessage = null)
            } else {
                it
            }
        }
    }

    fun startEditBook(book: BookSummaryDto) {
        _uiState.update { it.copy(editingBook = book) }
    }

    fun dismissEditBook() {
        _uiState.update { it.copy(editingBook = null) }
    }

    fun startDeleteBook(book: BookSummaryDto) {
        _uiState.update { it.copy(deletingBook = book) }
        viewModelScope.launch {
            val enabled = WebDavActions.isCloudSyncEnabled(getApplication())
            _uiState.update { s ->
                if (s.deletingBook?.bookId == book.bookId) s.copy(cloudSyncEnabled = enabled) else s
            }
        }
    }

    fun dismissDeleteBook() {
        _uiState.update { it.copy(deletingBook = null) }
    }

    fun dismissPreview() {
        _uiState.update {
            it.copy(
                previewBook = null,
            )
        }
    }

    fun syncWebDav(context: Context) {
        if (_uiState.value.isSyncing) return
        val appContext = context.applicationContext
        viewModelScope.launch {
            _uiState.update { it.copy(isSyncing = true) }
            val outcome = withContext(Dispatchers.IO) {
                runCatching {
                    val cfg = WebDavActions.loadConfig(appContext)
                    if (!cfg.enabled || !WebDavActions.isSyncConfigured(cfg)) {
                        return@runCatching null
                    }
                    ReaderCoreHolder.engine().syncWebdav(cfg).also {
                        WebDavActions.recordFullSyncCompleted()
                    }
                }
            }
            outcome
                .onSuccess { res ->
                    val msg = if (res == null) {
                        str(R.string.library_sync_not_configured)
                    } else {
                        str(
                            R.string.library_sync_done_fmt,
                            res.booksAdded.toInt(),
                            res.statesUploaded.toInt(),
                            res.statesDownloaded.toInt(),
                        ) + if (res.conflicts.isNotEmpty()) {
                            str(R.string.library_sync_conflicts_fmt, res.conflicts.size)
                        } else {
                            ""
                        } + if (res.failures.isNotEmpty()) {
                            str(R.string.library_sync_failures_fmt, res.failures.size)
                        } else {
                            ""
                        }
                    }
                    _uiState.update { it.copy(isSyncing = false, snackbarMessage = msg) }
                    if (res != null) refreshLibrary(applyRemoteShelfState = true)
                }
                .onFailure { err ->
                    _uiState.update {
                        it.copy(
                            isSyncing = false,
                            snackbarMessage = str(R.string.library_sync_failed_fmt, err.message.orEmpty()),
                        )
                    }
                }
        }
    }

    fun importUris(context: Context, uris: List<Uri>) {
        if (uris.isEmpty()) return
        val appContext = context.applicationContext
        viewModelScope.launch {
            _uiState.update { it.copy(isImporting = true) }
            val importedCount = withContext(Dispatchers.IO) {
                val engine = ReaderCoreHolder.engine()
                val tmpDir = File(appContext.cacheDir, "import_tmp").apply { mkdirs() }
                var count = 0
                var lastError: String? = null

                for (uri in uris) {
                    val mime = appContext.contentResolver.getType(uri)
                    val displayName = resolveDisplayName(appContext, uri)
                    val safeName = sanitizeImportFileName(displayName, mime)
                    val tmpFile = File(tmpDir, "${UUID.randomUUID()}_$safeName")
                    try {
                        val input = appContext.contentResolver.openInputStream(uri)
                            ?: error(str(R.string.library_unreadable_file))
                        input.use { src ->
                            tmpFile.outputStream().use { dst -> src.copyTo(dst) }
                        }
                        engine.importBook(tmpFile.absolutePath, safeName)
                        count += 1
                    } catch (t: Throwable) {
                        lastError = t.message ?: t.javaClass.simpleName
                    } finally {
                        tmpFile.delete()
                    }
                }
                count to lastError
            }

            val (count, lastError) = importedCount
            val message = when {
                count > 0 && lastError == null -> str(R.string.library_imported_ok_fmt, count)
                count > 0 -> str(R.string.library_imported_partial_fmt, count, lastError.orEmpty())
                else -> str(R.string.library_import_failed_fmt, lastError ?: str(R.string.library_unknown_error))
            }
            _uiState.update { it.copy(isImporting = false, snackbarMessage = message) }
            refreshLibrary()
            if (count > 0) WebDavActions.triggerBackgroundSync(appContext)
        }
    }

    fun updateCover(context: Context, bookId: String, imageUri: Uri) {
        val appContext = context.applicationContext
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                val tmpDir = File(appContext.cacheDir, "cover_tmp").apply { mkdirs() }
                val tmpFile = File(tmpDir, "${UUID.randomUUID()}.img")
                try {
                    val input = appContext.contentResolver.openInputStream(imageUri)
                        ?: error(str(R.string.library_unreadable_image))
                    input.use { src -> tmpFile.outputStream().use { dst -> src.copyTo(dst) } }
                    runCatching {
                        ReaderCoreHolder.engine().updateBookCover(bookId, tmpFile.absolutePath)
                    }
                } finally {
                    tmpFile.delete()
                }
            }
            result
                .onSuccess { updated ->
                    _uiState.update { s ->
                        s.copy(
                            editingBook = if (s.editingBook?.bookId == bookId) updated else s.editingBook,
                            previewBook = if (s.previewBook?.bookId == bookId) updated else s.previewBook,
                            snackbarMessage = str(R.string.library_cover_updated),
                        )
                    }
                    refreshLibrary()
                    WebDavActions.triggerBackgroundSync(appContext)
                }
                .onFailure { err ->
                    _uiState.update {
                        it.copy(snackbarMessage = str(R.string.library_cover_failed_fmt, err.message.orEmpty()))
                    }
                }
        }
    }

    fun saveBookMetadata(
        bookId: String,
        title: String,
        author: String,
        description: String?,
        groupName: String?,
    ) {
        val preservedStatus = _uiState.value.books.firstOrNull { it.bookId == bookId }?.readingStatus ?: "unread"
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    ReaderCoreHolder.engine().updateBookMeta(
                        bookId = bookId,
                        title = title.trim(),
                        author = author.trim(),
                        description = description?.trim()?.ifEmpty { null },
                        groupName = groupName?.trim()?.ifEmpty { null },
                        status = preservedStatus,
                    )
                }
            }
            result
                .onSuccess { updated ->
                    _uiState.update { s ->
                        s.copy(
                            editingBook = null,
                            previewBook = if (s.previewBook?.bookId == bookId) updated else s.previewBook,
                            snackbarMessage = str(R.string.library_meta_updated),
                        )
                    }
                    refreshLibrary()
                    WebDavActions.triggerBackgroundSync(getApplication())
                }
                .onFailure { err ->
                    _uiState.update {
                        it.copy(snackbarMessage = str(R.string.library_meta_failed_fmt, err.message.orEmpty()))
                    }
                }
        }
    }

    fun cancelExportDownload() {
        val targetId = _uiState.value.downloadingBook?.bookId ?: return
        cancelledExportDownloadBookId = targetId
        exportDownloadJob?.cancel()
        exportDownloadJob = null
        _uiState.update {
            it.copy(
                downloadingBook = null,
                downloadBytes = 0L,
                downloadTotalBytes = null,
            )
        }
        viewModelScope.launch(Dispatchers.IO) {
            runCatching { ReaderCoreHolder.engine().cancelDownload(targetId) }
        }
    }

    fun requestExportBook(context: Context, book: BookSummaryDto) {
        if (!book.hasLocalFile && _uiState.value.downloadingBook != null) return
        val appContext = context.applicationContext
        val needsDownload = !book.hasLocalFile
        if (needsDownload && !book.hasFileOnRemote) {
            _uiState.update {
                it.copy(snackbarMessage = str(R.string.library_export_not_downloaded))
            }
            return
        }
        cancelledExportDownloadBookId = null
        val job = viewModelScope.launch {
            var pollJob: kotlinx.coroutines.Job? = null
            if (needsDownload) {
                _uiState.update {
                    it.copy(
                        downloadingBook = book,
                        downloadBytes = 0L,
                        downloadTotalBytes = book.fileSize.toLong().takeIf { sz -> sz > 0L },
                    )
                }
                pollJob = launch {
                    while (true) {
                        val prog = runCatching {
                            ReaderCoreHolder.engine().getDownloadProgress(book.bookId)
                        }.getOrNull()
                        if (prog != null) {
                            _uiState.update { state ->
                                if (state.downloadingBook?.bookId == book.bookId) {
                                    state.copy(
                                        downloadBytes = prog.downloadedBytes.toLong(),
                                        downloadTotalBytes = prog.totalBytes?.toLong()?.takeIf { it > 0L }
                                            ?: state.downloadTotalBytes,
                                    )
                                } else {
                                    state
                                }
                            }
                        }
                        kotlinx.coroutines.delay(150)
                    }
                }
            }
            try {
                val result = withContext(Dispatchers.IO) {
                    runCatching {
                        if (needsDownload) {
                            WebDavActions.downloadBook(appContext, book.bookId)
                        }
                        if (cancelledExportDownloadBookId == book.bookId) {
                            null
                        } else {
                            ReaderCoreHolder.engine().getBookExportInfo(book.bookId)
                        }
                    }
                }
                if (cancelledExportDownloadBookId == book.bookId) return@launch
                result
                    .onSuccess { info ->
                        if (info == null) return@onSuccess
                        if (needsDownload) {
                            refreshLibrary()
                        }
                        _uiState.update { it.copy(pendingExport = info) }
                    }
                    .onFailure { err ->
                        if (cancelledExportDownloadBookId == book.bookId) return@onFailure
                        _uiState.update {
                            it.copy(snackbarMessage = str(R.string.library_export_failed_fmt, err.message.orEmpty()))
                        }
                    }
            } finally {
                pollJob?.cancel()
                if (needsDownload) {
                    _uiState.update { state ->
                        if (state.downloadingBook?.bookId == book.bookId) {
                            state.copy(
                                downloadingBook = null,
                                downloadBytes = 0L,
                                downloadTotalBytes = null,
                            )
                        } else {
                            state
                        }
                    }
                    exportDownloadJob = null
                }
            }
        }
        if (needsDownload) {
            exportDownloadJob = job
        }
    }

    fun completeBookExport(context: Context, destUri: Uri?) {
        val info = _uiState.value.pendingExport ?: return
        _uiState.update { it.copy(pendingExport = null) }
        if (destUri == null) return
        val appContext = context.applicationContext
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val src = File(info.localPath)
                    val out = appContext.contentResolver.openOutputStream(destUri)
                        ?: error(str(R.string.library_unreadable_file))
                    out.use { output ->
                        src.inputStream().use { input ->
                            input.copyTo(output)
                        }
                    }
                }
            }
            result
                .onSuccess {
                    _uiState.update {
                        it.copy(snackbarMessage = str(R.string.library_export_success_fmt, info.suggestedFilename))
                    }
                }
                .onFailure { err ->
                    _uiState.update {
                        it.copy(snackbarMessage = str(R.string.library_export_failed_fmt, err.message.orEmpty()))
                    }
                }
        }
    }

    fun confirmDeleteBook(
        context: Context,
        book: BookSummaryDto,
        deleteLocalFile: Boolean,
        deleteCloudFile: Boolean,
    ) {
        val appContext = context.applicationContext
        // Dismiss the delete dialog immediately upon confirmation instead of waiting on disk/network I/O.
        _uiState.update {
            it.copy(
                deletingBook = null,
                previewBook = if (it.previewBook?.bookId == book.bookId) null else it.previewBook,
            )
        }
        if (TtsPlayer.state.value.bookId == book.bookId) {
            TtsPlayer.stop(appContext)
        }
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    ReaderCoreHolder.engine().deleteBook(book.bookId, deleteLocalFile, deleteCloudFile)
                }
            }
            result
                .onSuccess {
                    refreshLibrary()
                    val msg = if (deleteCloudFile) {
                        val cloudRes = withContext(Dispatchers.IO) {
                            runCatching {
                                WebDavActions.deleteRemoteBook(appContext, book.bookId)
                            }
                        }
                        if (cloudRes.isSuccess) {
                            str(R.string.library_removed_with_cloud_fmt, book.title)
                        } else {
                            str(R.string.library_removed_cloud_queued_fmt, book.title)
                        }
                    } else {
                        str(R.string.library_removed_fmt, book.title)
                    }
                    _uiState.update {
                        it.copy(
                            deletingBook = null,
                            previewBook = if (it.previewBook?.bookId == book.bookId) null else it.previewBook,
                            snackbarMessage = msg,
                        )
                    }
                }
                .onFailure { err ->
                    _uiState.update {
                        it.copy(
                            deletingBook = null,
                            snackbarMessage = str(R.string.library_remove_failed_fmt, err.message.orEmpty()),
                        )
                    }
                }
        }
    }

    fun openPreview(book: BookSummaryDto) {
        _uiState.update { it.copy(previewBook = book) }
    }

    private fun resolveDisplayName(context: Context, uri: Uri): String? {
        if (uri.scheme == "file") {
            return uri.lastPathSegment
        }
        context.contentResolver.query(
            uri,
            arrayOf(OpenableColumns.DISPLAY_NAME),
            null,
            null,
            null,
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0) return cursor.getString(idx)
            }
        }
        return uri.lastPathSegment
    }
}
