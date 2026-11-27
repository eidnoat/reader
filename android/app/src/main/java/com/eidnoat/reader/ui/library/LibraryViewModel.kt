package com.eidnoat.reader.ui.library

import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import android.provider.OpenableColumns
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.eidnoat.reader.core.ReaderCoreHolder
import com.eidnoat.reader.ui.webdav.WebDavActions
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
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
    val formatFilter: String? = null,
    val statusFilter: String? = null,
    val groupFilter: String? = null,
    val sortMode: String = "updated_desc",
    val isGridView: Boolean = true,
    val isLoading: Boolean = true,
    val isImporting: Boolean = false,
    val isSyncing: Boolean = false,
    val snackbarMessage: String? = null,
    val editingBook: BookSummaryDto? = null,
    val deletingBook: BookSummaryDto? = null,
    val previewBook: BookSummaryDto? = null,
    val previewToc: List<TocItemDto> = emptyList(),
    val previewSnippet: String? = null,
    val previewPdfBitmap: Bitmap? = null,
    val previewLoading: Boolean = false,
    val previewError: String? = null,
)

class LibraryViewModel : ViewModel() {
    private val _uiState = MutableStateFlow(LibraryUiState())
    val uiState: StateFlow<LibraryUiState> = _uiState.asStateFlow()

    init {
        refreshLibrary()
    }

    fun refreshLibrary() {
        viewModelScope.launch {
            _uiState.update { it.copy(isLoading = true) }
            val state = _uiState.value
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val engine = ReaderCoreHolder.engine()
                    val filter = LibraryFilterDto(
                        search = state.searchQuery.trim().ifEmpty { null },
                        format = state.formatFilter,
                        status = state.statusFilter,
                        groupName = state.groupFilter,
                        sort = state.sortMode,
                    )
                    val books = engine.listBooksFiltered(filter)
                    val groups = engine.listGroups()
                    books to groups
                }
            }
            result
                .onSuccess { (books, groups) ->
                    _uiState.update { s ->
                        s.copy(
                            books = books,
                            groups = groups,
                            isLoading = false,
                            previewBook = s.previewBook?.let { pb -> books.firstOrNull { it.bookId == pb.bookId } ?: pb },
                        )
                    }
                }
                .onFailure { err ->
                    _uiState.update {
                        it.copy(isLoading = false, snackbarMessage = "加载书架失败: ${err.message}")
                    }
                }
        }
    }

    fun onSearchQueryChanged(query: String) {
        _uiState.update { it.copy(searchQuery = query) }
        refreshLibrary()
    }

    fun onFormatFilterSelected(format: String?) {
        _uiState.update { it.copy(formatFilter = format) }
        refreshLibrary()
    }

    fun onGroupFilterSelected(group: String?) {
        _uiState.update { it.copy(groupFilter = group) }
        refreshLibrary()
    }

    fun onStatusFilterSelected(status: String?) {
        _uiState.update { it.copy(statusFilter = status) }
        refreshLibrary()
    }

    fun onSortModeChanged(sortMode: String) {
        _uiState.update { it.copy(sortMode = sortMode) }
        refreshLibrary()
    }

    fun toggleViewMode() {
        _uiState.update { it.copy(isGridView = !it.isGridView) }
    }

    fun clearSnackbar() {
        _uiState.update { it.copy(snackbarMessage = null) }
    }

    fun startEditBook(book: BookSummaryDto) {
        _uiState.update { it.copy(editingBook = book) }
    }

    fun dismissEditBook() {
        _uiState.update { it.copy(editingBook = null) }
    }

    fun startDeleteBook(book: BookSummaryDto) {
        _uiState.update { it.copy(deletingBook = book) }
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
                ReaderCoreHolder.engine().syncWebdav(cfg)
            }
            outcome
                .onSuccess { res ->
                    val msg = if (res == null) {
                        "请先在 WebDAV 标签页配置并启用同步"
                    } else {
                        "同步完成: 新增 ${res.booksAdded}, 进度 ↑${res.statesUploaded} ↓${res.statesDownloaded}" +
                            if (res.conflicts.isNotEmpty()) ", 存在 ${res.conflicts.size} 个冲突请在 WebDAV 页确认" else ""
                    }
                    _uiState.update { it.copy(isSyncing = false, snackbarMessage = msg) }
                    if (res != null) refreshLibrary()
                }
                .onFailure { err ->
                    _uiState.update {
                        it.copy(isSyncing = false, snackbarMessage = "同步失败: ${err.message}")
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
                            ?: error("无法读取所选文件")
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
                count > 0 && lastError == null -> "已导入 $count 本书籍"
                count > 0 -> "已导入 $count 本书籍，部分文件失败: $lastError"
                else -> "导入失败: ${lastError ?: "未知错误"}"
            }
            _uiState.update { it.copy(isImporting = false, snackbarMessage = message) }
            refreshLibrary()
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
                        ?: error("无法读取所选图片")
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
                            snackbarMessage = "已更新封面",
                        )
                    }
                    refreshLibrary()
                }
                .onFailure { err ->
                    _uiState.update { it.copy(snackbarMessage = "更换封面失败: ${err.message}") }
                }
        }
    }

    fun saveBookMetadata(
        bookId: String,
        title: String,
        author: String,
        groupName: String?,
        status: String,
    ) {
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    ReaderCoreHolder.engine().updateBookMeta(
                        bookId = bookId,
                        title = title.trim(),
                        author = author.trim(),
                        groupName = groupName?.trim()?.ifEmpty { null },
                        status = status,
                    )
                }
            }
            result
                .onSuccess { updated ->
                    _uiState.update { s ->
                        s.copy(
                            editingBook = null,
                            previewBook = if (s.previewBook?.bookId == bookId) updated else s.previewBook,
                            snackbarMessage = "已更新书籍信息",
                        )
                    }
                    refreshLibrary()
                }
                .onFailure { err ->
                    _uiState.update {
                        it.copy(snackbarMessage = "更新失败: ${err.message}")
                    }
                }
        }
    }

    fun confirmDeleteBook(book: BookSummaryDto, deleteLocalFile: Boolean) {
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    ReaderCoreHolder.engine().deleteBook(book.bookId, deleteLocalFile)
                }
            }
            result
                .onSuccess {
                    _uiState.update {
                        it.copy(
                            deletingBook = null,
                            previewBook = if (it.previewBook?.bookId == book.bookId) null else it.previewBook,
                            snackbarMessage = "已移除《${book.title}》",
                        )
                    }
                    refreshLibrary()
                }
                .onFailure { err ->
                    _uiState.update {
                        it.copy(deletingBook = null, snackbarMessage = "删除失败: ${err.message}")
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
                        return@runCatching Triple(emptyList<TocItemDto>(), "书籍尚未下载到本地，点击卡片即可从 WebDAV 下载后阅读。", null)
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
                                previewError = err.message ?: "预览加载失败",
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
