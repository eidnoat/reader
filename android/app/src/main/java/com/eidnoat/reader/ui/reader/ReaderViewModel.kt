package com.eidnoat.reader.ui.reader

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.eidnoat.reader.core.ReaderCoreHolder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.BookNoteDto
import uniffi.reader_ffi.BookSummaryDto
import uniffi.reader_ffi.CustomAssetDto
import uniffi.reader_ffi.SearchHitDto
import uniffi.reader_ffi.TocItemDto
import java.io.File
import java.util.UUID

data class JumpSnapshot(
    val sectionIndex: Int,
    val pdfPageIndex: Int,
    val locator: String,
    val fraction: Double,
    val label: String,
)

data class ReaderUiState(
    val book: BookSummaryDto? = null,
    val toc: List<TocItemDto> = emptyList(),
    val epubSpine: List<String> = emptyList(),
    val notes: List<BookNoteDto> = emptyList(),
    val customFonts: List<CustomAssetDto> = emptyList(),
    val customTextures: List<CustomAssetDto> = emptyList(),
    val txtEncoding: String = "UTF-8",
    val txtCustomRegex: String? = null,
    val isTablet: Boolean = false,
    val settings: ViewSettingsState = ViewSettingsState(),
    val hasBookOverride: Boolean = false,
    val sectionIndex: Int = 0,
    val pageCurrent: Int = 1,
    val pageTotal: Int = 1,
    val overallFraction: Double = 0.0,
    val currentLocator: String = "char:0",
    val pendingWebAnchor: String? = null,
    val pendingSearchQuery: String? = null,
    val pdfPageIndex: Int = 0,
    val pdfPageCount: Int = 1,
    val pdfFitWidth: Boolean = true,
    val pdfKeepCoverSpread: Boolean = true,
    val contentRevision: Int = 0,
    val isLoading: Boolean = true,
    val errorMessage: String? = null,
    val showHud: Boolean = false,
    val showToc: Boolean = false,
    val showSettings: Boolean = false,
    val showSearch: Boolean = false,
    val showNotes: Boolean = false,
    val undoSnapshot: JumpSnapshot? = null,
    val hasTextSelection: Boolean = false,
    val pendingNoteEdit: Triple<SelectionPayload?, BookNoteDto?, Boolean>? = null,
    val footnotePopup: Pair<String, String>? = null,
    val fullscreenImageUrl: String? = null,
    val pdfExtractedText: String? = null,
    val searchQuery: String = "",
    val searchResults: List<SearchHitDto> = emptyList(),
    val isSearching: Boolean = false,
    val snackbarMessage: String? = null,
    val exportedMarkdown: String? = null,
)

class ReaderViewModel : ViewModel() {
    private val _uiState = MutableStateFlow(ReaderUiState())
    val uiState: StateFlow<ReaderUiState> = _uiState.asStateFlow()

    private var initializedBookId: String? = null
    private var saveProgressJob: Job? = null

    fun openBook(book: BookSummaryDto, isTablet: Boolean) {
        if (initializedBookId == book.bookId) {
            if (_uiState.value.isTablet != isTablet) {
                reloadEffectiveSettings(book.bookId, isTablet)
            }
            return
        }
        initializedBookId = book.bookId
        _uiState.update {
            it.copy(
                book = book,
                isTablet = isTablet,
                isLoading = true,
                errorMessage = null,
            )
        }

        viewModelScope.launch {
            val loaded = withContext(Dispatchers.IO) {
                runCatching {
                    val engine = ReaderCoreHolder.engine()
                    val freshBook = engine.getBook(book.bookId) ?: book
                    val toc = runCatching { engine.getBookToc(book.bookId) }.getOrDefault(emptyList())
                    val spine = if (freshBook.format.equals("EPUB", ignoreCase = true)) {
                        runCatching { engine.getEpubSpine(book.bookId) }.getOrDefault(emptyList())
                    } else {
                        emptyList()
                    }
                    val notes = runCatching { engine.listNotes(book.bookId) }.getOrDefault(emptyList())
                    val fonts = runCatching { engine.listCustomAssets("font") }.getOrDefault(emptyList())
                    val textures = runCatching { engine.listCustomAssets("texture") }.getOrDefault(emptyList())
                    val txtMeta = if (freshBook.format.equals("TXT", ignoreCase = true)) {
                        runCatching { engine.getTxtMeta(book.bookId) }.getOrNull()
                    } else {
                        null
                    }
                    val hasOverride = runCatching { engine.hasBookViewSettings(book.bookId) }.getOrDefault(false)
                    val settingsJson = engine.getViewSettingsJson(isTablet, book.bookId)
                    val parsedSettings = ViewSettingsState.fromJson(settingsJson)
                    val progress = runCatching { engine.getProgress(book.bookId) }.getOrNull()
                    LoadedBookPayload(
                        book = freshBook,
                        toc = toc,
                        epubSpine = spine,
                        notes = notes,
                        fonts = fonts,
                        textures = textures,
                        txtEncoding = txtMeta?.encoding ?: "UTF-8",
                        txtCustomRegex = txtMeta?.customRegex,
                        hasBookOverride = hasOverride,
                        settings = parsedSettings,
                        progressSection = progress?.sectionIndex?.toInt() ?: 0,
                        progressLocator = progress?.locator ?: "char:0",
                        progressFraction = progress?.fraction ?: freshBook.progressFraction,
                        progressPageCur = progress?.pageCurrent?.toInt() ?: 1,
                        progressPageTotal = progress?.pageTotal?.toInt() ?: (freshBook.pageCount?.toInt() ?: 1),
                    )
                }
            }

            loaded
                .onSuccess { p ->
                    val isPdf = p.book.format.equals("PDF", ignoreCase = true)
                    val totalSections = sectionCountFor(p.book, p.epubSpine, p.toc)
                    val clampedSec = if (isPdf) 0 else p.progressSection.coerceIn(0, (totalSections - 1).coerceAtLeast(0))
                    val pdfTotal = (p.book.pageCount?.toInt() ?: p.progressPageTotal).coerceAtLeast(1)
                    val pdfPage = if (isPdf) {
                        val parsed = p.progressLocator.removePrefix("page:").toIntOrNull()
                            ?: (p.progressPageCur - 1)
                        parsed.coerceIn(0, (pdfTotal - 1).coerceAtLeast(0))
                    } else {
                        0
                    }

                    _uiState.update {
                        it.copy(
                            book = p.book,
                            toc = p.toc,
                            epubSpine = p.epubSpine,
                            notes = p.notes,
                            customFonts = p.fonts,
                            customTextures = p.textures,
                            txtEncoding = p.txtEncoding,
                            txtCustomRegex = p.txtCustomRegex,
                            hasBookOverride = p.hasBookOverride,
                            settings = p.settings,
                            sectionIndex = clampedSec,
                            pdfPageIndex = pdfPage,
                            pdfPageCount = pdfTotal,
                            pageCurrent = if (isPdf) pdfPage + 1 else p.progressPageCur,
                            pageTotal = if (isPdf) pdfTotal else p.progressPageTotal,
                            overallFraction = p.progressFraction.coerceIn(0.0, 1.0),
                            currentLocator = p.progressLocator,
                            pendingWebAnchor = if (isPdf) null else p.progressLocator,
                            isLoading = false,
                        )
                    }
                }
                .onFailure { err ->
                    _uiState.update {
                        it.copy(
                            isLoading = false,
                            errorMessage = err.message ?: "无法打开书籍",
                        )
                    }
                }
        }
    }

    private fun sectionCountFor(
        book: BookSummaryDto,
        spine: List<String>,
        toc: List<TocItemDto>,
    ): Int = when (book.format.uppercase()) {
        "EPUB" -> spine.size.coerceAtLeast(1)
        "TXT" -> (book.pageCount?.toInt() ?: toc.size).coerceAtLeast(1)
        else -> (book.pageCount?.toInt() ?: 1).coerceAtLeast(1)
    }

    private fun reloadEffectiveSettings(bookId: String, isTablet: Boolean) {
        viewModelScope.launch {
            val loaded = withContext(Dispatchers.IO) {
                runCatching {
                    val engine = ReaderCoreHolder.engine()
                    val hasOverride = engine.hasBookViewSettings(bookId)
                    val settings = ViewSettingsState.fromJson(engine.getViewSettingsJson(isTablet, bookId))
                    hasOverride to settings
                }
            }
            loaded.onSuccess { (hasOverride, settings) ->
                _uiState.update {
                    it.copy(isTablet = isTablet, hasBookOverride = hasOverride, settings = settings)
                }
            }
        }
    }

    fun buildBridgeConfigJson(hingeGapDp: Int, isSystemDark: Boolean = false): String {
        val state = _uiState.value
        val s = state.settings
        val palette = resolveReaderPalette(s, isSystemDark = isSystemDark)
        val isTxt = state.book?.format.equals("TXT", ignoreCase = true)
        val effCols = resolveEffectiveColumnCount(
            s,
            if (state.isTablet) com.eidnoat.reader.ui.adaptive.DeviceLayoutClass.TabletExpanded else com.eidnoat.reader.ui.adaptive.DeviceLayoutClass.PhoneCompact,
            hingeGapDp,
        )
        val customFont = s.customFontId?.let { id -> state.customFonts.firstOrNull { it.assetId == id } }
        return org.json.JSONObject().apply {
            put("isTxt", isTxt)
            put("bgHex", palette.bgHex)
            put("fgHex", palette.fgHex)
            put("accentHex", palette.accentHex)
            put("isDark", palette.isDark)
            put("fontFamily", s.fontFamily)
            put("customFontId", customFont?.assetId ?: "")
            put("customFontFamily", customFont?.family ?: "")
            put("fontSizeSp", s.fontSizeSp.toDouble())
            put("fontWeight", s.fontWeight)
            put("lineHeight", s.lineHeight.toDouble())
            put("paragraphSpacingEm", s.paragraphSpacingEm.toDouble())
            put("textIndentEm", s.textIndentEm)
            put("letterSpacingPx", s.letterSpacingPx.toDouble())
            put("textAlignment", s.textAlignment)
            put("hyphenation", s.hyphenation)
            put("overrideBookFont", s.overrideBookFont)
            put("overrideBookLayout", s.overrideBookLayout)
            put("overrideBookColor", s.overrideBookColor)
            put("dimImagesInDark", s.dimImagesInDark)
            put("invertTransparentImagesInDark", s.invertTransparentImagesInDark)
            put("backgroundTextureId", s.backgroundTextureId)
            put("backgroundTextureOpacity", s.backgroundTextureOpacity.toDouble())
            put("marginTopDp", s.marginTopDp)
            put("marginBottomDp", s.marginBottomDp)
            put("marginLeftDp", s.marginLeftDp)
            put("marginRightDp", s.marginRightDp)
            put("readingFlow", s.readingFlow)
            put("pageTurnAnimation", s.pageTurnAnimation)
            put("effectiveColumns", effCols)
            put("columnGapDp", s.columnGapDp)
            put("maxLineWidthDp", s.maxLineWidthDp)
            put("writingMode", s.writingMode)
            put("hingeGapDp", hingeGapDp)
        }.toString()
    }

    fun updateSettings(transform: (ViewSettingsState) -> ViewSettingsState) {
        val state = _uiState.value
        val updated = transform(state.settings)
        _uiState.update { it.copy(settings = updated) }
        val bookId = state.book?.bookId ?: return
        val scope = when {
            state.hasBookOverride -> "book:$bookId"
            state.isTablet -> "global:tablet"
            else -> "global:phone"
        }
        viewModelScope.launch(Dispatchers.IO) {
            runCatching { ReaderCoreHolder.engine().saveViewSettingsJson(scope, updated.toJson()) }
        }
    }

    fun enableBookOverride(enable: Boolean) {
        val state = _uiState.value
        val bookId = state.book?.bookId ?: return
        if (enable) {
            _uiState.update { it.copy(hasBookOverride = true, snackbarMessage = "已启用本书独立排版配置") }
            viewModelScope.launch(Dispatchers.IO) {
                runCatching { ReaderCoreHolder.engine().saveViewSettingsJson("book:$bookId", state.settings.toJson()) }
            }
        } else {
            viewModelScope.launch {
                withContext(Dispatchers.IO) {
                    runCatching { ReaderCoreHolder.engine().clearBookViewSettings(bookId) }
                }
                reloadEffectiveSettings(bookId, state.isTablet)
                _uiState.update { it.copy(snackbarMessage = "已恢复跟随全局默认配置") }
            }
        }
    }

    fun onWebPositionChanged(pageCur: Int, pageTot: Int, chapterFraction: Double, locator: String) {
        val state = _uiState.value
        val book = state.book ?: return
        val secTotal = sectionCountFor(book, state.epubSpine, state.toc)
        val overall = if (secTotal <= 1) {
            chapterFraction.coerceIn(0.0, 1.0)
        } else {
            ((state.sectionIndex + chapterFraction.coerceIn(0.0, 1.0)) / secTotal).coerceIn(0.0, 1.0)
        }
        _uiState.update {
            it.copy(
                pageCurrent = pageCur.coerceAtLeast(1),
                pageTotal = pageTot.coerceAtLeast(1),
                overallFraction = overall,
                currentLocator = locator,
            )
        }
        scheduleProgressSave()
    }

    fun onWebAnchorApplied() {
        _uiState.update { it.copy(pendingWebAnchor = null) }
    }

    fun onSearchHighlightApplied() {
        _uiState.update { it.copy(pendingSearchQuery = null) }
    }

    fun onChapterBoundary(dir: Int) {
        val state = _uiState.value
        val book = state.book ?: return
        val secTotal = sectionCountFor(book, state.epubSpine, state.toc)
        val nextSec = state.sectionIndex + dir
        if (nextSec < 0) {
            _uiState.update { it.copy(snackbarMessage = "已经是第一章") }
            return
        }
        if (nextSec >= secTotal) {
            _uiState.update { it.copy(snackbarMessage = "已读到全书末尾") }
            return
        }
        _uiState.update {
            it.copy(
                sectionIndex = nextSec,
                pendingWebAnchor = if (dir < 0) "__LAST__" else "char:0",
                pageCurrent = 1,
            )
        }
    }

    fun onPdfPageChanged(pageIdx: Int) {
        val state = _uiState.value
        val clamped = pageIdx.coerceIn(0, (state.pdfPageCount - 1).coerceAtLeast(0))
        val frac = if (state.pdfPageCount <= 1) 1.0 else clamped.toDouble() / (state.pdfPageCount - 1).toDouble()
        _uiState.update {
            it.copy(
                pdfPageIndex = clamped,
                pageCurrent = clamped + 1,
                pageTotal = state.pdfPageCount,
                overallFraction = frac.coerceIn(0.0, 1.0),
                currentLocator = "page:$clamped",
            )
        }
        scheduleProgressSave()
    }

    fun nextPdfPage(step: Int = 1) {
        val state = _uiState.value
        if (state.pdfPageIndex + step >= state.pdfPageCount) {
            _uiState.update { it.copy(snackbarMessage = "已是最后一页") }
            return
        }
        onPdfPageChanged(state.pdfPageIndex + step)
    }

    fun prevPdfPage(step: Int = 1) {
        val state = _uiState.value
        if (state.pdfPageIndex - step < 0) {
            _uiState.update { it.copy(snackbarMessage = "已是第一页") }
            return
        }
        onPdfPageChanged(state.pdfPageIndex - step)
    }

    fun togglePdfFitWidth() {
        _uiState.update { it.copy(pdfFitWidth = !it.pdfFitWidth) }
    }

    fun togglePdfKeepCoverSpread() {
        _uiState.update { it.copy(pdfKeepCoverSpread = !it.pdfKeepCoverSpread) }
    }

    private fun pushUndoSnapshot(label: String) {
        val state = _uiState.value
        _uiState.update {
            it.copy(
                undoSnapshot = JumpSnapshot(
                    sectionIndex = state.sectionIndex,
                    pdfPageIndex = state.pdfPageIndex,
                    locator = state.currentLocator,
                    fraction = state.overallFraction,
                    label = label,
                ),
            )
        }
    }

    fun undoLastJump() {
        val snap = _uiState.value.undoSnapshot ?: return
        val isPdf = _uiState.value.book?.format.equals("PDF", ignoreCase = true)
        _uiState.update { it.copy(undoSnapshot = null) }
        if (isPdf) {
            onPdfPageChanged(snap.pdfPageIndex)
        } else {
            _uiState.update {
                it.copy(
                    sectionIndex = snap.sectionIndex,
                    pendingWebAnchor = snap.locator,
                )
            }
        }
    }

    fun dismissUndoJump() {
        _uiState.update { it.copy(undoSnapshot = null) }
    }

    fun jumpToSection(targetSection: Int) {
        val state = _uiState.value
        val book = state.book ?: return
        if (book.format.equals("PDF", ignoreCase = true)) {
            onPdfPageChanged(targetSection)
            return
        }
        val secTotal = sectionCountFor(book, state.epubSpine, state.toc)
        val clamped = targetSection.coerceIn(0, (secTotal - 1).coerceAtLeast(0))
        if (clamped == state.sectionIndex) return
        _uiState.update {
            it.copy(
                sectionIndex = clamped,
                pendingWebAnchor = "char:0",
                pageCurrent = 1,
            )
        }
    }

    fun jumpToTocItem(item: TocItemDto) {
        val state = _uiState.value
        val book = state.book ?: return
        pushUndoSnapshot("目录跳转前")
        when (book.format.uppercase()) {
            "PDF" -> {
                val targetPage = item.page?.toInt() ?: 0
                onPdfPageChanged(targetPage)
            }
            "TXT" -> {
                val targetSec = item.page?.toInt() ?: item.index.toInt()
                _uiState.update {
                    it.copy(
                        sectionIndex = targetSec,
                        pendingWebAnchor = "char:0",
                        showToc = false,
                    )
                }
            }
            "EPUB" -> {
                jumpToEpubHref(item.href)
                _uiState.update { it.copy(showToc = false) }
                return
            }
        }
        _uiState.update { it.copy(showToc = false) }
    }

    fun jumpToEpubHref(href: String) {
        val state = _uiState.value
        val basePath = href.substringBefore('#').trimStart('/')
        val frag = href.substringAfter('#', "").ifBlank { "char:0" }
        val idx = state.epubSpine.indexOfFirst { it == basePath || it.endsWith("/$basePath") || basePath.endsWith("/$it") }
        if (idx >= 0) {
            pushUndoSnapshot("跳转前")
            _uiState.update {
                it.copy(
                    sectionIndex = idx,
                    pendingWebAnchor = frag,
                )
            }
        }
    }

    fun jumpToOverallFraction(targetFraction: Double, webController: ReflowWebController) {
        val state = _uiState.value
        val book = state.book ?: return
        val clamped = targetFraction.coerceIn(0.0, 1.0)
        pushUndoSnapshot("拖动进度条前")

        if (book.format.equals("PDF", ignoreCase = true)) {
            val targetPage = (clamped * (state.pdfPageCount - 1).coerceAtLeast(0)).toInt()
            onPdfPageChanged(targetPage)
            return
        }

        val secTotal = sectionCountFor(book, state.epubSpine, state.toc)
        if (secTotal <= 1) {
            webController.goToFraction(clamped)
        } else {
            val scaled = clamped * secTotal
            val targetSec = scaled.toInt().coerceIn(0, secTotal - 1)
            if (targetSec == state.sectionIndex) {
                val localFrac = (scaled - targetSec).coerceIn(0.0, 1.0)
                webController.goToFraction(localFrac)
            } else {
                _uiState.update {
                    it.copy(
                        sectionIndex = targetSec,
                        pendingWebAnchor = "char:0",
                    )
                }
            }
        }
    }

    fun jumpToSearchHit(hit: SearchHitDto) {
        val state = _uiState.value
        val book = state.book ?: return
        val q = state.searchQuery.trim()
        pushUndoSnapshot("搜索跳转前")
        _uiState.update { it.copy(showSearch = false) }
        if (book.format.equals("PDF", ignoreCase = true)) {
            onPdfPageChanged(hit.sectionIndex.toInt())
            _uiState.update { it.copy(pendingSearchQuery = q) }
        } else {
            _uiState.update {
                it.copy(
                    sectionIndex = hit.sectionIndex.toInt(),
                    pendingSearchQuery = q,
                    pendingWebAnchor = if (state.sectionIndex != hit.sectionIndex.toInt()) "char:0" else null,
                )
            }
        }
    }

    fun jumpToNote(note: BookNoteDto) {
        val state = _uiState.value
        val book = state.book ?: return
        pushUndoSnapshot("批注跳转前")
        _uiState.update { it.copy(showNotes = false) }
        if (book.format.equals("PDF", ignoreCase = true)) {
            val pageIdx = note.locator.removePrefix("page:").toIntOrNull() ?: note.sectionIndex.toInt()
            onPdfPageChanged(pageIdx)
        } else {
            _uiState.update {
                it.copy(
                    sectionIndex = note.sectionIndex.toInt(),
                    pendingWebAnchor = note.locator,
                )
            }
        }
    }

    fun toggleBookmark() {
        val state = _uiState.value
        val book = state.book ?: return
        val isPdf = book.format.equals("PDF", ignoreCase = true)
        val secIdx = if (isPdf) state.pdfPageIndex.toUInt() else state.sectionIndex.toUInt()
        val loc = state.currentLocator
        val existing = state.notes.firstOrNull {
            it.noteType == "bookmark" && it.sectionIndex == secIdx && it.locator == loc
        }

        viewModelScope.launch {
            if (existing != null) {
                withContext(Dispatchers.IO) {
                    runCatching { ReaderCoreHolder.engine().deleteNote(existing.noteId) }
                }
                refreshNotes(book.bookId)
                _uiState.update { it.copy(snackbarMessage = "已取消书签") }
            } else {
                val label = if (isPdf) {
                    "第 ${state.pdfPageIndex + 1} 页书签"
                } else {
                    "第 ${state.pageCurrent} 页书签"
                }
                val dto = BookNoteDto(
                    noteId = "",
                    bookId = book.bookId,
                    noteType = "bookmark",
                    sectionIndex = secIdx,
                    locator = loc,
                    quoteText = label,
                    noteText = null,
                    color = "yellow",
                    style = "highlight",
                    createdAt = 0L,
                    updatedAt = 0L,
                )
                withContext(Dispatchers.IO) {
                    runCatching { ReaderCoreHolder.engine().upsertNote(dto) }
                }
                refreshNotes(book.bookId)
                _uiState.update { it.copy(snackbarMessage = "已添加书签") }
            }
        }
    }

    fun saveSelectionHighlight(
        payload: SelectionPayload,
        color: String,
        style: String,
        noteText: String?,
    ) {
        val state = _uiState.value
        val book = state.book ?: return
        val dto = BookNoteDto(
            noteId = "",
            bookId = book.bookId,
            noteType = if (noteText.isNullOrBlank()) "highlight" else "note",
            sectionIndex = state.sectionIndex.toUInt(),
            locator = "range:${payload.startChar}:${payload.endChar}",
            quoteText = payload.quote,
            noteText = noteText?.trim()?.ifEmpty { null },
            color = color,
            style = style,
            createdAt = 0L,
            updatedAt = 0L,
        )
        viewModelScope.launch {
            withContext(Dispatchers.IO) {
                runCatching { ReaderCoreHolder.engine().upsertNote(dto) }
            }
            refreshNotes(book.bookId)
            _uiState.update {
                it.copy(
                    hasTextSelection = false,
                    pendingNoteEdit = null,
                    snackbarMessage = if (noteText.isNullOrBlank()) "已添加高亮" else "已保存笔记",
                )
            }
        }
    }

    fun updateExistingNote(note: BookNoteDto, color: String, style: String, noteText: String?) {
        val updated = note.copy(
            noteType = if (noteText.isNullOrBlank()) "highlight" else "note",
            noteText = noteText?.trim()?.ifEmpty { null },
            color = color,
            style = style,
        )
        viewModelScope.launch {
            withContext(Dispatchers.IO) {
                runCatching { ReaderCoreHolder.engine().upsertNote(updated) }
            }
            refreshNotes(note.bookId)
            _uiState.update { it.copy(pendingNoteEdit = null, snackbarMessage = "已更新批注") }
        }
    }

    fun deleteNote(note: BookNoteDto) {
        viewModelScope.launch {
            withContext(Dispatchers.IO) {
                runCatching { ReaderCoreHolder.engine().deleteNote(note.noteId) }
            }
            refreshNotes(note.bookId)
            _uiState.update { it.copy(snackbarMessage = "已删除批注") }
        }
    }

    fun exportNotesMarkdown() {
        val bookId = _uiState.value.book?.bookId ?: return
        viewModelScope.launch {
            val md = withContext(Dispatchers.IO) {
                runCatching { ReaderCoreHolder.engine().exportNotesMarkdown(bookId) }
            }
            md.onSuccess { text -> _uiState.update { it.copy(exportedMarkdown = text) } }
                .onFailure { err -> _uiState.update { it.copy(snackbarMessage = "导出失败: ${err.message}") } }
        }
    }

    fun clearExportedMarkdown() {
        _uiState.update { it.copy(exportedMarkdown = null) }
    }

    private suspend fun refreshNotes(bookId: String) {
        val notes = withContext(Dispatchers.IO) {
            runCatching { ReaderCoreHolder.engine().listNotes(bookId) }.getOrDefault(emptyList())
        }
        _uiState.update { it.copy(notes = notes) }
    }

    fun runSearch(query: String) {
        val bookId = _uiState.value.book?.bookId ?: return
        _uiState.update { it.copy(searchQuery = query, isSearching = true) }
        if (query.trim().isEmpty()) {
            _uiState.update { it.copy(searchResults = emptyList(), isSearching = false) }
            return
        }
        viewModelScope.launch {
            val hits = withContext(Dispatchers.IO) {
                runCatching { ReaderCoreHolder.engine().searchBook(bookId, query) }.getOrDefault(emptyList())
            }
            _uiState.update { it.copy(searchResults = hits, isSearching = false) }
        }
    }

    fun setTxtEncoding(encodingName: String) {
        val bookId = _uiState.value.book?.bookId ?: return
        viewModelScope.launch {
            val res = withContext(Dispatchers.IO) {
                runCatching {
                    val engine = ReaderCoreHolder.engine()
                    val toc = engine.setTxtEncoding(bookId, encodingName)
                    val book = engine.getBook(bookId)
                    toc to book
                }
            }
            res.onSuccess { (toc, book) ->
                _uiState.update {
                    it.copy(
                        toc = toc,
                        book = book ?: it.book,
                        txtEncoding = encodingName,
                        sectionIndex = it.sectionIndex.coerceIn(0, (toc.size - 1).coerceAtLeast(0)),
                        contentRevision = it.contentRevision + 1,
                        snackbarMessage = "已切换编码为 $encodingName",
                    )
                }
            }.onFailure { err ->
                _uiState.update { it.copy(snackbarMessage = "切换编码失败: ${err.message}") }
            }
        }
    }

    fun reindexTxtWithRegex(customRegex: String?) {
        val bookId = _uiState.value.book?.bookId ?: return
        val clean = customRegex?.trim()?.ifEmpty { null }
        viewModelScope.launch {
            val res = withContext(Dispatchers.IO) {
                runCatching {
                    val engine = ReaderCoreHolder.engine()
                    val toc = engine.reindexTxtChapters(bookId, clean)
                    val book = engine.getBook(bookId)
                    toc to book
                }
            }
            res.onSuccess { (toc, book) ->
                _uiState.update {
                    it.copy(
                        toc = toc,
                        book = book ?: it.book,
                        txtCustomRegex = clean,
                        sectionIndex = 0,
                        pendingWebAnchor = "char:0",
                        contentRevision = it.contentRevision + 1,
                        snackbarMessage = "重分章完成，共 ${toc.size} 节",
                    )
                }
            }.onFailure { err ->
                _uiState.update { it.copy(snackbarMessage = "正则无效: ${err.message}") }
            }
        }
    }

    fun importCustomAsset(context: Context, kind: String, uri: Uri) {
        val appContext = context.applicationContext
        viewModelScope.launch {
            val res = withContext(Dispatchers.IO) {
                runCatching {
                    val name = resolveFileName(appContext, uri) ?: "custom.$kind"
                    val tmpDir = File(appContext.cacheDir, "asset_tmp").apply { mkdirs() }
                    val tmpFile = File(tmpDir, "${UUID.randomUUID()}_$name")
                    try {
                        val input = appContext.contentResolver.openInputStream(uri) ?: error("无法读取文件")
                        input.use { src -> tmpFile.outputStream().use { dst -> src.copyTo(dst) } }
                        ReaderCoreHolder.engine().importCustomAsset(kind, tmpFile.absolutePath, name)
                    } finally {
                        tmpFile.delete()
                    }
                }
            }
            res.onSuccess { asset ->
                val list = withContext(Dispatchers.IO) {
                    runCatching { ReaderCoreHolder.engine().listCustomAssets(kind) }.getOrDefault(emptyList())
                }
                _uiState.update {
                    if (kind == "font") {
                        it.copy(
                            customFonts = list,
                            snackbarMessage = "已导入字体「${asset.name}」",
                        )
                    } else {
                        it.copy(
                            customTextures = list,
                            snackbarMessage = "已导入纹理「${asset.name}」",
                        )
                    }
                }
                if (kind == "font") {
                    updateSettings { it.copy(customFontId = asset.assetId) }
                } else {
                    updateSettings { it.copy(backgroundTextureId = asset.assetId) }
                }
            }.onFailure { err ->
                _uiState.update { it.copy(snackbarMessage = "导入失败: ${err.message}") }
            }
        }
    }

    fun deleteCustomAsset(asset: CustomAssetDto) {
        viewModelScope.launch {
            withContext(Dispatchers.IO) {
                runCatching { ReaderCoreHolder.engine().deleteCustomAsset(asset.assetId) }
            }
            val updated = withContext(Dispatchers.IO) {
                runCatching { ReaderCoreHolder.engine().listCustomAssets(asset.kind) }.getOrDefault(emptyList())
            }
            _uiState.update {
                if (asset.kind == "font") {
                    it.copy(customFonts = updated)
                } else {
                    it.copy(customTextures = updated)
                }
            }
            if (_uiState.value.settings.customFontId == asset.assetId) {
                updateSettings { it.copy(customFontId = null) }
            }
            if (_uiState.value.settings.backgroundTextureId == asset.assetId) {
                updateSettings { it.copy(backgroundTextureId = "none") }
            }
        }
    }

    fun extractCurrentPdfPageText() {
        val state = _uiState.value
        val bookId = state.book?.bookId ?: return
        viewModelScope.launch {
            val res = withContext(Dispatchers.IO) {
                runCatching {
                    ReaderCoreHolder.engine().extractPdfPageText(bookId, state.pdfPageIndex.toUInt()).fullText
                }
            }
            res.onSuccess { text ->
                _uiState.update { it.copy(pdfExtractedText = text.ifBlank { "当前页无可提取文本" }) }
            }.onFailure { err ->
                _uiState.update { it.copy(snackbarMessage = "文本提取失败: ${err.message}") }
            }
        }
    }

    fun dismissPdfExtractedText() {
        _uiState.update { it.copy(pdfExtractedText = null) }
    }

    fun toggleHud() {
        _uiState.update { it.copy(showHud = !it.showHud) }
    }

    fun hideHud() {
        _uiState.update { it.copy(showHud = false) }
    }

    fun setShowToc(show: Boolean) {
        _uiState.update { it.copy(showToc = show, showSettings = false, showSearch = false, showNotes = false) }
    }

    fun setShowSettings(show: Boolean) {
        _uiState.update { it.copy(showSettings = show, showToc = false, showSearch = false, showNotes = false) }
    }

    fun setShowSearch(show: Boolean) {
        _uiState.update { it.copy(showSearch = show, showToc = false, showSettings = false, showNotes = false) }
    }

    fun setShowNotes(show: Boolean) {
        _uiState.update { it.copy(showNotes = show, showToc = false, showSettings = false, showSearch = false) }
    }

    fun onSelectionChanged(hasSelection: Boolean) {
        _uiState.update { it.copy(hasTextSelection = hasSelection) }
    }

    fun onHighlightTap(noteId: String) {
        val note = _uiState.value.notes.firstOrNull { it.noteId == noteId } ?: return
        _uiState.update { it.copy(pendingNoteEdit = Triple(null, note, false)) }
    }

    fun openNoteCreator(payload: SelectionPayload) {
        _uiState.update { it.copy(pendingNoteEdit = Triple(payload, null, false)) }
    }

    fun dismissNoteEditor() {
        _uiState.update { it.copy(pendingNoteEdit = null) }
    }

    fun showFootnote(title: String, body: String) {
        _uiState.update { it.copy(footnotePopup = title to body) }
    }

    fun dismissFootnote() {
        _uiState.update { it.copy(footnotePopup = null) }
    }

    fun showFullscreenImage(url: String) {
        _uiState.update { it.copy(fullscreenImageUrl = url) }
    }

    fun dismissFullscreenImage() {
        _uiState.update { it.copy(fullscreenImageUrl = null) }
    }

    fun clearSnackbar() {
        _uiState.update { it.copy(snackbarMessage = null) }
    }

    private fun scheduleProgressSave() {
        saveProgressJob?.cancel()
        saveProgressJob = viewModelScope.launch {
            delay(600)
            persistCurrentProgress()
        }
    }

    fun flushProgress() {
        saveProgressJob?.cancel()
        val state = _uiState.value
        val book = state.book ?: return
        val isPdf = book.format.equals("PDF", ignoreCase = true)
        val secIdx = if (isPdf) 0u else state.sectionIndex.toUInt()
        val loc = state.currentLocator
        val frac = state.overallFraction
        val cur = state.pageCurrent.toUInt()
        val tot = state.pageTotal.toUInt()
        viewModelScope.launch(Dispatchers.IO) {
            runCatching {
                ReaderCoreHolder.engine().saveProgress(book.bookId, secIdx, loc, frac, cur, tot)
            }
        }
    }

    private suspend fun persistCurrentProgress() {
        val state = _uiState.value
        val book = state.book ?: return
        val isPdf = book.format.equals("PDF", ignoreCase = true)
        val secIdx = if (isPdf) 0u else state.sectionIndex.toUInt()
        withContext(Dispatchers.IO) {
            runCatching {
                ReaderCoreHolder.engine().saveProgress(
                    bookId = book.bookId,
                    sectionIndex = secIdx,
                    locator = state.currentLocator,
                    fraction = state.overallFraction,
                    pageCurrent = state.pageCurrent.toUInt(),
                    pageTotal = state.pageTotal.toUInt(),
                )
            }
        }
    }

    private fun resolveFileName(context: Context, uri: Uri): String? {
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) {
                val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0) return c.getString(idx)
            }
        }
        return uri.lastPathSegment
    }
}

private data class LoadedBookPayload(
    val book: BookSummaryDto,
    val toc: List<TocItemDto>,
    val epubSpine: List<String>,
    val notes: List<BookNoteDto>,
    val fonts: List<CustomAssetDto>,
    val textures: List<CustomAssetDto>,
    val txtEncoding: String,
    val txtCustomRegex: String?,
    val hasBookOverride: Boolean,
    val settings: ViewSettingsState,
    val progressSection: Int,
    val progressLocator: String,
    val progressFraction: Double,
    val progressPageCur: Int,
    val progressPageTotal: Int,
)
