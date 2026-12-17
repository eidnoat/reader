package com.eidnoat.reader.ui.reader

import android.app.Application
import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.SystemClock
import android.provider.OpenableColumns
import androidx.annotation.StringRes
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.eidnoat.reader.R
import com.eidnoat.reader.core.AppLocaleManager
import com.eidnoat.reader.core.ReaderCoreHolder
import com.eidnoat.reader.core.SecureCredentialStore
import com.eidnoat.reader.tts.TtsPlayer
import com.eidnoat.reader.ui.library.sanitizeAssetImportName
import com.eidnoat.reader.ui.settings.TranslationHelpers
import com.eidnoat.reader.ui.cloudsync.CloudSyncActions
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.BookNoteDto
import uniffi.reader_ffi.BookSummaryDto
import uniffi.reader_ffi.PdfCropInsetsDto
import uniffi.reader_ffi.ReaderEngine
import uniffi.reader_ffi.SearchHitDto
import uniffi.reader_ffi.TocItemDto
import uniffi.reader_ffi.TranslationHeaderDto
import uniffi.reader_ffi.TranslationSecretsDto
import uniffi.reader_ffi.VocabCollectibleDto
import uniffi.reader_ffi.VocabLexiconDto
import java.io.File
import java.util.UUID
import kotlin.math.roundToInt

data class JumpSnapshot(
    val sectionIndex: Int,
    val pdfPageIndex: Int,
    val locator: String,
    val fraction: Double,
    val label: String,
    val createdAtMs: Long = System.currentTimeMillis(),
)

private const val UNDO_JUMP_MAX_PAGE_TURNS = 3
private const val UNDO_JUMP_TIMEOUT_MS = 120_000L
private const val READER_PREFS_NAME = "reader_prefs"
private const val DEFAULT_HIGHLIGHT_COLOR_KEY = "default_highlight_color"

internal fun shouldScheduleProgressSave(userNavigatedSinceOpen: Boolean): Boolean =
    userNavigatedSinceOpen

internal fun shouldRestoreUserNavigationAfterFlush(
    lastUserNavElapsedMs: Long,
    nowElapsedMs: Long,
    windowMs: Long = 1_500L,
): Boolean {
    if (lastUserNavElapsedMs < 0L) return false
    val elapsed = nowElapsedMs - lastUserNavElapsedMs
    return elapsed in 0L until windowMs
}

/**
 * Serializes per-book SQLite progress writes and lets reopen await any in-flight save
 * so a fast close-and-reopen cannot read stale progress.
 */
internal class BookProgressPersistenceCoordinator(
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
) {
    private data class Entry(
        val id: Long,
        val job: Job,
    )

    private val lock = Any()
    private var nextId: Long = 0L
    private val entries = mutableMapOf<String, Entry>()

    fun enqueueSave(
        bookId: String,
        operation: suspend () -> Unit,
    ): Job = synchronized(lock) {
        val previous = entries[bookId]?.job
        nextId += 1L
        val entryId = nextId
        val job = scope.launch {
            try {
                previous?.join()
            } catch (_: Throwable) {
            }
            try {
                operation()
            } finally {
                synchronized(lock) {
                    if (entries[bookId]?.id == entryId) {
                        entries.remove(bookId)
                    }
                }
            }
        }
        entries[bookId] = Entry(id = entryId, job = job)
        job
    }

    suspend fun awaitPendingSaves(bookId: String) {
        val pending = synchronized(lock) { entries[bookId]?.job }
        pending?.join()
    }

    suspend fun awaitAllPendingSaves() {
        val pending = synchronized(lock) { entries.values.map { it.job } }
        pending.forEach { it.join() }
    }

    companion object {
        val shared = BookProgressPersistenceCoordinator()
    }
}

data class FootnotePopupState(
    val title: String,
    val body: String,
    val anchorX: Float,
    val anchorTopY: Float,
    val anchorBottomY: Float,
)

data class QuickHighlightMenuState(
    val note: BookNoteDto,
    val anchorX: Float,
    val topY: Float,
    val bottomY: Float,
)

data class TranslationCardState(
    val requestId: String,
    val sourceText: String,
    val isPdf: Boolean,
    val targetLang: String,
    val isLoading: Boolean = true,
    val translatedText: String? = null,
    val errorMessage: String? = null,
    val anchorX: Float = 0.5f,
    val anchorTopY: Float = 0.45f,
    val anchorBottomY: Float = 0.55f,
)

data class ReaderUiState(
    val book: BookSummaryDto? = null,
    val toc: List<TocItemDto> = emptyList(),
    val epubSpine: List<String> = emptyList(),
    val sectionWeights: List<Long> = emptyList(),
    val observedSectionPages: Map<Int, Int> = emptyMap(),
    val exactSectionPages: List<Int>? = null,
    val exactPaginationLayoutKey: String? = null,
    val isExactPaginationReady: Boolean = false,
    val notes: List<BookNoteDto> = emptyList(),
    val txtEncoding: String = "UTF-8",
    val txtCustomRegex: String? = null,
    val isTablet: Boolean = false,
    val settings: ViewSettingsState = ViewSettingsState(),
    val hasBookOverride: Boolean = false,
    val sectionIndex: Int = 0,
    val chapterPageCurrent: Int = 1,
    val chapterPageTotal: Int = 1,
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
    val pdfCropPaginated: PdfCropInsets = PdfCropInsets.Zero,
    val pdfCropScrolled: PdfCropInsets = PdfCropInsets.Zero,
    val showPdfCropEditor: Boolean = false,
    val contentRevision: Int = 0,
    val openReadySeq: Int = 0,
    val isLoading: Boolean = true,
    val errorMessage: String? = null,
    val showHud: Boolean = false,
    val showToc: Boolean = false,
    val showSettings: Boolean = false,
    val showSearch: Boolean = false,
    val showNotes: Boolean = false,
    val undoSnapshot: JumpSnapshot? = null,
    val hasTextSelection: Boolean = false,
    val showSelectionMenu: Boolean = false,
    val selectionAnchorX: Float = 0.5f,
    val selectionTopY: Float = 0.0f,
    val selectionBottomY: Float = 0.0f,
    val defaultHighlightColor: String = "yellow",
    val quickHighlightMenu: QuickHighlightMenuState? = null,
    val pendingNoteEdit: Triple<SelectionPayload?, BookNoteDto?, Boolean>? = null,
    val footnotePopup: FootnotePopupState? = null,
    val translationAvailable: Boolean = false,
    val isOffline: Boolean = false,
    val translationCard: TranslationCardState? = null,
    /** Marker lexicon as JSON, forwarded to the WebView/PDF renderer. */
    val vocabLexiconJson: String = "[]",
    /** Selection resolved to a collectible word, shown in the selection menu. */
    val vocabCollectible: VocabCollectibleDto? = null,
    /** Lemma whose detail sheet is open, if any. */
    val vocabDetailLemma: String? = null,
    /** Context payload when opened by tapping a marked word in the reader. */
    val vocabTapSource: SelectionPayload? = null,
    val fullscreenImageUrl: String? = null,
    val searchQuery: String = "",
    val searchResults: List<SearchHitDto> = emptyList(),
    val isSearching: Boolean = false,
    val snackbarMessage: String? = null,
)

class ReaderViewModel(app: Application) : AndroidViewModel(app) {
    private val readerPrefs = app.getSharedPreferences(READER_PREFS_NAME, Context.MODE_PRIVATE)
    private val _uiState = MutableStateFlow(
        ReaderUiState(defaultHighlightColor = loadDefaultHighlightColor(readerPrefs)),
    )
    val uiState: StateFlow<ReaderUiState> = _uiState.asStateFlow()

    private var quickHighlightDbJob: Job? = null

    private var initializedBookId: String? = null
    private var saveProgressJob: Job? = null
    private var periodicProgressSyncJob: Job? = null
    private var lastProgressCloudSyncElapsedMs: Long = -1L
    private var secondaryLoadJob: Job? = null
    private var deferredSyncFallbackJob: Job? = null
    private var bookStateSyncJob: Job? = null
    private var openSessionToken: Int = 0
    private var isInitialBookSyncInFlight: Boolean = false
    private var userNavigatedSinceOpen: Boolean = false
    private var lastUserNavElapsedMs: Long = -1L
    private var lastFlushedSection: Int? = null
    private var lastFlushedLocator: String? = null
    private var lastBookStateSyncElapsedMs: Long = -1L
    private var chineseConversionEditSeq: Int = 0
    private var pdfCropEditSeq: Int = 0
    private var notesEditSeq: Int = 0
    private var searchJob: Job? = null
    private var undoExpiryJob: Job? = null
    private var undoAwaitingLanding: Boolean = false
    private var undoLastTrackedPageKey: String? = null
    private var undoPageTurnsSinceJump: Int = 0
    private var translationRequestCounter: Long = 0L
    private var activeTranslationRequestId: String? = null
    private var translationJob: Job? = null
    private val flushScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val connectivityManager =
        app.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            _uiState.update { it.copy(isOffline = false) }
        }

        override fun onLost(network: Network) {
            _uiState.update { it.copy(isOffline = !isNetworkConnected()) }
        }
    }

    init {
        _uiState.update { it.copy(isOffline = !isNetworkConnected()) }
        runCatching { connectivityManager?.registerDefaultNetworkCallback(networkCallback) }
    }

    private fun isNetworkConnected(): Boolean {
        val cm = connectivityManager ?: return true
        val net = cm.activeNetwork ?: return false
        val caps = cm.getNetworkCapabilities(net) ?: return false
        return caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
    }

    override fun onCleared() {
        super.onCleared()
        runCatching { connectivityManager?.unregisterNetworkCallback(networkCallback) }
        dismissTranslationCard()
    }

    private data class DeferredBookSyncParams(
        val bookId: String,
        val isPdf: Boolean,
        val initialSection: Int,
        val initialLocator: String,
        val initialPdfPage: Int,
        val sessionToken: Int,
    )
    private var pendingDeferredSync: DeferredBookSyncParams? = null

    private fun str(@StringRes id: Int, vararg args: Any): String =
        AppLocaleManager.localizedContext(getApplication()).getString(id, *args)

    private fun PdfCropInsets.toDto(): PdfCropInsetsDto {
        fun round4(v: Float): Double = (v.toDouble() * 10_000.0).roundToInt() / 10_000.0
        val c = clamped()
        return PdfCropInsetsDto(
            top = round4(c.top),
            bottom = round4(c.bottom),
            left = round4(c.left),
            right = round4(c.right),
        )
    }

    private fun PdfCropInsetsDto.toLocal(): PdfCropInsets =
        PdfCropInsets(
            top = top.toFloat(),
            bottom = bottom.toFloat(),
            left = left.toFloat(),
            right = right.toFloat(),
        ).clamped()

    private fun loadBookPdfCrop(engine: ReaderEngine, bookId: String, isScrolled: Boolean): PdfCropInsets {
        val stored = runCatching { engine.getBookPdfCrop(bookId, isScrolled) }.getOrNull()
        if (stored != null) {
            return stored.toLocal()
        }
        val legacy = PdfCropStore.load(getApplication(), bookId, isScrolled)
        if (!legacy.isEmpty) {
            runCatching { engine.migrateBookPdfCrop(bookId, isScrolled, legacy.toDto()) }
        }
        return legacy
    }

    fun openBook(
        book: BookSummaryDto,
        isTablet: Boolean,
        activeTtsSection: Int? = null,
        initialSettings: ViewSettingsState? = null,
        /// Jump here once the book finishes opening (used by vocabulary sources).
        jumpToSectionIndex: Int? = null,
        jumpLocator: String? = null,
    ) {
        // Always start reading cleanly without lingering HUD bars or popups from the previous session.
        _uiState.update {
            it.copy(
                errorMessage = null,
                showHud = false,
                showSettings = false,
                showToc = false,
                showSearch = false,
                showNotes = false,
                showPdfCropEditor = false,
                hasTextSelection = false,
                showSelectionMenu = false,
                pendingNoteEdit = null,
                footnotePopup = null,
                translationCard = null,
                fullscreenImageUrl = null,
                undoSnapshot = null,
            )
        }
        val liveTts = TtsPlayer.state.value
        val resolvedTtsSec = activeTtsSection
            ?: if (liveTts.active && liveTts.bookId == book.bookId) liveTts.section else null
        openSessionToken += 1
        val sessionToken = openSessionToken
        secondaryLoadJob?.cancel()
        secondaryLoadJob = null
        deferredSyncFallbackJob?.cancel()
        deferredSyncFallbackJob = null
        pendingDeferredSync = null
        bookStateSyncJob?.cancel()
        bookStateSyncJob = null
        isInitialBookSyncInFlight = false
        userNavigatedSinceOpen = false
        dismissTranslationCard()
        refreshTranslationAvailability()
        lastUserNavElapsedMs = -1L
        lastFlushedSection = null
        lastFlushedLocator = null
        if (initializedBookId == book.bookId) {
            viewModelScope.launch {
                BookProgressPersistenceCoordinator.shared.awaitPendingSaves(book.bookId)
                if (openSessionToken != sessionToken) return@launch
                val prevConv = _uiState.value.settings.chineseConversion
                val refreshed = withContext(Dispatchers.IO) {
                    runCatching {
                        val engine = ReaderCoreHolder.engine()
                        val hasOverride = engine.hasBookViewSettings(book.bookId)
                        val settings = ViewSettingsState.fromJson(engine.getViewSettingsJson(isTablet, book.bookId))
                        val progress = runCatching { engine.getProgress(book.bookId) }.getOrNull()
                        val notes = runCatching { engine.listNotes(book.bookId) }.getOrDefault(emptyList())
                        val isPdf = book.format.equals("PDF", ignoreCase = true)
                        val cropPaginated = if (isPdf) loadBookPdfCrop(engine, book.bookId, isScrolled = false) else PdfCropInsets.Zero
                        val cropScrolled = if (isPdf) loadBookPdfCrop(engine, book.bookId, isScrolled = true) else PdfCropInsets.Zero
                        ReopenBookPayload(
                            hasOverride = hasOverride,
                            settings = settings,
                            progress = progress,
                            notes = notes,
                            pdfCropPaginated = cropPaginated,
                            pdfCropScrolled = cropScrolled,
                        )
                    }
                }
                refreshed.onSuccess { p ->
                    if (openSessionToken != sessionToken) return@onSuccess
                    val isPdf = book.format.equals("PDF", ignoreCase = true)
                    val secTotal = sectionCountFor(book, _uiState.value.epubSpine, _uiState.value.toc)
                    val progress = p.progress
                    val nextSec = when {
                        isPdf -> 0
                        resolvedTtsSec != null -> resolvedTtsSec
                        progress != null -> progress.sectionIndex.toInt().coerceIn(0, (secTotal - 1).coerceAtLeast(0))
                        else -> 0
                    }
                    val anchor = when {
                        isPdf -> null
                        resolvedTtsSec != null -> "char:0"
                        progress != null -> progress.locator.ifBlank { "char:0" }
                        else -> "char:0"
                    }
                    val pdfTot = _uiState.value.pdfPageCount.coerceAtLeast(1)
                    val nextPdfPage = if (isPdf) {
                        (resolvedTtsSec ?: progress?.locator?.removePrefix("page:")?.toIntOrNull() ?: 0)
                            .coerceIn(0, (pdfTot - 1).coerceAtLeast(0))
                    } else {
                        0
                    }
                    val currentExact = if (!isPdf && _uiState.value.settings == p.settings) {
                        _uiState.value.exactSectionPages
                    } else {
                        null
                    }
                    val reopenEst = if (!isPdf && _uiState.value.sectionWeights.isNotEmpty()) {
                        estimateWholeBookPagination(
                            sectionWeights = _uiState.value.sectionWeights,
                            observedSectionPages = emptyMap(),
                            currentSection = nextSec,
                            chapterPageCurrent = 1,
                            chapterPageTotal = 1,
                            exactSectionPages = currentExact,
                        )
                    } else {
                        null
                    }
                    _uiState.update {
                        it.copy(
                            isTablet = isTablet,
                            hasBookOverride = p.hasOverride,
                            settings = p.settings,
                            notes = p.notes,
                            sectionIndex = nextSec,
                            pdfPageIndex = nextPdfPage,
                            pdfCropPaginated = p.pdfCropPaginated,
                            pdfCropScrolled = p.pdfCropScrolled,
                            chapterPageCurrent = if (progress == null) 1 else it.chapterPageCurrent,
                            chapterPageTotal = if (progress == null) 1 else it.chapterPageTotal,
                            pageCurrent = if (isPdf) {
                                nextPdfPage + 1
                            } else if (currentExact != null && reopenEst != null) {
                                reopenEst.pageCurrent
                            } else {
                                1
                            },
                            pageTotal = if (isPdf) {
                                pdfTot
                            } else if (currentExact != null && reopenEst != null) {
                                reopenEst.pageTotal
                            } else {
                                0
                            },
                            overallFraction = progress?.fraction ?: reopenEst?.overallFraction ?: 0.0,
                            currentLocator = anchor ?: "page:$nextPdfPage",
                            pendingWebAnchor = anchor,
                            observedSectionPages = if (progress == null || it.settings != p.settings) emptyMap() else it.observedSectionPages,
                            exactSectionPages = if (isPdf) null else currentExact,
                            isExactPaginationReady = isPdf || secTotal <= 1 || currentExact != null,
                            undoSnapshot = if (progress == null) null else it.undoSnapshot,
                            openReadySeq = it.openReadySeq + 1,
                        )
                    }
                    if (!isPdf && p.settings.chineseConversion != prevConv) {
                        refreshTocForChineseConversion(book.bookId, p.settings.chineseConversion)
                    }
                    scheduleDeferredOpenBookStateSync(
                        bookId = book.bookId,
                        isPdf = isPdf,
                        initialSection = nextSec,
                        initialLocator = anchor ?: "page:$nextPdfPage",
                        initialPdfPage = nextPdfPage,
                        sessionToken = sessionToken,
                    )
                }.onFailure {
                    if (openSessionToken != sessionToken) return@onFailure
                    _uiState.update { it.copy(openReadySeq = it.openReadySeq + 1) }
                }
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
                hasTextSelection = false,
                showSelectionMenu = false,
            )
        }

        val isEpub = book.format.equals("EPUB", ignoreCase = true)
        val isTxt = book.format.equals("TXT", ignoreCase = true)
        val isPdf = book.format.equals("PDF", ignoreCase = true)
        val needCriticalToc = isTxt && ((book.pageCount?.toInt() ?: 0) <= 0)

        viewModelScope.launch {
            BookProgressPersistenceCoordinator.shared.awaitPendingSaves(book.bookId)
            if (openSessionToken != sessionToken) return@launch
            val critical = withContext(Dispatchers.IO) {
                runCatching {
                    coroutineScope {
                        val engine = ReaderCoreHolder.engine()
                        val parsedSettings = initialSettings
                            ?: ViewSettingsState.fromJson(engine.getViewSettingsJson(isTablet, book.bookId))

                        val progressDeferred = async { runCatching { engine.getProgress(book.bookId) }.getOrNull() }
                        val spineDeferred = async {
                            if (isEpub) runCatching { engine.getEpubSpine(book.bookId) }.getOrDefault(emptyList())
                            else emptyList()
                        }
                        val criticalTocDeferred = async {
                            if (needCriticalToc) {
                                runCatching {
                                    engine.getBookTocWithConv(book.bookId, parsedSettings.chineseConversion)
                                }.getOrDefault(emptyList())
                            } else {
                                emptyList()
                            }
                        }

                        val cropPaginated = if (isPdf) loadBookPdfCrop(engine, book.bookId, isScrolled = false) else PdfCropInsets.Zero
                        val cropScrolled = if (isPdf) loadBookPdfCrop(engine, book.bookId, isScrolled = true) else PdfCropInsets.Zero
                        val progress = progressDeferred.await()
                        val spine = spineDeferred.await()
                        val criticalToc = criticalTocDeferred.await()

                        CriticalOpenPayload(
                            settings = parsedSettings,
                            epubSpine = spine,
                            criticalToc = criticalToc,
                            pdfCropPaginated = cropPaginated,
                            pdfCropScrolled = cropScrolled,
                            progressSection = progress?.sectionIndex?.toInt() ?: 0,
                            progressLocator = progress?.locator ?: "char:0",
                            progressFraction = progress?.fraction ?: book.progressFraction,
                            progressPageCur = progress?.pageCurrent?.toInt() ?: 1,
                            progressPageTotal = progress?.pageTotal?.toInt() ?: (book.pageCount?.toInt() ?: 1),
                        )
                    }
                }
            }

            critical
                .onSuccess { p ->
                    if (openSessionToken != sessionToken) return@onSuccess
                    val totalSections = sectionCountFor(book, p.epubSpine, p.criticalToc)
                    val latestTts = TtsPlayer.state.value
                    val liveTtsSec = activeTtsSection
                        ?: if (latestTts.active && latestTts.bookId == book.bookId) latestTts.section else null
                    val clampedSec = if (isPdf) {
                        0
                    } else {
                        (liveTtsSec ?: p.progressSection).coerceIn(0, (totalSections - 1).coerceAtLeast(0))
                    }
                    val pdfTotal = (book.pageCount?.toInt() ?: p.progressPageTotal).coerceAtLeast(1)
                    val pdfPage = if (isPdf) {
                        val parsed = liveTtsSec ?: (
                            p.progressLocator.removePrefix("page:").toIntOrNull()
                                ?: (p.progressPageCur - 1)
                            )
                        parsed.coerceIn(0, (pdfTotal - 1).coerceAtLeast(0))
                    } else {
                        0
                    }
                    val initialPageCur = if (isPdf) pdfPage + 1 else 1
                    val initialPageTot = if (isPdf) pdfTotal else 0
                    val initialFraction = when {
                        isPdf -> if (pdfTotal <= 1) 0.0 else pdfPage.toDouble() / (pdfTotal - 1).toDouble()
                        p.progressFraction > 0.0 -> p.progressFraction
                        else -> if (totalSections <= 1) 0.0 else clampedSec.toDouble() / totalSections.toDouble()
                    }.coerceIn(0.0, 1.0)
                    val initialLocator = if (liveTtsSec != null) "char:0" else p.progressLocator

                    _uiState.update {
                        it.copy(
                            book = book,
                            toc = p.criticalToc,
                            epubSpine = p.epubSpine,
                            sectionWeights = emptyList(),
                            observedSectionPages = emptyMap(),
                            exactSectionPages = null,
                            exactPaginationLayoutKey = null,
                            isExactPaginationReady = isPdf || totalSections <= 1,
                            notes = emptyList(),
                            txtEncoding = "UTF-8",
                            txtCustomRegex = null,
                            hasBookOverride = false,
                            settings = p.settings,
                            pdfPageCount = pdfTotal,
                            pdfCropPaginated = p.pdfCropPaginated,
                            pdfCropScrolled = p.pdfCropScrolled,
                            pageCurrent = initialPageCur,
                            pageTotal = initialPageTot,
                            overallFraction = initialFraction,
                            // A requested jump overrides the saved progress so
                            // opening a vocabulary source lands on the right page.
                            sectionIndex = jumpToSectionIndex ?: clampedSec,
                            pdfPageIndex = jumpToSectionIndex ?: pdfPage,
                            currentLocator = jumpLocator ?: initialLocator,
                            pendingWebAnchor = when {
                                jumpLocator != null && !isPdf -> jumpLocator
                                isPdf || liveTtsSec != null -> null
                                else -> initialLocator
                            },
                            openReadySeq = it.openReadySeq + 1,
                            isLoading = false,
                        )
                    }
                    scheduleDeferredOpenBookStateSync(
                        bookId = book.bookId,
                        isPdf = isPdf,
                        initialSection = clampedSec,
                        initialLocator = initialLocator,
                        initialPdfPage = pdfPage,
                        sessionToken = sessionToken,
                    )

                    val capturedConv = p.settings.chineseConversion
                    val capturedNotesSeq = notesEditSeq
                    secondaryLoadJob = viewModelScope.launch {
                        val secondary = withContext(Dispatchers.IO) {
                            runCatching {
                                coroutineScope {
                                    val engine = ReaderCoreHolder.engine()
                                    val freshBookD = async { runCatching { engine.getBook(book.bookId) }.getOrNull() }
                                    val hasOverrideD = async { runCatching { engine.hasBookViewSettings(book.bookId) }.getOrDefault(false) }
                                    val tocD = async {
                                        if (needCriticalToc) null
                                        else runCatching { engine.getBookTocWithConv(book.bookId, capturedConv) }.getOrDefault(emptyList())
                                    }
                                    val weightsD = async {
                                        if (isPdf) emptyList()
                                        else runCatching {
                                            engine.getBookSectionWeights(book.bookId).map { it.toLong().coerceAtLeast(1L) }
                                        }.getOrDefault(emptyList())
                                    }
                                    val notesD = async { runCatching { engine.listNotes(book.bookId) }.getOrDefault(emptyList()) }
                                    val txtMetaD = async {
                                        if (isTxt) runCatching { engine.getTxtMeta(book.bookId) }.getOrNull()
                                        else null
                                    }
                                    val txtMeta = txtMetaD.await()
                                    SecondaryOpenPayload(
                                        freshBook = freshBookD.await(),
                                        hasBookOverride = hasOverrideD.await(),
                                        toc = tocD.await(),
                                        sectionWeights = weightsD.await(),
                                        notes = notesD.await(),
                                        txtEncoding = txtMeta?.encoding,
                                        txtCustomRegex = txtMeta?.customRegex,
                                    )
                                }
                            }
                        }.getOrNull() ?: return@launch

                        if (openSessionToken != sessionToken || _uiState.value.book?.bookId != book.bookId) {
                            return@launch
                        }
                        _uiState.update { state ->
                            val nextBook = secondary.freshBook ?: state.book
                            val nextPdfTotal = if (isPdf) {
                                (nextBook?.pageCount?.toInt() ?: state.pdfPageCount).coerceAtLeast(1)
                            } else {
                                state.pdfPageCount
                            }
                            val nextToc = if (!needCriticalToc && secondary.toc != null && state.settings.chineseConversion == capturedConv) {
                                secondary.toc
                            } else {
                                state.toc
                            }
                            val nextNotes = if (notesEditSeq == capturedNotesSeq) secondary.notes else state.notes
                            val nextFraction = if (!isPdf && state.exactSectionPages == null && secondary.sectionWeights.size > 1 && userNavigatedSinceOpen) {
                                estimateWholeBookPagination(
                                    sectionWeights = secondary.sectionWeights,
                                    observedSectionPages = state.observedSectionPages,
                                    currentSection = state.sectionIndex,
                                    chapterPageCurrent = state.chapterPageCurrent,
                                    chapterPageTotal = state.chapterPageTotal,
                                ).overallFraction
                            } else {
                                state.overallFraction
                            }
                            state.copy(
                                book = nextBook,
                                pdfPageCount = nextPdfTotal,
                                pageTotal = if (isPdf) nextPdfTotal else state.pageTotal,
                                hasBookOverride = secondary.hasBookOverride,
                                toc = nextToc,
                                sectionWeights = secondary.sectionWeights,
                                notes = nextNotes,
                                txtEncoding = secondary.txtEncoding ?: state.txtEncoding,
                                txtCustomRegex = secondary.txtCustomRegex ?: state.txtCustomRegex,
                                overallFraction = nextFraction,
                            )
                        }
                    }
                }
                .onFailure { err ->
                    if (openSessionToken != sessionToken) return@onFailure
                    _uiState.update {
                        it.copy(
                            isLoading = false,
                            errorMessage = err.message ?: str(R.string.reader_unable_to_open),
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

    private fun estimateSectionFraction(sectionIndex: Int, totalSections: Int): Double =
        if (totalSections <= 1) 0.0 else (sectionIndex.toDouble() / totalSections.toDouble()).coerceIn(0.0, 1.0)

    private fun reloadEffectiveSettings(bookId: String, isTablet: Boolean) {
        val prevConv = _uiState.value.settings.chineseConversion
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
                    it.copy(
                        isTablet = isTablet,
                        hasBookOverride = hasOverride,
                        settings = settings,
                        observedSectionPages = emptyMap(),
                    )
                }
                if (settings.chineseConversion != prevConv) {
                    refreshTocForChineseConversion(bookId, settings.chineseConversion)
                }
            }
        }
    }

    fun buildBridgeConfigJson(
        layoutClass: com.eidnoat.reader.ui.adaptive.DeviceLayoutClass,
        isLandscape: Boolean,
        hingeGapDp: Int,
        isSystemDark: Boolean = false,
    ): String {
        val state = _uiState.value
        val s = state.settings
        val palette = resolveReaderPalette(s, isSystemDark = isSystemDark)
        val isTxt = state.book?.format.equals("TXT", ignoreCase = true)
        val effCols = resolveEffectiveColumnCount(s, layoutClass, isLandscape, hingeGapDp)
        val totalSections = state.book?.let { sectionCountFor(it, state.epubSpine, state.toc) } ?: 1
        return org.json.JSONObject().apply {
            put("isTxt", isTxt)
            put("hasPrevChapter", state.sectionIndex > 0)
            put("hasNextChapter", state.sectionIndex + 1 < totalSections)
            put("bgHex", palette.bgHex)
            put("fgHex", palette.fgHex)
            put("accentHex", palette.accentHex)
            put("isDark", palette.isDark)
            put("fontFamily", s.fontFamily)
            put("customFontId", "")
            put("customFontFamily", "")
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
            put("backgroundTextureId", "none")
            put("backgroundTextureOpacity", 0.0)
            put("marginTopDp", s.marginTopDp)
            put("marginBottomDp", s.marginBottomDp)
            put("marginLeftDp", s.marginLeftDp)
            put("marginRightDp", s.marginRightDp)
            put("readingFlow", s.readingFlow)
            put("pageTurnAnimation", "push")
            put("nativeChapterPager", true)
            put("nativeFirstPaint", true)
            put("scrollNextHint", str(R.string.reader_scroll_next_chapter_hint))
            put("scrollPrevHint", str(R.string.reader_scroll_prev_chapter_hint))
            put("effectiveColumns", effCols)
            put("columnGapDp", 32)
            put("writingMode", "horizontal-tb")
            put("hingeGapDp", hingeGapDp)
        }.toString()
    }

    /** Per-book edits inside the reader always detach into `book:<bookId>` and never touch global defaults,
     * except per-book `chineseConversion`, which is stored & synced per book independently of layout. */
    fun updateSettings(transform: (ViewSettingsState) -> ViewSettingsState) {
        val state = _uiState.value
        val prevSettings = state.settings
        val prevConv = prevSettings.chineseConversion
        val updated = transform(prevSettings)
        val bookId = state.book?.bookId ?: return
        val convChanged = updated.chineseConversion != prevConv
        val layoutChanged = updated.copy(chineseConversion = prevConv) != prevSettings
        if (convChanged) {
            chineseConversionEditSeq += 1
        }
        _uiState.update {
            it.copy(
                settings = updated,
                hasBookOverride = if (layoutChanged) true else it.hasBookOverride,
                observedSectionPages = emptyMap(),
                pendingWebAnchor = if (convChanged) it.currentLocator.ifBlank { "char:0" } else it.pendingWebAnchor,
            )
        }
        val appCtx = getApplication<Application>()
        flushScope.launch {
            if (layoutChanged) {
                runCatching {
                    ReaderCoreHolder.engine().saveViewSettingsJson("book:$bookId", updated.toJson())
                }
            }
            if (convChanged) {
                runCatching {
                    ReaderCoreHolder.engine().setBookChineseConversion(bookId, updated.chineseConversion)
                }
                CloudSyncActions.triggerDebouncedBookStateSync(appCtx, bookId)
            }
        }
        if (convChanged) {
            refreshTocForChineseConversion(bookId, updated.chineseConversion)
        }
    }

    private fun refreshTocForChineseConversion(bookId: String, chineseMode: String) {
        if (_uiState.value.book?.format.equals("PDF", ignoreCase = true)) return
        viewModelScope.launch {
            val updated = withContext(Dispatchers.IO) {
                runCatching { ReaderCoreHolder.engine().getBookTocWithConv(bookId, chineseMode) }.getOrNull()
            } ?: return@launch
            _uiState.update {
                if (it.book?.bookId == bookId && it.settings.chineseConversion == chineseMode) {
                    it.copy(toc = updated)
                } else {
                    it
                }
            }
        }
    }

    fun resetToGlobalDefaults() {
        val state = _uiState.value
        val bookId = state.book?.bookId ?: return
        viewModelScope.launch {
            withContext(Dispatchers.IO) {
                runCatching { ReaderCoreHolder.engine().clearBookViewSettings(bookId) }
            }
            reloadEffectiveSettings(bookId, state.isTablet)
            _uiState.update { it.copy(snackbarMessage = str(R.string.reader_reset_to_defaults_done)) }
        }
    }

    fun onExactPaginationPending(layoutKey: String) {
        _uiState.update { state ->
            val isPdf = state.book?.format.equals("PDF", ignoreCase = true)
            val secTotal = state.book?.let { sectionCountFor(it, state.epubSpine, state.toc) } ?: 1
            if (isPdf || secTotal <= 1) {
                state
            } else {
                state.copy(
                    exactSectionPages = null,
                    exactPaginationLayoutKey = layoutKey,
                    isExactPaginationReady = false,
                )
            }
        }
    }

    fun onExactPaginationReady(layoutKey: String, pages: List<Int>) {
        val state = _uiState.value
        val book = state.book ?: return
        if (book.format.equals("PDF", ignoreCase = true) || pages.isEmpty()) return
        val secTotal = sectionCountFor(book, state.epubSpine, state.toc)
        if (pages.size != secTotal) return
        val clampedSec = state.sectionIndex.coerceIn(0, pages.lastIndex)
        val est = estimateWholeBookPagination(
            sectionWeights = state.sectionWeights,
            observedSectionPages = state.observedSectionPages,
            currentSection = clampedSec,
            chapterPageCurrent = state.chapterPageCurrent,
            chapterPageTotal = state.chapterPageTotal,
            exactSectionPages = pages,
        )
        _uiState.update {
            it.copy(
                exactSectionPages = pages,
                exactPaginationLayoutKey = layoutKey,
                isExactPaginationReady = true,
                pageCurrent = est.pageCurrent,
                pageTotal = est.pageTotal,
                overallFraction = est.overallFraction,
            )
        }
        scheduleProgressSave()
    }

    fun onWebPositionChanged(pageCur: Int, pageTot: Int, chapterFraction: Double, locator: String) {
        val state = _uiState.value
        val book = state.book ?: return
        val safeChapTotal = pageTot.coerceAtLeast(1)
        val safeChapCur = pageCur.coerceIn(1, safeChapTotal)
        val updatedObserved = state.observedSectionPages + (state.sectionIndex to safeChapTotal)
        val secTotal = sectionCountFor(book, state.epubSpine, state.toc)
        val isSingleSection = secTotal <= 1
        val reconciledExact = reconcileExactSectionPages(
            bookId = book.bookId,
            layoutKey = state.exactPaginationLayoutKey,
            existing = state.exactSectionPages,
            sectionIndex = state.sectionIndex,
            observedSectionTotal = safeChapTotal,
            expectedSections = secTotal,
        )
        val hasExact = isSingleSection || reconciledExact != null
        val est = estimateWholeBookPagination(
            sectionWeights = state.sectionWeights,
            observedSectionPages = updatedObserved,
            currentSection = state.sectionIndex,
            chapterPageCurrent = safeChapCur,
            chapterPageTotal = safeChapTotal,
            exactSectionPages = reconciledExact,
        )
        val preserveExistingFraction = !hasExact && state.sectionWeights.isEmpty() && secTotal > 1
        _uiState.update {
            it.copy(
                observedSectionPages = updatedObserved,
                exactSectionPages = reconciledExact,
                isExactPaginationReady = hasExact,
                chapterPageCurrent = safeChapCur,
                chapterPageTotal = safeChapTotal,
                pageCurrent = if (hasExact) est.pageCurrent else it.pageCurrent,
                pageTotal = if (hasExact) est.pageTotal else it.pageTotal,
                overallFraction = if (preserveExistingFraction) it.overallFraction else est.overallFraction,
                currentLocator = locator,
            )
        }
        if (!userNavigatedSinceOpen &&
            shouldRestoreUserNavigationAfterFlush(
                lastUserNavElapsedMs = lastUserNavElapsedMs,
                nowElapsedMs = SystemClock.elapsedRealtime(),
            ) &&
            (lastFlushedSection != state.sectionIndex || lastFlushedLocator != locator)
        ) {
            userNavigatedSinceOpen = true
        }
        recordPageTurnForUndo("web:${state.sectionIndex}:$safeChapCur")
        scheduleProgressSave()
    }

    fun onSeamlessChapterTransition(
        newSectionIndex: Int,
        pageCur: Int,
        pageTot: Int,
        chapterFraction: Double,
        locator: String,
    ) {
        val state = _uiState.value
        val book = state.book ?: return
        recordUserNavigation()
        val secTotal = sectionCountFor(book, state.epubSpine, state.toc)
        val clampedSec = newSectionIndex.coerceIn(0, (secTotal - 1).coerceAtLeast(0))
        val safeChapTotal = pageTot.coerceAtLeast(1)
        val safeChapCur = pageCur.coerceIn(1, safeChapTotal)
        val updatedObserved = state.observedSectionPages + (clampedSec to safeChapTotal)
        val isSingleSection = secTotal <= 1
        val reconciledExact = reconcileExactSectionPages(
            bookId = book.bookId,
            layoutKey = state.exactPaginationLayoutKey,
            existing = state.exactSectionPages,
            sectionIndex = clampedSec,
            observedSectionTotal = safeChapTotal,
            expectedSections = secTotal,
        )
        val hasExact = isSingleSection || reconciledExact != null
        val est = estimateWholeBookPagination(
            sectionWeights = state.sectionWeights,
            observedSectionPages = updatedObserved,
            currentSection = clampedSec,
            chapterPageCurrent = safeChapCur,
            chapterPageTotal = safeChapTotal,
            exactSectionPages = reconciledExact,
        )
        _uiState.update {
            it.copy(
                sectionIndex = clampedSec,
                observedSectionPages = updatedObserved,
                exactSectionPages = reconciledExact,
                isExactPaginationReady = hasExact,
                chapterPageCurrent = safeChapCur,
                chapterPageTotal = safeChapTotal,
                pageCurrent = if (hasExact) est.pageCurrent else it.pageCurrent,
                pageTotal = if (hasExact) est.pageTotal else it.pageTotal,
                overallFraction = est.overallFraction,
                currentLocator = locator.ifBlank { "char:0" },
                pendingWebAnchor = null,
                pendingSearchQuery = null,
                hasTextSelection = false,
                showSelectionMenu = false,
                quickHighlightMenu = null,
                footnotePopup = null,
            )
        }
        recordPageTurnForUndo("web:$clampedSec:$safeChapCur")
        scheduleProgressSave()
    }

    private fun reconcileExactSectionPages(
        bookId: String,
        layoutKey: String?,
        existing: List<Int>?,
        sectionIndex: Int,
        observedSectionTotal: Int,
        expectedSections: Int,
    ): List<Int>? {
        if (existing == null || existing.size != expectedSections) return null
        if (sectionIndex !in existing.indices) return existing
        if (existing[sectionIndex] == observedSectionTotal) return existing
        val updated = existing.toMutableList()
        updated[sectionIndex] = observedSectionTotal.coerceAtLeast(1)
        if (!layoutKey.isNullOrBlank()) {
            PaginationCacheStore.save(getApplication(), bookId, layoutKey, updated)
        }
        return updated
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
        recordUserNavigation()
        val secTotal = sectionCountFor(book, state.epubSpine, state.toc)
        val nextSec = state.sectionIndex + dir
        if (nextSec < 0) {
            _uiState.update { it.copy(snackbarMessage = str(R.string.reader_first_chapter)) }
            return
        }
        if (nextSec >= secTotal) {
            _uiState.update { it.copy(snackbarMessage = str(R.string.reader_last_chapter)) }
            return
        }
        val exactForNext = state.exactSectionPages?.getOrNull(nextSec)
        val estPagesForNext = exactForNext ?: state.observedSectionPages[nextSec] ?: 1
        val estPageInNext = if (dir < 0) estPagesForNext else 1
        val est = estimateWholeBookPagination(
            sectionWeights = state.sectionWeights,
            observedSectionPages = state.observedSectionPages,
            currentSection = nextSec,
            chapterPageCurrent = if (dir < 0) estPageInNext else 1,
            chapterPageTotal = estPagesForNext,
            exactSectionPages = state.exactSectionPages,
        )
        val hasExact = secTotal <= 1 || state.exactSectionPages != null
        _uiState.update {
            it.copy(
                sectionIndex = nextSec,
                pendingWebAnchor = if (dir < 0) "__LAST__" else "char:0",
                chapterPageCurrent = estPageInNext,
                chapterPageTotal = estPagesForNext,
                pageCurrent = if (hasExact) est.pageCurrent else it.pageCurrent,
                pageTotal = if (hasExact) est.pageTotal else it.pageTotal,
                overallFraction = est.overallFraction,
                hasTextSelection = false,
                showSelectionMenu = false,
                quickHighlightMenu = null,
                footnotePopup = null,
            )
        }
    }

    fun onPdfPageChanged(pageIdx: Int) {
        val state = _uiState.value
        val clamped = pageIdx.coerceIn(0, (state.pdfPageCount - 1).coerceAtLeast(0))
        if (clamped != state.pdfPageIndex) {
            recordUserNavigation()
        }
        val frac = if (state.pdfPageCount <= 1) 1.0 else clamped.toDouble() / (state.pdfPageCount - 1).toDouble()
        _uiState.update {
            it.copy(
                pdfPageIndex = clamped,
                // PDF pages double as sections: sentence extraction fetches the
                // page's character stream by this index.
                sectionIndex = clamped,
                pageCurrent = clamped + 1,
                pageTotal = state.pdfPageCount,
                overallFraction = frac.coerceIn(0.0, 1.0),
                currentLocator = "page:$clamped",
                pendingSearchQuery = if (clamped != state.pdfPageIndex) null else it.pendingSearchQuery,
                quickHighlightMenu = if (clamped != state.pdfPageIndex) null else it.quickHighlightMenu,
            )
        }
        recordPageTurnForUndo("pdf:$clamped")
        scheduleProgressSave()
    }

    fun nextPdfPage(step: Int = 1) {
        val state = _uiState.value
        if (state.pdfPageIndex + step >= state.pdfPageCount) {
            _uiState.update { it.copy(snackbarMessage = str(R.string.reader_last_page)) }
            return
        }
        onPdfPageChanged(state.pdfPageIndex + step)
    }

    fun prevPdfPage(step: Int = 1) {
        val state = _uiState.value
        if (state.pdfPageIndex - step < 0) {
            _uiState.update { it.copy(snackbarMessage = str(R.string.reader_first_page)) }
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

    fun setShowPdfCropEditor(show: Boolean) {
        _uiState.update { it.copy(showPdfCropEditor = show) }
    }

    fun setActivePdfCrop(crop: PdfCropInsets) {
        val state = _uiState.value
        val bookId = state.book?.bookId ?: return
        val isScrolled = state.settings.readingFlow == "scrolled"
        val normalized = crop.clamped()
        pdfCropEditSeq += 1
        val appCtx = getApplication<Application>()
        PdfCropStore.save(appCtx, bookId, isScrolled, normalized)
        _uiState.update {
            if (isScrolled) {
                it.copy(pdfCropScrolled = normalized)
            } else {
                it.copy(pdfCropPaginated = normalized)
            }
        }
        flushScope.launch {
            runCatching {
                ReaderCoreHolder.engine().setBookPdfCrop(bookId, isScrolled, normalized.toDto())
            }
            CloudSyncActions.triggerDebouncedBookStateSync(appCtx, bookId)
        }
    }

    private fun pushUndoSnapshot(label: String) {
        val state = _uiState.value
        val now = System.currentTimeMillis()
        undoExpiryJob?.cancel()
        undoAwaitingLanding = true
        undoLastTrackedPageKey = null
        undoPageTurnsSinceJump = 0
        _uiState.update {
            it.copy(
                undoSnapshot = JumpSnapshot(
                    sectionIndex = state.sectionIndex,
                    pdfPageIndex = state.pdfPageIndex,
                    locator = state.currentLocator,
                    fraction = state.overallFraction,
                    label = label,
                    createdAtMs = now,
                ),
            )
        }
        undoExpiryJob = viewModelScope.launch {
            delay(UNDO_JUMP_TIMEOUT_MS)
            if (_uiState.value.undoSnapshot?.createdAtMs == now) {
                clearUndoSnapshotState()
            }
        }
    }

    private fun recordPageTurnForUndo(pageKey: String) {
        val snap = _uiState.value.undoSnapshot ?: return
        if (System.currentTimeMillis() - snap.createdAtMs >= UNDO_JUMP_TIMEOUT_MS) {
            clearUndoSnapshotState()
            return
        }
        if (undoAwaitingLanding) {
            undoAwaitingLanding = false
            undoLastTrackedPageKey = pageKey
            return
        }
        if (pageKey != undoLastTrackedPageKey) {
            undoLastTrackedPageKey = pageKey
            undoPageTurnsSinceJump += 1
            if (undoPageTurnsSinceJump >= UNDO_JUMP_MAX_PAGE_TURNS) {
                clearUndoSnapshotState()
            }
        }
    }

    private fun clearUndoSnapshotState() {
        undoExpiryJob?.cancel()
        undoExpiryJob = null
        undoAwaitingLanding = false
        undoLastTrackedPageKey = null
        undoPageTurnsSinceJump = 0
        _uiState.update { it.copy(undoSnapshot = null) }
    }

    fun undoLastJump() {
        val snap = _uiState.value.undoSnapshot ?: return
        recordUserNavigation()
        val isPdf = _uiState.value.book?.format.equals("PDF", ignoreCase = true)
        clearUndoSnapshotState()
        if (isPdf) {
            onPdfPageChanged(snap.pdfPageIndex)
        } else {
            _uiState.update {
                it.copy(
                    sectionIndex = snap.sectionIndex,
                    pendingWebAnchor = snap.locator,
                    overallFraction = snap.fraction,
                )
            }
        }
    }

    fun dismissUndoJump() {
        clearUndoSnapshotState()
    }

    fun jumpToSection(targetSection: Int, pendingAnchor: String? = "char:0") {
        val state = _uiState.value
        val book = state.book ?: return
        if (book.format.equals("PDF", ignoreCase = true)) {
            onPdfPageChanged(targetSection)
            return
        }
        val secTotal = sectionCountFor(book, state.epubSpine, state.toc)
        val clamped = targetSection.coerceIn(0, (secTotal - 1).coerceAtLeast(0))
        if (clamped == state.sectionIndex) {
            // Already in this section: still honour the locator, otherwise a
            // source pointing elsewhere on the same chapter does nothing.
            if (pendingAnchor != null) {
                _uiState.update {
                    it.copy(
                        pendingWebAnchor = pendingAnchor,
                        hasTextSelection = false,
                        showSelectionMenu = false,
                    )
                }
            }
            return
        }
        recordUserNavigation()
        val chapPages = state.exactSectionPages?.getOrNull(clamped) ?: state.observedSectionPages[clamped] ?: 1
        val est = estimateWholeBookPagination(
            sectionWeights = state.sectionWeights,
            observedSectionPages = state.observedSectionPages,
            currentSection = clamped,
            chapterPageCurrent = 1,
            chapterPageTotal = chapPages,
            exactSectionPages = state.exactSectionPages,
        )
        val hasExact = secTotal <= 1 || state.exactSectionPages != null
        _uiState.update {
            it.copy(
                sectionIndex = clamped,
                pendingWebAnchor = pendingAnchor,
                chapterPageCurrent = 1,
                chapterPageTotal = chapPages,
                pageCurrent = if (hasExact) est.pageCurrent else it.pageCurrent,
                pageTotal = if (hasExact) est.pageTotal else it.pageTotal,
                overallFraction = est.overallFraction,
                hasTextSelection = false,
                showSelectionMenu = false,
                quickHighlightMenu = null,
                footnotePopup = null,
            )
        }
    }

    fun jumpToTocItem(item: TocItemDto) {
        val state = _uiState.value
        val book = state.book ?: return
        recordUserNavigation()
        val secTotal = sectionCountFor(book, state.epubSpine, state.toc)
        pushUndoSnapshot(str(R.string.reader_jump_before_toc))
        when (book.format.uppercase()) {
            "PDF" -> {
                val targetPage = item.page?.toInt() ?: 0
                onPdfPageChanged(targetPage)
            }
            "TXT" -> {
                val targetSec = (item.page?.toInt() ?: item.index.toInt()).coerceIn(0, (secTotal - 1).coerceAtLeast(0))
                _uiState.update {
                    it.copy(
                        sectionIndex = targetSec,
                        pendingWebAnchor = "char:0",
                        overallFraction = estimateSectionFraction(targetSec, secTotal),
                        showToc = false,
                    )
                }
            }
            "EPUB" -> {
                jumpToEpubHref(item.href, webController = null)
                _uiState.update { it.copy(showToc = false) }
                return
            }
        }
        _uiState.update { it.copy(showToc = false) }
    }

    fun jumpToEpubHref(href: String, webController: ReflowWebController? = null) {
        val state = _uiState.value
        val cleaned = href
            .removePrefix("https://reader.local")
            .replace(Regex("^/book/[^/]+/epub/"), "")
        val rawPath = Uri.decode(cleaned.substringBefore('#')).trimStart('/')
        val parts = mutableListOf<String>()
        rawPath.split('/').forEach { seg ->
            when (seg) {
                "", "." -> {}
                ".." -> if (parts.isNotEmpty()) parts.removeAt(parts.lastIndex)
                else -> parts.add(seg)
            }
        }
        val basePath = parts.joinToString("/")
        val frag = Uri.decode(cleaned.substringAfter('#', "")).ifBlank { "char:0" }
        val idx = state.epubSpine.indexOfFirst { it == basePath || it.endsWith("/$basePath") || basePath.endsWith("/$it") }
        if (idx >= 0) {
            recordUserNavigation()
            pushUndoSnapshot(str(R.string.reader_jump_before_link))
            if (idx == state.sectionIndex && webController != null) {
                webController.goToAnchor(frag)
            } else {
                val secTotal = state.epubSpine.size.coerceAtLeast(1)
                _uiState.update {
                    it.copy(
                        sectionIndex = idx,
                        pendingWebAnchor = frag,
                        overallFraction = estimateSectionFraction(idx, secTotal),
                    )
                }
            }
        }
    }

    fun jumpToOverallFraction(targetFraction: Double, webController: ReflowWebController) {
        val state = _uiState.value
        val book = state.book ?: return
        recordUserNavigation()
        val clamped = targetFraction.coerceIn(0.0, 1.0)
        pushUndoSnapshot(str(R.string.reader_jump_before_slider))

        if (book.format.equals("PDF", ignoreCase = true)) {
            val targetPage = (clamped * (state.pdfPageCount - 1).coerceAtLeast(0)).toInt()
            onPdfPageChanged(targetPage)
            return
        }

        val secTotal = sectionCountFor(book, state.epubSpine, state.toc)
        if (secTotal <= 1) {
            webController.goToFraction(clamped)
        } else if (state.sectionWeights.size == secTotal) {
            val (targetSec, localFrac) = mapOverallFractionToSection(
                sectionWeights = state.sectionWeights,
                observedSectionPages = state.observedSectionPages,
                targetFraction = clamped,
                exactSectionPages = state.exactSectionPages,
            )
            if (targetSec == state.sectionIndex) {
                webController.goToFraction(localFrac)
            } else {
                _uiState.update {
                    it.copy(
                        sectionIndex = targetSec,
                        pendingWebAnchor = "frac:$localFrac",
                        overallFraction = clamped,
                        hasTextSelection = false,
                showSelectionMenu = false,
                    )
                }
            }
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
                        overallFraction = clamped,
                        hasTextSelection = false,
                showSelectionMenu = false,
                    )
                }
            }
        }
    }

    fun jumpToSearchHit(hit: SearchHitDto) {
        val state = _uiState.value
        val book = state.book ?: return
        recordUserNavigation()
        val q = state.searchQuery.trim()
        pushUndoSnapshot(str(R.string.reader_jump_before_search))
        _uiState.update { it.copy(showSearch = false) }
        if (book.format.equals("PDF", ignoreCase = true)) {
            onPdfPageChanged(hit.sectionIndex.toInt())
            _uiState.update { it.copy(pendingSearchQuery = q) }
        } else {
            val secTotal = sectionCountFor(book, state.epubSpine, state.toc)
            val targetSec = hit.sectionIndex.toInt()
            val anchor = "char:${hit.matchOffset}"
            _uiState.update {
                it.copy(
                    sectionIndex = targetSec,
                    pendingSearchQuery = q,
                    overallFraction = if (state.sectionIndex != targetSec) estimateSectionFraction(targetSec, secTotal) else it.overallFraction,
                    pendingWebAnchor = anchor,
                )
            }
        }
    }

    fun jumpToNote(note: BookNoteDto) {
        val state = _uiState.value
        val book = state.book ?: return
        recordUserNavigation()
        pushUndoSnapshot(str(R.string.reader_jump_before_note))
        _uiState.update { it.copy(showNotes = false) }
        if (book.format.equals("PDF", ignoreCase = true)) {
            val pageIdx = note.locator.removePrefix("page:").toIntOrNull() ?: note.sectionIndex.toInt()
            onPdfPageChanged(pageIdx)
        } else {
            val secTotal = sectionCountFor(book, state.epubSpine, state.toc)
            val targetSec = note.sectionIndex.toInt()
            _uiState.update {
                it.copy(
                    sectionIndex = targetSec,
                    overallFraction = if (state.sectionIndex != targetSec) estimateSectionFraction(targetSec, secTotal) else it.overallFraction,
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
        notesEditSeq += 1

        viewModelScope.launch {
            if (existing != null) {
                withContext(Dispatchers.IO) {
                    runCatching { ReaderCoreHolder.engine().deleteNote(existing.noteId) }
                }
                refreshNotes(book.bookId)
                _uiState.update { it.copy(snackbarMessage = str(R.string.reader_bookmark_removed)) }
                CloudSyncActions.triggerDebouncedBookStateSync(getApplication(), book.bookId)
            } else {
                val label = if (isPdf) {
                    str(R.string.reader_pdf_bookmark_fmt, state.pdfPageIndex + 1)
                } else {
                    str(R.string.reader_section_bookmark_fmt, state.pageCurrent)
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
                _uiState.update { it.copy(snackbarMessage = str(R.string.reader_bookmark_added)) }
                CloudSyncActions.triggerDebouncedBookStateSync(getApplication(), book.bookId)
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
        val targetSection = payload.sectionIndex
            ?: if (book.format.equals("PDF", ignoreCase = true)) state.pdfPageIndex else state.sectionIndex
        val dto = BookNoteDto(
            noteId = "",
            bookId = book.bookId,
            noteType = if (noteText.isNullOrBlank()) "highlight" else "note",
            sectionIndex = targetSection.toUInt(),
            locator = "range:${payload.startChar}:${payload.endChar}",
            quoteText = payload.quote,
            noteText = noteText?.trim()?.ifEmpty { null },
            color = color,
            style = style,
            createdAt = 0L,
            updatedAt = 0L,
        )
        notesEditSeq += 1
        viewModelScope.launch {
            withContext(Dispatchers.IO) {
                runCatching { ReaderCoreHolder.engine().upsertNote(dto) }
            }
            refreshNotes(book.bookId)
            _uiState.update {
                it.copy(
                    hasTextSelection = false,
                showSelectionMenu = false,
                    pendingNoteEdit = null,
                    snackbarMessage = str(
                        if (noteText.isNullOrBlank()) R.string.reader_highlight_added else R.string.reader_note_saved,
                    ),
                )
            }
            CloudSyncActions.triggerDebouncedBookStateSync(getApplication(), book.bookId)
        }
    }

    private fun loadDefaultHighlightColor(prefs: android.content.SharedPreferences): String {
        val saved = prefs.getString(DEFAULT_HIGHLIGHT_COLOR_KEY, null)
        return if (saved != null && HIGHLIGHT_COLORS.any { it.first == saved }) saved else "yellow"
    }

    fun createQuickHighlight(
        payload: SelectionPayload,
        anchorX: Float,
        topY: Float,
        bottomY: Float,
    ) {
        val state = _uiState.value
        val book = state.book ?: return
        val targetSection = payload.sectionIndex
            ?: if (book.format.equals("PDF", ignoreCase = true)) state.pdfPageIndex else state.sectionIndex
        val dto = BookNoteDto(
            noteId = UUID.randomUUID().toString(),
            bookId = book.bookId,
            noteType = "highlight",
            sectionIndex = targetSection.toUInt(),
            locator = "range:${payload.startChar}:${payload.endChar}",
            quoteText = payload.quote,
            noteText = null,
            color = state.defaultHighlightColor,
            style = "highlight",
            createdAt = 0L,
            updatedAt = 0L,
        )
        notesEditSeq += 1
        val seq = notesEditSeq
        _uiState.update {
            it.copy(
                notes = it.notes + dto,
                hasTextSelection = false,
                showSelectionMenu = false,
                quickHighlightMenu = QuickHighlightMenuState(
                    note = dto,
                    anchorX = anchorX,
                    topY = topY,
                    bottomY = bottomY,
                ),
            )
        }
        val prevJob = quickHighlightDbJob
        quickHighlightDbJob = viewModelScope.launch {
            prevJob?.join()
            val saved = withContext(Dispatchers.IO) {
                runCatching { ReaderCoreHolder.engine().upsertNote(dto) }.getOrNull()
            }
            if (notesEditSeq == seq) {
                refreshNotes(book.bookId)
                if (saved != null) {
                    _uiState.update { st ->
                        if (st.quickHighlightMenu?.note?.noteId == saved.noteId) {
                            st.copy(quickHighlightMenu = st.quickHighlightMenu.copy(note = saved))
                        } else {
                            st
                        }
                    }
                }
            }
            CloudSyncActions.triggerDebouncedBookStateSync(getApplication(), book.bookId)
        }
    }

    fun updateQuickHighlightColor(colorId: String) {
        if (HIGHLIGHT_COLORS.none { it.first == colorId }) return
        readerPrefs.edit().putString(DEFAULT_HIGHLIGHT_COLOR_KEY, colorId).apply()
        val menu = _uiState.value.quickHighlightMenu
        if (menu == null || menu.note.color == colorId) {
            _uiState.update { it.copy(defaultHighlightColor = colorId, quickHighlightMenu = null) }
            return
        }
        val updated = menu.note.copy(color = colorId)
        notesEditSeq += 1
        val seq = notesEditSeq
        _uiState.update { st ->
            st.copy(
                defaultHighlightColor = colorId,
                quickHighlightMenu = null,
                notes = st.notes.map { if (it.noteId == updated.noteId) updated else it },
            )
        }
        val prevJob = quickHighlightDbJob
        quickHighlightDbJob = viewModelScope.launch {
            prevJob?.join()
            withContext(Dispatchers.IO) {
                runCatching { ReaderCoreHolder.engine().upsertNote(updated) }
            }
            if (notesEditSeq == seq) {
                refreshNotes(updated.bookId)
            }
            CloudSyncActions.triggerDebouncedBookStateSync(getApplication(), updated.bookId)
        }
    }

    fun deleteQuickHighlight() {
        val note = _uiState.value.quickHighlightMenu?.note ?: return
        notesEditSeq += 1
        val seq = notesEditSeq
        _uiState.update { st ->
            st.copy(
                quickHighlightMenu = null,
                notes = st.notes.filterNot { it.noteId == note.noteId },
            )
        }
        val prevJob = quickHighlightDbJob
        quickHighlightDbJob = viewModelScope.launch {
            prevJob?.join()
            withContext(Dispatchers.IO) {
                runCatching { ReaderCoreHolder.engine().deleteNote(note.noteId) }
            }
            if (notesEditSeq == seq) {
                refreshNotes(note.bookId)
            }
            CloudSyncActions.triggerDebouncedBookStateSync(getApplication(), note.bookId)
        }
    }

    fun dismissQuickHighlightMenu() {
        _uiState.update { it.copy(quickHighlightMenu = null) }
    }

    fun defaultPdfPageNoteTitle(pageIndex: Int): String {
        val pageLabel = str(R.string.search_page_label_fmt, pageIndex + 1)
        val toc = _uiState.value.toc
        val tocRefs = toc.map { TocRef(it.index.toInt(), it.href, it.page?.toInt()) }
        val matchedIdx = findCurrentTocIndex(
            format = "PDF",
            sectionIndex = pageIndex,
            pdfPageIndex = pageIndex,
            epubSpine = emptyList(),
            toc = tocRefs,
        )
        return formatPdfSectionTitle(pageLabel, toc.getOrNull(matchedIdx)?.title)
    }

    fun openPdfPageNoteEditor() {
        _uiState.update { it.copy(quickHighlightMenu = null, pendingNoteEdit = Triple(null, null, true)) }
    }

    fun savePageNote(title: String?, color: String, noteText: String?) {
        val state = _uiState.value
        val book = state.book ?: return
        val pageIdx = state.pdfPageIndex.coerceAtLeast(0)
        val cleanedTitle = title?.trim().orEmpty()
        val finalTitle = cleanedTitle.ifEmpty { defaultPdfPageNoteTitle(pageIdx) }
        val finalNote = noteText?.trim()?.ifEmpty { null }
        val dto = BookNoteDto(
            noteId = "",
            bookId = book.bookId,
            noteType = "note",
            sectionIndex = pageIdx.toUInt(),
            locator = "page:$pageIdx",
            quoteText = finalTitle,
            noteText = finalNote,
            color = color,
            style = "highlight",
            createdAt = 0L,
            updatedAt = 0L,
        )
        notesEditSeq += 1
        viewModelScope.launch {
            withContext(Dispatchers.IO) {
                runCatching { ReaderCoreHolder.engine().upsertNote(dto) }
            }
            refreshNotes(book.bookId)
            _uiState.update {
                it.copy(
                    pendingNoteEdit = null,
                    snackbarMessage = str(R.string.reader_note_saved),
                )
            }
            CloudSyncActions.triggerDebouncedBookStateSync(getApplication(), book.bookId)
        }
    }

    fun updateExistingNote(
        note: BookNoteDto,
        color: String,
        style: String,
        noteText: String?,
        title: String? = null,
    ) {
        val isPageNote = note.locator.startsWith("page:")
        val finalNote = noteText?.trim()?.ifEmpty { null }
        val updatedQuote = if (isPageNote && title != null) {
            title.trim().ifEmpty { defaultPdfPageNoteTitle(note.sectionIndex.toInt()) }
        } else {
            note.quoteText
        }
        val updated = note.copy(
            noteType = if (isPageNote || finalNote != null) "note" else "highlight",
            quoteText = updatedQuote,
            noteText = finalNote,
            color = color,
            style = style,
        )
        notesEditSeq += 1
        viewModelScope.launch {
            withContext(Dispatchers.IO) {
                runCatching { ReaderCoreHolder.engine().upsertNote(updated) }
            }
            refreshNotes(note.bookId)
            _uiState.update { it.copy(pendingNoteEdit = null, snackbarMessage = str(R.string.reader_note_updated)) }
            CloudSyncActions.triggerDebouncedBookStateSync(getApplication(), note.bookId)
        }
    }

    fun findOverlappingNotes(
        startChar: Int,
        endChar: Int,
        sectionIndex: Int? = null,
    ): List<BookNoteDto> {
        val state = _uiState.value
        val sec = (
            sectionIndex
                ?: if (state.book?.format.equals("PDF", ignoreCase = true)) state.pdfPageIndex else state.sectionIndex
            ).toUInt()
        val selStart = minOf(startChar, endChar)
        val selEnd = maxOf(startChar, endChar)
        return state.notes.filter { note ->
            if (note.sectionIndex != sec) return@filter false
            val range = parseNoteCharRange(note.locator) ?: return@filter false
            range.first < selEnd && range.second > selStart
        }
    }

    fun deleteNotes(notesToDelete: List<BookNoteDto>) {
        if (notesToDelete.isEmpty()) return
        val bookId = notesToDelete.first().bookId
        notesEditSeq += 1
        viewModelScope.launch {
            withContext(Dispatchers.IO) {
                val engine = ReaderCoreHolder.engine()
                notesToDelete.forEach { n ->
                    runCatching { engine.deleteNote(n.noteId) }
                }
            }
            refreshNotes(bookId)
            _uiState.update {
                it.copy(
                    hasTextSelection = false,
                showSelectionMenu = false,
                    snackbarMessage = str(R.string.reader_note_deleted),
                )
            }
            CloudSyncActions.triggerDebouncedBookStateSync(getApplication(), bookId)
        }
    }

    fun deleteNote(note: BookNoteDto) {
        notesEditSeq += 1
        viewModelScope.launch {
            withContext(Dispatchers.IO) {
                runCatching { ReaderCoreHolder.engine().deleteNote(note.noteId) }
            }
            refreshNotes(note.bookId)
            _uiState.update { it.copy(snackbarMessage = str(R.string.reader_note_deleted)) }
            CloudSyncActions.triggerDebouncedBookStateSync(getApplication(), note.bookId)
        }
    }

    private suspend fun refreshNotes(bookId: String) {
        val notes = withContext(Dispatchers.IO) {
            runCatching { ReaderCoreHolder.engine().listNotes(bookId) }.getOrDefault(emptyList())
        }
        _uiState.update { it.copy(notes = notes) }
    }

    fun runSearch(query: String) {
        val bookId = _uiState.value.book?.bookId ?: return
        searchJob?.cancel()
        if (query.trim().isEmpty()) {
            _uiState.update {
                it.copy(
                    searchQuery = query,
                    searchResults = emptyList(),
                    isSearching = false,
                    pendingSearchQuery = null,
                )
            }
            return
        }
        _uiState.update { it.copy(searchQuery = query, isSearching = true) }
        searchJob = viewModelScope.launch {
            delay(180)
            val hits = withContext(Dispatchers.IO) {
                runCatching { ReaderCoreHolder.engine().searchBook(bookId, query) }.getOrDefault(emptyList())
            }
            if (_uiState.value.searchQuery == query) {
                _uiState.update { it.copy(searchResults = hits, isSearching = false) }
            }
        }
    }

    fun setTxtEncoding(encodingName: String) {
        val state = _uiState.value
        val bookId = state.book?.bookId ?: return
        val convMode = state.settings.chineseConversion
        viewModelScope.launch {
            val res = withContext(Dispatchers.IO) {
                runCatching {
                    val engine = ReaderCoreHolder.engine()
                    val rawToc = engine.setTxtEncoding(bookId, encodingName)
                    val toc = if (convMode == "none") {
                        rawToc
                    } else {
                        runCatching { engine.getBookTocWithConv(bookId, convMode) }.getOrDefault(rawToc)
                    }
                    val book = engine.getBook(bookId)
                    val weights = runCatching {
                        engine.getBookSectionWeights(bookId).map { it.toLong().coerceAtLeast(1L) }
                    }.getOrDefault(emptyList())
                    Triple(toc, book, weights)
                }
            }
            res.onSuccess { (toc, book, weights) ->
                _uiState.update {
                    it.copy(
                        toc = toc,
                        book = book ?: it.book,
                        sectionWeights = weights,
                        observedSectionPages = emptyMap(),
                        exactSectionPages = null,
                        exactPaginationLayoutKey = null,
                        isExactPaginationReady = toc.size <= 1,
                        txtEncoding = encodingName,
                        sectionIndex = it.sectionIndex.coerceIn(0, (toc.size - 1).coerceAtLeast(0)),
                        contentRevision = it.contentRevision + 1,
                        snackbarMessage = str(R.string.reader_encoding_switched_fmt, encodingName),
                    )
                }
            }.onFailure { err ->
                _uiState.update {
                    it.copy(snackbarMessage = str(R.string.reader_encoding_failed_fmt, err.message.orEmpty()))
                }
            }
        }
    }

    fun reindexTxtWithRegex(customRegex: String?) {
        val state = _uiState.value
        val bookId = state.book?.bookId ?: return
        val convMode = state.settings.chineseConversion
        val clean = customRegex?.trim()?.ifEmpty { null }
        viewModelScope.launch {
            val res = withContext(Dispatchers.IO) {
                runCatching {
                    val engine = ReaderCoreHolder.engine()
                    val rawToc = engine.reindexTxtChapters(bookId, clean)
                    val toc = if (convMode == "none") {
                        rawToc
                    } else {
                        runCatching { engine.getBookTocWithConv(bookId, convMode) }.getOrDefault(rawToc)
                    }
                    val book = engine.getBook(bookId)
                    val weights = runCatching {
                        engine.getBookSectionWeights(bookId).map { it.toLong().coerceAtLeast(1L) }
                    }.getOrDefault(emptyList())
                    Triple(toc, book, weights)
                }
            }
            res.onSuccess { (toc, book, weights) ->
                _uiState.update {
                    it.copy(
                        toc = toc,
                        book = book ?: it.book,
                        sectionWeights = weights,
                        observedSectionPages = emptyMap(),
                        exactSectionPages = null,
                        exactPaginationLayoutKey = null,
                        isExactPaginationReady = toc.size <= 1,
                        txtCustomRegex = clean,
                        sectionIndex = 0,
                        pendingWebAnchor = "char:0",
                        contentRevision = it.contentRevision + 1,
                        snackbarMessage = str(R.string.reader_reindexed_fmt, toc.size),
                    )
                }
            }.onFailure { err ->
                _uiState.update {
                    it.copy(snackbarMessage = str(R.string.reader_regex_invalid_fmt, err.message.orEmpty()))
                }
            }
        }
    }

    fun toggleHud() {
        val snap = _uiState.value.undoSnapshot
        if (snap != null && System.currentTimeMillis() - snap.createdAtMs >= UNDO_JUMP_TIMEOUT_MS) {
            clearUndoSnapshotState()
        }
        _uiState.update { it.copy(showHud = !it.showHud, pendingSearchQuery = null, quickHighlightMenu = null) }
    }

    fun hideHud() {
        _uiState.update { it.copy(showHud = false) }
    }

    fun setShowToc(show: Boolean) {
        _uiState.update {
            it.copy(
                showToc = show,
                showSettings = false,
                showSearch = false,
                showNotes = false,
                quickHighlightMenu = if (show) null else it.quickHighlightMenu,
            )
        }
    }

    fun setShowSettings(show: Boolean) {
        _uiState.update {
            it.copy(
                showSettings = show,
                showToc = false,
                showSearch = false,
                showNotes = false,
                quickHighlightMenu = if (show) null else it.quickHighlightMenu,
            )
        }
    }

    fun setShowSearch(show: Boolean) {
        _uiState.update {
            it.copy(
                showSearch = show,
                showToc = false,
                showSettings = false,
                showNotes = false,
                quickHighlightMenu = if (show) null else it.quickHighlightMenu,
            )
        }
    }

    fun setShowNotes(show: Boolean) {
        _uiState.update {
            it.copy(
                showNotes = show,
                showToc = false,
                showSettings = false,
                showSearch = false,
                quickHighlightMenu = if (show) null else it.quickHighlightMenu,
            )
        }
    }

    fun onSelectionChanged(
        hasSelection: Boolean,
        normX: Float = 0.5f,
        normTop: Float = 0.0f,
        normBottom: Float = 0.0f,
    ) {
        _uiState.update {
            it.copy(
                hasTextSelection = hasSelection,
                showSelectionMenu = if (hasSelection) it.showSelectionMenu else false,
                quickHighlightMenu = if (hasSelection) null else it.quickHighlightMenu,
                translationCard = if (hasSelection) it.translationCard else null,
                selectionAnchorX = normX,
                selectionTopY = normTop,
                selectionBottomY = normBottom,
            )
        }
    }

    fun onSelectionMenuRequested(
        normX: Float,
        normTop: Float,
        normBottom: Float,
    ) {
        _uiState.update {
            if (!it.hasTextSelection) it
            else it.copy(
                showSelectionMenu = true,
                selectionAnchorX = normX,
                selectionTopY = normTop,
                selectionBottomY = normBottom,
            )
        }
    }

    fun dismissSelectionMenu() {
        _uiState.update { it.copy(showSelectionMenu = false) }
    }

    // ----- Vocabulary book -------------------------------------------------

    /** Reloads the marker lexicon and pushes it to the current renderer. */
    suspend fun refreshVocabLexicon(): String {
        val lexicon: List<VocabLexiconDto> = runCatching {
            ReaderCoreHolder.engine().vocabMarkLexicon()
        }.getOrDefault(emptyList())
        val json = encodeLexiconJson(lexicon)
        _uiState.update { it.copy(vocabLexiconJson = json) }
        return json
    }

    private fun encodeLexiconJson(lexicon: List<VocabLexiconDto>): String {
        val arr = org.json.JSONArray()
        lexicon.forEach { item ->
            arr.put(
                org.json.JSONObject().apply {
                    put("lemma", item.lemma)
                    put("depth", item.depth.toInt())
                    put("forms", org.json.JSONArray(item.forms))
                },
            )
        }
        return arr.toString()
    }

    /**
     * Resolves the current selection and decides whether the "collect" action
     * may appear. `None` from the core hides it entirely.
     */
    fun resolveVocabSelection(selectedText: String, locator: String) {
        val bookId = _uiState.value.book?.bookId
        if (bookId == null || selectedText.isBlank()) {
            _uiState.update { it.copy(vocabCollectible = null) }
            return
        }
        val info = runCatching {
            ReaderCoreHolder.engine().vocabInspect(bookId, _uiState.value.sectionIndex.toUInt(), locator, selectedText)
        }.getOrNull()
        _uiState.update { it.copy(vocabCollectible = info) }
    }

    /** Clears the transient collectible state when the selection goes away. */
    /// Synchronous collectibility check.
    ///
    /// The selection menu uses this while composing so a PDF selection shows
    /// the action immediately, without waiting for the state update that
    /// `resolveVocabSelection` performs.
    fun vocabCollectibleNow(selectedText: String, locator: String): VocabCollectibleDto? {
        val state = _uiState.value
        val bookId = state.book?.bookId
        if (bookId == null || selectedText.isBlank()) {
            android.util.Log.d("VocabInspect", "skip bookId=$bookId blank=${selectedText.isBlank()}")
            return null
        }
        val engine = runCatching { ReaderCoreHolder.engine() }.getOrElse { err ->
            android.util.Log.w("VocabInspect", "engine unavailable", err)
            return null
        }
        if (!engine.vocabIsAvailable()) {
            android.util.Log.w("VocabInspect", "dictionary unavailable; collection is disabled")
            return null
        }
        val result = runCatching {
            engine.vocabInspect(
                bookId,
                state.sectionIndex.toUInt(),
                locator,
                selectedText,
            )
        }.getOrElse { err ->
            android.util.Log.w("VocabInspect", "vocabInspect threw", err)
            return null
        }

        android.util.Log.d(
            "VocabInspect",
            "text='${selectedText.take(30)}' section=${state.sectionIndex} -> $result",
        )
        return result
    }

    fun clearVocabSelection() {
        if (_uiState.value.vocabCollectible != null) {
            _uiState.update { it.copy(vocabCollectible = null) }
        }
    }

    /** Collects the current selection, capturing the sentence around it. */
    suspend fun collectVocab(
        selectedText: String,
        locator: String,
        contextText: String?,
        contextStart: UInt?,
        contextEnd: UInt?,
        sectionIndex: Int? = null,
    ): Boolean {
        val bookId = _uiState.value.book?.bookId ?: return false
        val targetSection = (sectionIndex ?: _uiState.value.sectionIndex).coerceAtLeast(0).toUInt()
        val ok = runCatching {
            ReaderCoreHolder.engine().vocabAddEntry(
                bookId,
                targetSection,
                locator,
                selectedText,
                contextText,
                contextStart,
                contextEnd,
            )
        }.isSuccess
        if (ok) {
            // Await the refreshed lexicon so the caller can repaint with the
            // new marks in the same frame.
            refreshVocabLexicon()
            _uiState.update { it.copy(vocabCollectible = null) }
            syncVocabForBook(bookId)
        }
        return ok
    }

    /** Recomputes the collectible state and lexicon, e.g. after a delete. */
    /// Called after any vocabulary mutation that removed or added sources.
    ///
    /// Refreshes the markers and pushes the current book to the remote, so a
    /// change made mid-book is visible on other devices without waiting for
    /// the reader to close.
    suspend fun onVocabChanged(syncBookIds: Collection<String> = emptyList()) {
        refreshVocabLexicon()
        val books = syncBookIds.filter { it.isNotBlank() }.distinct()
            .ifEmpty { listOfNotNull(_uiState.value.book?.bookId) }
        books.forEach { syncVocabForBook(it) }
    }

    /// Current lexicon JSON, for callers that must repaint immediately.
    fun currentVocabLexiconJson(): String = _uiState.value.vocabLexiconJson

    /// Pushes one book's vocabulary to the remote right away.
    ///
    /// Without this a word collected mid-book only reached the server when the
    /// reader closed or the app resumed, so it was missing on other devices
    /// until then. Failures are ignored: the regular sync retries later.
    fun syncVocabForBook(bookId: String) {
        // The worker's coalesced background scope survives leaving the reader,
        // so a deletion/collection mid-book is not cancelled with this screen.
        CloudSyncActions.triggerBookStateSync(getApplication(), bookId)
    }

    /** Opens the detail for a tapped vocabulary word inside the reader. */
    /// Opens the word card from a selection (lookup only, no write).
    fun openVocabCard(lemma: String) {
        _uiState.update { it.copy(vocabDetailLemma = lemma, vocabTapSource = null) }
    }

    fun onVocabTap(raw: String) {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return
        if (trimmed.startsWith("{")) {
            val parsed = runCatching {
                val obj = org.json.JSONObject(trimmed)
                val lemma = obj.optString("lemma").trim()
                if (lemma.isEmpty()) return@runCatching null
                val startChar = obj.optInt("startChar", -1)
                val endChar = obj.optInt("endChar", -1)
                val section = if (obj.has("sectionIndex")) obj.optInt("sectionIndex") else null
                val quote = obj.optString("quote").ifBlank { lemma }
                val contextText = obj.optString("contextText").takeIf { it.isNotEmpty() }
                val contextStart = if (obj.has("contextStart") && !obj.isNull("contextStart")) {
                    obj.optInt("contextStart")
                } else {
                    null
                }
                val contextEnd = if (obj.has("contextEnd") && !obj.isNull("contextEnd")) {
                    obj.optInt("contextEnd")
                } else {
                    null
                }
                val tapPayload = if (startChar >= 0 && endChar > startChar) {
                    SelectionPayload(
                        quote = quote,
                        startChar = startChar,
                        endChar = endChar,
                        readSnippet = quote,
                        sectionIndex = section,
                        contextText = contextText,
                        contextStart = contextStart,
                        contextEnd = contextEnd,
                    )
                } else {
                    null
                }
                lemma to tapPayload
            }.getOrNull()
            if (parsed != null) {
                _uiState.update {
                    it.copy(
                        vocabDetailLemma = parsed.first,
                        vocabTapSource = parsed.second,
                    )
                }
                return
            }
        }
        _uiState.update { it.copy(vocabDetailLemma = trimmed, vocabTapSource = null) }
    }

    fun dismissVocabDetail() {
        _uiState.update { it.copy(vocabDetailLemma = null, vocabTapSource = null) }
    }

    fun onHighlightTap(noteId: String) {
        val note = _uiState.value.notes.firstOrNull { it.noteId == noteId } ?: return
        _uiState.update { it.copy(quickHighlightMenu = null, pendingNoteEdit = Triple(null, note, false)) }
    }

    fun openNoteCreator(payload: SelectionPayload) {
        _uiState.update { it.copy(quickHighlightMenu = null, pendingNoteEdit = Triple(payload, null, false)) }
    }

    fun dismissNoteEditor() {
        _uiState.update { it.copy(pendingNoteEdit = null) }
    }

    fun showFootnote(
        title: String,
        body: String,
        normX: Float = 0.5f,
        normTop: Float = 0.45f,
        normBottom: Float = 0.5f,
    ) {
        _uiState.update {
            it.copy(
                quickHighlightMenu = null,
                footnotePopup = FootnotePopupState(
                    title = title,
                    body = body,
                    anchorX = normX,
                    anchorTopY = normTop,
                    anchorBottomY = normBottom,
                ),
            )
        }
    }

    fun dismissFootnote() {
        _uiState.update { it.copy(footnotePopup = null) }
    }

    fun refreshTranslationAvailability() {
        viewModelScope.launch {
            val available = withContext(Dispatchers.IO) {
                runCatching {
                    val cfg = ReaderCoreHolder.engine().translationLoadConfig()
                    if (!cfg.enabled || !cfg.lastTestOk) return@runCatching false
                    val sec = SecureCredentialStore(getApplication()).loadTranslationSecrets()
                    TranslationHelpers.isTranslationAvailable(cfg, sec.apiKey)
                }.getOrDefault(false)
            }
            _uiState.update { it.copy(translationAvailable = available) }
        }
    }

    fun dismissTranslationCard() {
        val prevId = activeTranslationRequestId
        activeTranslationRequestId = null
        translationJob?.cancel()
        translationJob = null
        if (prevId != null) {
            runCatching { ReaderCoreHolder.engine().cancelTranslation(prevId) }
        }
        _uiState.update { it.copy(translationCard = null) }
    }

    fun translateSelection(
        text: String,
        isPdf: Boolean,
        normX: Float = 0.5f,
        normTop: Float = 0.45f,
        normBottom: Float = 0.55f,
    ) {
        val bookId = _uiState.value.book?.bookId ?: return
        val prevId = activeTranslationRequestId
        translationJob?.cancel()
        if (prevId != null) {
            runCatching { ReaderCoreHolder.engine().cancelTranslation(prevId) }
        }

        translationRequestCounter += 1L
        val reqId = "tr-${translationRequestCounter}-${UUID.randomUUID()}"
        activeTranslationRequestId = reqId

        _uiState.update {
            it.copy(
                quickHighlightMenu = null,
                footnotePopup = null,
                translationCard = TranslationCardState(
                    requestId = reqId,
                    sourceText = text,
                    isPdf = isPdf,
                    targetLang = it.translationCard?.targetLang ?: "zh-Hans",
                    isLoading = true,
                    anchorX = normX,
                    anchorTopY = normTop,
                    anchorBottomY = normBottom,
                ),
            )
        }

        translationJob = viewModelScope.launch {
            try {
                val (bookLang, secDto) = withContext(Dispatchers.IO) {
                    val engine = ReaderCoreHolder.engine()
                    val bLang = runCatching { engine.translationGetBookLang(bookId) }.getOrNull()
                        ?: runCatching { engine.translationLoadConfig().defaultTargetLang }.getOrNull()
                        ?: "zh-Hans"
                    val sec = SecureCredentialStore(getApplication()).loadTranslationSecrets()
                    val dto = TranslationSecretsDto(
                        apiKey = sec.apiKey,
                        extraHeaders = sec.extraHeaders.map { TranslationHeaderDto(it.name, it.value) },
                    )
                    bLang to dto
                }
                if (activeTranslationRequestId != reqId) return@launch
                _uiState.update { state ->
                    state.copy(
                        translationCard = state.translationCard?.takeIf { it.requestId == reqId }
                            ?.copy(targetLang = bookLang),
                    )
                }

                val res = ReaderCoreHolder.engine().translateSelection(reqId, bookId, text, isPdf, secDto)
                if (activeTranslationRequestId != reqId) return@launch
                _uiState.update { state ->
                    state.copy(
                        translationCard = state.translationCard?.takeIf { it.requestId == reqId }?.copy(
                            isLoading = false,
                            translatedText = res.text,
                            targetLang = res.targetLang,
                            errorMessage = null,
                        ),
                    )
                }
            } catch (t: Throwable) {
                if (activeTranslationRequestId != reqId) return@launch
                val msg = mapTranslationErrorMessage(t)
                _uiState.update { state ->
                    state.copy(
                        translationCard = state.translationCard?.takeIf { it.requestId == reqId }?.copy(
                            isLoading = false,
                            errorMessage = msg,
                        ),
                    )
                }
            }
        }
    }

    fun translateChangingLang(newTargetLang: String) {
        val card = _uiState.value.translationCard ?: return
        val bookId = _uiState.value.book?.bookId ?: return
        val prevId = activeTranslationRequestId
        translationJob?.cancel()
        if (prevId != null) {
            runCatching { ReaderCoreHolder.engine().cancelTranslation(prevId) }
        }

        translationRequestCounter += 1L
        val reqId = "tr-${translationRequestCounter}-${UUID.randomUUID()}"
        activeTranslationRequestId = reqId

        _uiState.update { state ->
            state.copy(
                translationCard = card.copy(
                    requestId = reqId,
                    targetLang = newTargetLang,
                    isLoading = true,
                    translatedText = null,
                    errorMessage = null,
                ),
            )
        }

        translationJob = viewModelScope.launch {
            try {
                val secDto = withContext(Dispatchers.IO) {
                    val sec = SecureCredentialStore(getApplication()).loadTranslationSecrets()
                    TranslationSecretsDto(
                        apiKey = sec.apiKey,
                        extraHeaders = sec.extraHeaders.map { TranslationHeaderDto(it.name, it.value) },
                    )
                }
                val res = ReaderCoreHolder.engine().translateAndSetBookLang(
                    reqId,
                    bookId,
                    card.sourceText,
                    card.isPdf,
                    newTargetLang,
                    secDto,
                )
                if (activeTranslationRequestId != reqId) return@launch
                _uiState.update { state ->
                    state.copy(
                        translationCard = state.translationCard?.takeIf { it.requestId == reqId }?.copy(
                            isLoading = false,
                            translatedText = res.text,
                            targetLang = res.targetLang,
                            errorMessage = null,
                        ),
                    )
                }
                CloudSyncActions.triggerDebouncedBookStateSync(getApplication(), bookId)
            } catch (t: Throwable) {
                if (activeTranslationRequestId != reqId) return@launch
                val msg = mapTranslationErrorMessage(t)
                _uiState.update { state ->
                    state.copy(
                        translationCard = state.translationCard?.takeIf { it.requestId == reqId }?.copy(
                            isLoading = false,
                            errorMessage = msg,
                        ),
                    )
                }
            }
        }
    }

    fun retryTranslation() {
        val card = _uiState.value.translationCard ?: return
        if (_uiState.value.isOffline) return
        translateSelection(
            text = card.sourceText,
            isPdf = card.isPdf,
            normX = card.anchorX,
            normTop = card.anchorTopY,
            normBottom = card.anchorBottomY,
        )
    }

    private fun mapTranslationErrorMessage(t: Throwable): String = when (TranslationHelpers.mapErrorCode(t)) {
        "invalidInput" -> str(R.string.translation_err_invalid_input)
        "auth" -> str(R.string.translation_err_auth)
        "quota" -> str(R.string.translation_err_quota)
        "modelNotFound" -> str(R.string.translation_err_model)
        "badResponse" -> str(R.string.translation_err_bad_response)
        "timeout" -> str(R.string.translation_err_timeout)
        "notConfigured" -> str(R.string.translation_err_not_configured)
        else -> str(R.string.translation_err_network)
    }

    fun showFullscreenImage(url: String) {
        _uiState.update { it.copy(fullscreenImageUrl = url) }
    }

    fun dismissFullscreenImage() {
        _uiState.update { it.copy(fullscreenImageUrl = null) }
    }

    fun reloadCurrentSectionAtLocator() {
        _uiState.update {
            if (it.book == null) {
                it
            } else {
                it.copy(
                    pendingWebAnchor = it.currentLocator.ifBlank { "char:0" },
                    contentRevision = it.contentRevision + 1,
                )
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

    private fun recordUserNavigation() {
        userNavigatedSinceOpen = true
        lastUserNavElapsedMs = SystemClock.elapsedRealtime()
    }

    fun markUserNavigated() {
        recordUserNavigation()
        _uiState.update { if (it.quickHighlightMenu != null) it.copy(quickHighlightMenu = null) else it }
    }

    private fun scheduleDeferredOpenBookStateSync(
        bookId: String,
        isPdf: Boolean,
        initialSection: Int,
        initialLocator: String,
        initialPdfPage: Int,
        sessionToken: Int,
    ) {
        deferredSyncFallbackJob?.cancel()
        pendingDeferredSync = DeferredBookSyncParams(
            bookId = bookId,
            isPdf = isPdf,
            initialSection = initialSection,
            initialLocator = initialLocator,
            initialPdfPage = initialPdfPage,
            sessionToken = sessionToken,
        )
        deferredSyncFallbackJob = viewModelScope.launch {
            delay(1_500L)
            triggerPendingOpenBookStateSync(expectedToken = sessionToken)
        }
    }

    fun notifyFirstPaintReady() {
        deferredSyncFallbackJob?.cancel()
        deferredSyncFallbackJob = null
        triggerPendingOpenBookStateSync(expectedToken = openSessionToken)
    }

    private fun triggerPendingOpenBookStateSync(expectedToken: Int) {
        val params = pendingDeferredSync ?: return
        if (openSessionToken != expectedToken) return
        pendingDeferredSync = null
        startOpenBookStateSync(
            bookId = params.bookId,
            isPdf = params.isPdf,
            initialSection = params.initialSection,
            initialLocator = params.initialLocator,
            initialPdfPage = params.initialPdfPage,
            sessionToken = params.sessionToken,
        )
    }

    private fun startOpenBookStateSync(
        bookId: String,
        isPdf: Boolean,
        initialSection: Int,
        initialLocator: String,
        initialPdfPage: Int,
        sessionToken: Int,
    ) {
        bookStateSyncJob?.cancel()
        isInitialBookSyncInFlight = true
        lastBookStateSyncElapsedMs = SystemClock.elapsedRealtime()
        bookStateSyncJob = viewModelScope.launch {
            try {
                val capturedConvSeq = chineseConversionEditSeq
                val capturedCropSeq = pdfCropEditSeq
                val outcome = CloudSyncActions.syncBookStateIfEnabled(getApplication(), bookId)
                if (openSessionToken != sessionToken || _uiState.value.book?.bookId != bookId) {
                    return@launch
                }
                if (outcome != null && outcome.statesDownloaded.toInt() > 0) {
                    refreshNotes(bookId)
                    if (!isPdf && chineseConversionEditSeq == capturedConvSeq) {
                        val syncedConv = withContext(Dispatchers.IO) {
                            runCatching { ReaderCoreHolder.engine().getBookChineseConversion(bookId) }.getOrNull()
                        }
                        if (syncedConv != null &&
                            openSessionToken == sessionToken &&
                            _uiState.value.book?.bookId == bookId &&
                            chineseConversionEditSeq == capturedConvSeq &&
                            syncedConv != _uiState.value.settings.chineseConversion
                        ) {
                            _uiState.update { state ->
                                val secCount = state.book?.let { sectionCountFor(it, state.epubSpine, state.toc) } ?: 1
                                state.copy(
                                    settings = state.settings.copy(chineseConversion = syncedConv),
                                    observedSectionPages = emptyMap(),
                                    exactSectionPages = null,
                                    exactPaginationLayoutKey = null,
                                    isExactPaginationReady = secCount <= 1,
                                    pendingWebAnchor = state.currentLocator.ifBlank { "char:0" },
                                )
                            }
                            refreshTocForChineseConversion(bookId, syncedConv)
                        }
                    }
                    if (isPdf && pdfCropEditSeq == capturedCropSeq) {
                        val (syncedPag, syncedScr) = withContext(Dispatchers.IO) {
                            val engine = ReaderCoreHolder.engine()
                            val pag = runCatching { engine.getBookPdfCrop(bookId, false) }.getOrNull()?.toLocal()
                            val scr = runCatching { engine.getBookPdfCrop(bookId, true) }.getOrNull()?.toLocal()
                            pag to scr
                        }
                        if (openSessionToken == sessionToken &&
                            _uiState.value.book?.bookId == bookId &&
                            pdfCropEditSeq == capturedCropSeq
                        ) {
                            val appCtx = getApplication<Application>()
                            if (syncedPag != null) {
                                PdfCropStore.save(appCtx, bookId, isScrolled = false, syncedPag)
                            }
                            if (syncedScr != null) {
                                PdfCropStore.save(appCtx, bookId, isScrolled = true, syncedScr)
                            }
                            _uiState.update { state ->
                                state.copy(
                                    pdfCropPaginated = syncedPag ?: state.pdfCropPaginated,
                                    pdfCropScrolled = syncedScr ?: state.pdfCropScrolled,
                                )
                            }
                        }
                    }
                    val liveTts = TtsPlayer.state.value
                    val ttsDriving = liveTts.active && liveTts.bookId == bookId
                    if (!userNavigatedSinceOpen && !ttsDriving) {
                        val syncedProgress = withContext(Dispatchers.IO) {
                            runCatching { ReaderCoreHolder.engine().getProgress(bookId) }.getOrNull()
                        }
                        if (syncedProgress != null &&
                            openSessionToken == sessionToken &&
                            _uiState.value.book?.bookId == bookId &&
                            !userNavigatedSinceOpen
                        ) {
                            val currentState = _uiState.value
                            if (isPdf) {
                                val pdfTot = currentState.pdfPageCount.coerceAtLeast(1)
                                val rawPage = syncedProgress.locator
                                    .removePrefix("page:")
                                    .toIntOrNull()
                                    ?: (syncedProgress.pageCurrent.toInt() - 1)
                                val targetPage = rawPage.coerceIn(0, (pdfTot - 1).coerceAtLeast(0))
                                if (targetPage != initialPdfPage) {
                                    saveProgressJob?.cancel()
                                    val frac = if (pdfTot <= 1) 0.0 else targetPage.toDouble() / (pdfTot - 1).toDouble()
                                    _uiState.update {
                                        it.copy(
                                            pdfPageIndex = targetPage,
                                            pageCurrent = targetPage + 1,
                                            pageTotal = pdfTot,
                                            overallFraction = frac.coerceIn(0.0, 1.0),
                                            currentLocator = "page:$targetPage",
                                        )
                                    }
                                }
                            } else {
                                val currentBook = currentState.book
                                if (currentBook != null) {
                                    val secTotal = sectionCountFor(currentBook, currentState.epubSpine, currentState.toc)
                                    val targetSec = syncedProgress.sectionIndex.toInt().coerceIn(0, (secTotal - 1).coerceAtLeast(0))
                                    val targetLoc = syncedProgress.locator.ifBlank { "char:0" }
                                    if (targetSec != initialSection || targetLoc != initialLocator) {
                                        saveProgressJob?.cancel()
                                        val exact = currentState.exactSectionPages
                                        val est = if (exact != null && currentState.sectionWeights.isNotEmpty()) {
                                            estimateWholeBookPagination(
                                                sectionWeights = currentState.sectionWeights,
                                                observedSectionPages = currentState.observedSectionPages,
                                                currentSection = targetSec,
                                                chapterPageCurrent = 1,
                                                chapterPageTotal = exact.getOrNull(targetSec) ?: 1,
                                                exactSectionPages = exact,
                                            )
                                        } else {
                                            null
                                        }
                                        _uiState.update {
                                            it.copy(
                                                sectionIndex = targetSec,
                                                currentLocator = targetLoc,
                                                pendingWebAnchor = targetLoc,
                                                overallFraction = syncedProgress.fraction.coerceIn(0.0, 1.0),
                                                pageCurrent = est?.pageCurrent ?: it.pageCurrent,
                                                pageTotal = est?.pageTotal ?: it.pageTotal,
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            } finally {
                if (openSessionToken == sessionToken) {
                    isInitialBookSyncInFlight = false
                    if (userNavigatedSinceOpen) {
                        scheduleProgressSave()
                    }
                }
            }
        }
    }

    private fun scheduleProgressSave() {
        // Passive WebView render, exact pagination measurement, layout/font/image relayout, and
        // applying remote synced progress must never write saveProgress() or bump updated_at.
        if (!shouldScheduleProgressSave(userNavigatedSinceOpen)) {
            return
        }
        saveProgressJob?.cancel()
        saveProgressJob = viewModelScope.launch {
            delay(600)
            persistCurrentProgress()
            scheduleLowFreqProgressCloudSync()
        }
    }

    private fun scheduleLowFreqProgressCloudSync() {
        if (!userNavigatedSinceOpen) return
        val bookId = _uiState.value.book?.bookId ?: return
        val now = SystemClock.elapsedRealtime()
        if (lastProgressCloudSyncElapsedMs < 0L) {
            lastProgressCloudSyncElapsedMs = now
        }
        val appCtx = getApplication<Application>()
        if (now - lastProgressCloudSyncElapsedMs >= 60_000L) {
            periodicProgressSyncJob?.cancel()
            periodicProgressSyncJob = null
            lastProgressCloudSyncElapsedMs = now
            CloudSyncActions.triggerDebouncedBookStateSync(appCtx, bookId)
            return
        }
        periodicProgressSyncJob?.cancel()
        periodicProgressSyncJob = viewModelScope.launch {
            delay(20_000L)
            if (!userNavigatedSinceOpen || _uiState.value.book?.bookId != bookId) return@launch
            lastProgressCloudSyncElapsedMs = SystemClock.elapsedRealtime()
            CloudSyncActions.triggerDebouncedBookStateSync(appCtx, bookId)
        }
    }

    fun resumeBookStateSync() {
        val state = _uiState.value
        val book = state.book ?: return
        if (state.isLoading ||
            isInitialBookSyncInFlight ||
            pendingDeferredSync != null ||
            userNavigatedSinceOpen ||
            bookStateSyncJob?.isActive == true
        ) {
            return
        }
        val now = SystemClock.elapsedRealtime()
        if (lastBookStateSyncElapsedMs >= 0L && now - lastBookStateSyncElapsedMs < 3_000L) {
            return
        }
        startOpenBookStateSync(
            bookId = book.bookId,
            isPdf = book.format.equals("PDF", ignoreCase = true),
            initialSection = state.sectionIndex,
            initialLocator = state.currentLocator,
            initialPdfPage = state.pdfPageIndex,
            sessionToken = openSessionToken,
        )
    }

    private fun enqueueFlushedProgress(
        book: BookSummaryDto,
        state: ReaderUiState,
        onSaved: (() -> Unit)?,
        onSynced: (() -> Unit)?,
    ) {
        userNavigatedSinceOpen = false
        val isPdf = book.format.equals("PDF", ignoreCase = true)
        val secIdx = if (isPdf) 0u else state.sectionIndex.toUInt()
        val loc = state.currentLocator
        val frac = state.overallFraction
        val cur = state.pageCurrent.toUInt()
        val tot = state.pageTotal.toUInt()
        lastFlushedSection = secIdx.toInt()
        lastFlushedLocator = loc
        val appCtx = getApplication<Application>()
        BookProgressPersistenceCoordinator.shared.enqueueSave(book.bookId) {
            runCatching {
                ReaderCoreHolder.engine().saveProgress(book.bookId, secIdx, loc, frac, cur, tot)
            }
            if (onSaved != null) {
                withContext(Dispatchers.Main.immediate) {
                    onSaved()
                }
            }
            CloudSyncActions.triggerBookStateSync(appCtx, book.bookId, onSynced = onSynced)
        }
    }

    /**
     * Non-destructive progress save & cloud sync used when the Activity pauses without necessarily closing.
     */
    fun flushProgressOnPause(
        onSaved: (() -> Unit)? = null,
        onSynced: (() -> Unit)? = null,
    ) {
        saveProgressJob?.cancel()
        periodicProgressSyncJob?.cancel()
        periodicProgressSyncJob = null
        if (!userNavigatedSinceOpen) return
        val state = _uiState.value
        val book = state.book ?: return
        lastProgressCloudSyncElapsedMs = SystemClock.elapsedRealtime()
        enqueueFlushedProgress(book = book, state = state, onSaved = onSaved, onSynced = onSynced)
    }

    fun flushProgress(
        onSaved: (() -> Unit)? = null,
        onSynced: (() -> Unit)? = null,
    ) {
        saveProgressJob?.cancel()
        periodicProgressSyncJob?.cancel()
        periodicProgressSyncJob = null
        lastProgressCloudSyncElapsedMs = SystemClock.elapsedRealtime()
        secondaryLoadJob?.cancel()
        secondaryLoadJob = null
        deferredSyncFallbackJob?.cancel()
        deferredSyncFallbackJob = null
        pendingDeferredSync = null
        bookStateSyncJob?.cancel()
        bookStateSyncJob = null
        isInitialBookSyncInFlight = false
        if (!userNavigatedSinceOpen) {
            onSaved?.invoke()
            return
        }
        val state = _uiState.value
        val book = state.book ?: run {
            onSaved?.invoke()
            return
        }
        enqueueFlushedProgress(book = book, state = state, onSaved = onSaved, onSynced = onSynced)
    }

    private suspend fun persistCurrentProgress() {
        if (!userNavigatedSinceOpen) return
        val state = _uiState.value
        val book = state.book ?: return
        val isPdf = book.format.equals("PDF", ignoreCase = true)
        val secIdx = if (isPdf) 0u else state.sectionIndex.toUInt()
        val loc = state.currentLocator
        val frac = state.overallFraction
        val cur = state.pageCurrent.toUInt()
        val tot = state.pageTotal.toUInt()
        val saveJob = BookProgressPersistenceCoordinator.shared.enqueueSave(book.bookId) {
            runCatching {
                ReaderCoreHolder.engine().saveProgress(
                    bookId = book.bookId,
                    sectionIndex = secIdx,
                    locator = loc,
                    fraction = frac,
                    pageCurrent = cur,
                    pageTotal = tot,
                )
            }
        }
        saveJob.join()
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

private data class CriticalOpenPayload(
    val settings: ViewSettingsState,
    val epubSpine: List<String>,
    val criticalToc: List<TocItemDto>,
    val pdfCropPaginated: PdfCropInsets,
    val pdfCropScrolled: PdfCropInsets,
    val progressSection: Int,
    val progressLocator: String,
    val progressFraction: Double,
    val progressPageCur: Int,
    val progressPageTotal: Int,
)

private data class SecondaryOpenPayload(
    val freshBook: BookSummaryDto?,
    val hasBookOverride: Boolean,
    val toc: List<TocItemDto>?,
    val sectionWeights: List<Long>,
    val notes: List<BookNoteDto>,
    val txtEncoding: String?,
    val txtCustomRegex: String?,
)

private data class ReopenBookPayload(
    val hasOverride: Boolean,
    val settings: ViewSettingsState,
    val progress: uniffi.reader_ffi.BookProgressDto?,
    val notes: List<BookNoteDto>,
    val pdfCropPaginated: PdfCropInsets,
    val pdfCropScrolled: PdfCropInsets,
)
