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
    val groups: List<String> = emptyList(),
    val searchQuery: String = "",
    val groupFilter: String? = null,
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
    val previewToc: List<TocItemDto> = emptyList(),
    val previewSnippet: String? = null,
    val previewPdfBitmap: Bitmap? = null,
    val previewLoading: Boolean = false,
    val previewError: String? = null,
    val pendingExport: BookExportInfoDto? = null,
)

private data class LibraryRefreshPayload(
    val books: List<BookSummaryDto>,
    val groups: List<String>,
    val effectiveGroup: String?,
    val syncEnabled: Boolean,
)

class LibraryViewModel(app: Application) : AndroidViewModel(app) {
    private val libraryPrefs = app.getSharedPreferences("reader_library_prefs", Context.MODE_PRIVATE)
    private val keySelectedGroup = "selected_group_filter"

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
                    val filter = LibraryFilterDto(
                        search = state.searchQuery.trim().ifEmpty { null },
                        format = null,
                        status = null,
                        groupName = effectiveGroup,
                        sort = state.sortMode,
                    )
                    val books = engine.listBooksFiltered(filter)
                    val syncEnabled = WebDavActions.isCloudSyncEnabled(getApplication())
                    LibraryRefreshPayload(
                        books = books,
                        groups = groups,
                        effectiveGroup = effectiveGroup,
                        syncEnabled = syncEnabled,
                    )
                }
            }
            result
                .onSuccess { payload ->
                    _uiState.update { s ->
                        val nextGroup = if (s.groupFilter == state.groupFilter) {
                            payload.effectiveGroup
                        } else {
                            s.groupFilter
                        }
                        s.copy(
                            books = payload.books,
                            groups = payload.groups,
                            groupFilter = nextGroup,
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
        refreshLibrary()
    }

    fun onGroupFilterSelected(group: String?) {
        val normalized = group?.trim()?.takeIf { it.isNotEmpty() }
        libraryPrefs.edit().apply {
            if (normalized == null) remove(keySelectedGroup) else putString(keySelectedGroup, normalized)
        }.apply()
        _uiState.update { it.copy(groupFilter = normalized) }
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
                val cfg = WebDavActions.loadConfig(appContext)
                if (cfg.enabled && cfg.serverUrl.isNotBlank()) {
                    _uiState.update { it.copy(isSyncing = true) }
                    val outcome = runCatching { ReaderCoreHolder.engine().syncWebdav(cfg) }
                    outcome
                        .onSuccess { res ->
                            WebDavActions.recordFullSyncCompleted()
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
                        .onFailure { err ->
                            _uiState.update {
                                it.copy(
                                    isSyncing = false,
                                    snackbarMessage = str(R.string.library_sync_failed_fmt, err.message.orEmpty()),
                                )
                            }
                        }
                } else {
                    refreshLibrary(applyRemoteShelfState = false)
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
                previewToc = emptyList(),
                previewSnippet = null,
                previewPdfBitmap = null,
                previewLoading = false,
                previewError = null,
            )
        }
    }

    fun syncWebDav(context: Context) {
        if (_uiState.value.isSyncing) return
        val appContext = context.applicationContext
        viewModelScope.launch {
            _uiState.update { it.copy(isSyncing = true) }
            val outcome = runCatching {
                val cfg = WebDavActions.loadConfig(appContext)
                if (!cfg.enabled || cfg.serverUrl.isBlank()) {
                    return@runCatching null
                }
                ReaderCoreHolder.engine().syncWebdav(cfg).also {
                    WebDavActions.recordFullSyncCompleted()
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

    fun requestExportBook(context: Context, book: BookSummaryDto) {
        val appContext = context.applicationContext
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    if (!book.hasLocalFile) {
                        if (book.hasFileOnRemote) {
                            WebDavActions.downloadBook(appContext, book.bookId)
                        } else {
                            error(str(R.string.library_export_not_downloaded))
                        }
                    }
                    ReaderCoreHolder.engine().getBookExportInfo(book.bookId)
                }
            }
            result
                .onSuccess { info ->
                    if (!book.hasLocalFile) {
                        refreshLibrary()
                    }
                    _uiState.update { it.copy(pendingExport = info) }
                }
                .onFailure { err ->
                    _uiState.update {
                        it.copy(snackbarMessage = str(R.string.library_export_failed_fmt, err.message.orEmpty()))
                    }
                }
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
        _uiState.update {
            it.copy(
                previewBook = book,
                previewToc = emptyList(),
                previewSnippet = null,
                previewPdfBitmap = null,
                previewLoading = true,
                previewError = null,
            )
        }
        viewModelScope.launch {
            val outcome = withContext(Dispatchers.IO) {
                runCatching {
                    val engine = ReaderCoreHolder.engine()
                    if (!book.hasLocalFile) {
                        return@runCatching Triple(emptyList<TocItemDto>(), str(R.string.library_cloud_download_hint), null)
                    }
                    val toc = runCatching { engine.getBookToc(book.bookId) }.getOrDefault(emptyList())
                    var snippet: String? = null
                    var bitmap: Bitmap? = null

                    when (book.format.uppercase()) {
                        "TXT" -> {
                            val xhtml = engine.getTxtChapterXhtml(book.bookId, 0u)
                            snippet = stripHtmlTagsForPreview(xhtml)
                        }
                        "EPUB" -> {
                            val spine = engine.getEpubSpine(book.bookId)
                            if (spine.isNotEmpty()) {
                                val res = engine.readEpubResource(book.bookId, spine.first())
                                snippet = stripHtmlTagsForPreview(
                                    res.bytes.toString(Charsets.UTF_8),
                                )
                            }
                        }
                        "PDF" -> {
                            val page = engine.renderPdfPage(book.bookId, 0u, 720u)
                            val w = page.width.toInt()
                            val h = page.height.toInt()
                            if (w > 0 && h > 0 && page.rgbaBytes.size >= w * h * 4) {
                                bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888).apply {
                                    copyPixelsFromBuffer(ByteBuffer.wrap(page.rgbaBytes, 0, w * h * 4))
                                }
                            }
                        }
                    }
                    Triple(toc, snippet, bitmap)
                }
            }

            outcome
                .onSuccess { (toc, snippet, bitmap) ->
                    _uiState.update {
                        if (it.previewBook?.bookId == book.bookId) {
                            it.copy(
                                previewToc = toc,
                                previewSnippet = snippet,
                                previewPdfBitmap = bitmap,
                                previewLoading = false,
                            )
                        } else {
                            it
                        }
                    }
                }
                .onFailure { err ->
                    _uiState.update {
                        if (it.previewBook?.bookId == book.bookId) {
                            it.copy(
                                previewLoading = false,
                                previewError = err.message ?: str(R.string.library_preview_failed),
                            )
                        } else {
                            it
                        }
                    }
                }
        }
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
