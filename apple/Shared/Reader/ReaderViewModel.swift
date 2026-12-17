import Foundation
import Network

struct JumpSnapshot: Equatable {
    var sectionIndex: Int
    var pdfPageIndex: Int
    var locator: String
    var fraction: Double
    var label: String
    var createdAt: Date = Date()
}

private let undoJumpMaxPageTurns = 3
private let undoJumpTimeoutSec: TimeInterval = 120

struct FootnotePopupState: Equatable {
    var title: String
    var body: String
    var anchorX: Float
    var anchorTopY: Float
    var anchorBottomY: Float
}

struct TranslationCardState: Equatable {
    var requestId: String
    var sourceText: String
    var isPdf: Bool
    var targetLang: String
    var isLoading: Bool = true
    var translatedText: String? = nil
    var errorMessage: String? = nil
    var anchorX: Float = 0.5
    var anchorTopY: Float = 0.45
    var anchorBottomY: Float = 0.55
}

struct NoteEditorContext: Identifiable {
    let id = UUID()
    var selection: SelectionPayload?
    var existingNote: BookNoteDto?
    var isPageNote: Bool = false
}

struct QuickHighlightMenuState {
    var note: BookNoteDto
    var anchorX: Float
    var topY: Float
    var bottomY: Float
}

func shouldScheduleProgressSave(userNavigatedSinceOpen: Bool) -> Bool {
    userNavigatedSinceOpen
}

func shouldRestoreUserNavigationAfterResignActive(
    lastUserNavUptime: TimeInterval?,
    now: TimeInterval,
    windowSeconds: TimeInterval = 1.5
) -> Bool {
    guard let lastUserNavUptime else { return false }
    let elapsed = now - lastUserNavUptime
    return elapsed >= 0 && elapsed < windowSeconds
}

/// Serializes per-book SQLite progress writes and lets reopen / termination await any
/// in-flight save so a fast close-and-reopen cannot read stale progress.
final class BookProgressPersistenceCoordinator: @unchecked Sendable {
    static let shared = BookProgressPersistenceCoordinator()

    private struct Entry {
        let id: UInt64
        let task: Task<Void, Never>
    }

    private let lock = NSLock()
    private var nextId: UInt64 = 0
    private var entries: [String: Entry] = [:]

    init() {}

    @discardableResult
    func enqueueSave(
        bookId: String,
        operation: @escaping @Sendable () async -> Void
    ) -> Task<Void, Never> {
        lock.lock()
        let previous = entries[bookId]?.task
        nextId &+= 1
        let entryId = nextId
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            _ = await previous?.value
            await operation()
            self?.clearIfCurrent(bookId: bookId, entryId: entryId)
        }
        entries[bookId] = Entry(id: entryId, task: task)
        lock.unlock()
        return task
    }

    func awaitPendingSaves(for bookId: String) async {
        while true {
            lock.lock()
            let pending = entries[bookId]?.task
            lock.unlock()
            guard let pending else { return }
            await pending.value
        }
    }

    func awaitAllPendingSaves() async {
        while true {
            lock.lock()
            let pending = entries.values.map(\.task)
            lock.unlock()
            if pending.isEmpty { return }
            for task in pending {
                await task.value
            }
        }
    }

    private func clearIfCurrent(bookId: String, entryId: UInt64) {
        lock.lock()
        if entries[bookId]?.id == entryId {
            entries.removeValue(forKey: bookId)
        }
        lock.unlock()
    }
}

@MainActor
final class ReaderViewModel: ObservableObject {
    @Published var book: BookSummaryDto? = nil
    @Published var toc: [TocItemDto] = []
    @Published var epubSpine: [String] = []
    @Published var sectionWeights: [Int64] = []
    @Published var observedSectionPages: [Int: Int] = [:]
    @Published var exactSectionPages: [Int]? = nil
    var exactPaginationLayoutKey: String? = nil
    @Published var isExactPaginationReady: Bool = false
    @Published var notes: [BookNoteDto] = []
    /// Marker lexicon JSON forwarded to the WebView / PDF renderer.
    @Published var vocabLexiconJson: String = "[]"
    /// Non-nil only when the current selection may be collected.
    @Published var vocabCollectible: VocabCollectibleDto?
    /// Lemma whose detail sheet is open.
    @Published var vocabDetailLemma: String?
    /// Vocabulary markers for PDF pages, keyed by page index.
    @Published var pdfVocabMarksByPage: [Int: [PdfVocabMarkDto]] = [:]
    /// Page-scoped cache so turning back to a page paints at once.
    private var pdfMarkCache: [String: [PdfVocabMarkDto]] = [:]

    /// Crop insets participate in the cache key because rects are normalized
    /// against the cropped page.
    private func pdfCropKey() -> String {
        let c = pdfCropPaginated
        return "\(c.top),\(c.bottom),\(c.left),\(c.right)"
    }
    @Published var txtEncoding: String = "UTF-8"
    @Published var txtCustomRegex: String? = nil
    @Published var isTablet: Bool = ReaderEngineHolder.isTabletLike
    @Published var settings: ViewSettingsState = ViewSettingsState()
    @Published var hasBookOverride: Bool = false

    @Published var sectionIndex: Int = 0
    @Published var chapterPageCurrent: Int = 1
    @Published var chapterPageTotal: Int = 1
    @Published var pageCurrent: Int = 1
    @Published var pageTotal: Int = 1
    @Published var overallFraction: Double = 0.0
    @Published var currentLocator: String = "char:0"
    @Published var pendingWebAnchor: String? = nil
    @Published var pendingSearchQuery: String? = nil

    @Published var pdfPageIndex: Int = 0
    @Published var pdfPageCount: Int = 1
    @Published var pdfFitWidth: Bool = true
    @Published var pdfKeepCoverSpread: Bool = true
    @Published var pdfCropPaginated: PdfCropInsets = .zero
    @Published var showPdfCropEditor: Bool = false
    @Published var contentRevision: Int = 0

    var activePdfCrop: PdfCropInsets {
        pdfCropPaginated
    }

    private static let defaultHighlightColorKey = "reader.defaultHighlightColor"

    private static func loadDefaultHighlightColor() -> String {
        if let saved = UserDefaults.standard.string(forKey: defaultHighlightColorKey),
           HIGHLIGHT_COLORS.contains(where: { $0.id == saved }) {
            return saved
        }
        return "yellow"
    }

    @Published var isLoading: Bool = true
    @Published var errorMessage: String? = nil
    @Published var showHud: Bool = false {
        didSet { if showHud { quickHighlightMenu = nil } }
    }
    @Published var showToc: Bool = false {
        didSet { if showToc { quickHighlightMenu = nil } }
    }
    @Published var showSettings: Bool = false {
        didSet { if showSettings { quickHighlightMenu = nil } }
    }
    @Published var showSearch: Bool = false {
        didSet { if showSearch { quickHighlightMenu = nil } }
    }
    @Published var showNotes: Bool = false {
        didSet { if showNotes { quickHighlightMenu = nil } }
    }
    @Published var undoSnapshot: JumpSnapshot? = nil

    @Published var hasTextSelection: Bool = false {
        didSet {
            if !hasTextSelection && showSelectionMenu {
                showSelectionMenu = false
            }
        }
    }
    @Published var showSelectionMenu: Bool = false
    @Published var selectionAnchorX: Float = 0.5
    @Published var selectionTopY: Float = 0.0
    @Published var selectionBottomY: Float = 0.0
    @Published var selectionMenuAnchorX: Float = 0.5
    @Published var selectionMenuAnchorY: Float = 0.5
    @Published var defaultHighlightColor: String = ReaderViewModel.loadDefaultHighlightColor()
    @Published var quickHighlightMenu: QuickHighlightMenuState? = nil
    @Published var pendingNoteEdit: NoteEditorContext? = nil {
        didSet { if pendingNoteEdit != nil { quickHighlightMenu = nil } }
    }
    @Published var footnotePopup: FootnotePopupState? = nil
    @Published var translationAvailable: Bool = false
    @Published var isOffline: Bool = false
    @Published var translationCard: TranslationCardState? = nil
    @Published var fullscreenImageUrl: String? = nil

    @Published var searchQuery: String = ""
    @Published var searchResults: [SearchHitDto] = []
    @Published var isSearching: Bool = false
    @Published var snackbarMessage: String? = nil

    var isTtsPanelPresented: Bool = false
    var isPdfTwoPageSpread: Bool = false

    private var initializedBookId: String? = nil
    private var saveProgressTask: Task<Void, Never>? = nil
    private var periodicProgressSyncTask: Task<Void, Never>? = nil
    private var lastProgressCloudSyncUptime: TimeInterval? = nil
    private var secondaryLoadTask: Task<Void, Never>? = nil
    private var deferredSyncFallbackTask: Task<Void, Never>? = nil
    private var bookStateSyncTask: Task<Void, Never>? = nil
    private var openSessionToken: Int = 0
    private var isInitialBookSyncInFlight: Bool = false
    private var userNavigatedSinceOpen: Bool = false
    private var lastUserNavUptime: TimeInterval? = nil
    private var lastFlushedSection: Int? = nil
    private var lastFlushedLocator: String? = nil
    private var lastBookStateSyncUptime: TimeInterval? = nil
    private var searchTask: Task<Void, Never>? = nil
    private var quickHighlightDbTask: Task<Void, Never>? = nil
    private var undoExpiryTask: Task<Void, Never>? = nil
    private var undoAwaitingLanding: Bool = false
    private var undoLastTrackedPageKey: String? = nil
    private var undoPageTurnsSinceJump: Int = 0
    private var chineseConversionEditSeq: Int = 0
    private var pdfCropEditSeq: Int = 0
    private var notesEditSeq: Int = 0
    private var translationRequestCounter: UInt64 = 0
    private var activeTranslationRequestId: String? = nil
    private var translationTask: Task<Void, Never>? = nil
    private let pathMonitor = NWPathMonitor()

    init() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let offline = (path.status != .satisfied)
            Task { @MainActor [weak self] in
                self?.isOffline = offline
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "com.eidnoat.reader.translation.net"))
    }

    deinit {
        pathMonitor.cancel()
    }

    private struct DeferredBookSyncParams {
        let bookId: String
        let isPdf: Bool
        let initialSection: Int
        let initialLocator: String
        let initialPdfPage: Int
        let sessionToken: Int
    }
    private var pendingDeferredSync: DeferredBookSyncParams? = nil

    private func loadBookPdfCrop(engine: ReaderEngine, bookId: String, isScrolled: Bool) -> PdfCropInsets {
        if let dto = try? engine.getBookPdfCrop(bookId: bookId, isScrolled: isScrolled) {
            return PdfCropInsets(top: dto.top, bottom: dto.bottom, left: dto.left, right: dto.right).clamped()
        }
        let legacy = PdfCropStore.load(bookId: bookId, isScrolled: isScrolled)
        if !legacy.isEmpty {
            try? engine.migrateBookPdfCrop(
                bookId: bookId,
                isScrolled: isScrolled,
                crop: PdfCropInsetsDto(top: legacy.top, bottom: legacy.bottom, left: legacy.left, right: legacy.right)
            )
        }
        return legacy
    }

    func openBook(
        _ initialBook: BookSummaryDto,
        isTablet: Bool,
        activeTtsSection: Int? = nil,
        initialSettings: ViewSettingsState? = nil
    ) {
        // Always start reading cleanly without lingering HUD bars or sheets from a previous session.
        showHud = false
        showSettings = false
        showToc = false
        showSearch = false
        showNotes = false
        hasTextSelection = false
        pendingNoteEdit = nil
        footnotePopup = nil
        translationCard = nil
        fullscreenImageUrl = nil
        undoSnapshot = nil
        snackbarMessage = nil

        self.isTablet = isTablet
        openSessionToken += 1
        let sessionToken = openSessionToken
        secondaryLoadTask?.cancel()
        secondaryLoadTask = nil
        deferredSyncFallbackTask?.cancel()
        deferredSyncFallbackTask = nil
        pendingDeferredSync = nil
        bookStateSyncTask?.cancel()
        bookStateSyncTask = nil
        isInitialBookSyncInFlight = false
        userNavigatedSinceOpen = false
        dismissTranslationCard()
        refreshTranslationAvailability()
        lastUserNavUptime = nil
        lastFlushedSection = nil
        lastFlushedLocator = nil
        let liveTts = AppleTtsPlayer.shared.state
        let resolvedTtsSec = activeTtsSection ?? ((liveTts.active && liveTts.bookId == initialBook.bookId) ? liveTts.section : nil)

        if initializedBookId == initialBook.bookId {
            Task {
                await BookProgressPersistenceCoordinator.shared.awaitPendingSaves(for: initialBook.bookId)
                guard self.openSessionToken == sessionToken else { return }
                guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
                let hasOverride = (try? engine.hasBookViewSettings(bookId: initialBook.bookId)) ?? false
                let parsedSettings = (try? ViewSettingsState.fromJson(engine.getViewSettingsJson(isTablet: isTablet, bookId: initialBook.bookId))) ?? self.settings
                let progress = try? await engine.getProgress(bookId: initialBook.bookId)
                let refreshedNotes = (try? await engine.listNotes(bookId: initialBook.bookId)) ?? []
                guard self.openSessionToken == sessionToken else { return }

                let isPdf = initialBook.format.caseInsensitiveCompare("PDF") == .orderedSame
                let cropPaginated = isPdf ? self.loadBookPdfCrop(engine: engine, bookId: initialBook.bookId, isScrolled: false) : .zero
                let cropScrolled = isPdf ? self.loadBookPdfCrop(engine: engine, bookId: initialBook.bookId, isScrolled: true) : .zero
                let secTotal = sectionCountFor(initialBook, spine: self.epubSpine, toc: self.toc)
                let nextSec = isPdf ? 0 : min(max(0, resolvedTtsSec ?? Int(progress?.sectionIndex ?? 0)), max(0, secTotal - 1))
                let anchor: String? = isPdf ? nil : (resolvedTtsSec != nil ? "char:0" : (progress?.locator.isEmpty == false ? progress?.locator : "char:0"))
                let pdfTot = max(1, self.pdfPageCount)
                let nextPdfPage: Int = {
                    guard isPdf else { return 0 }
                    let raw = resolvedTtsSec ?? progress?.locator.replacingOccurrences(of: "page:", with: "").toInt ?? 0
                    return min(max(0, raw), max(0, pdfTot - 1))
                }()

                let currentExact: [Int]? = (!isPdf && self.settings == parsedSettings) ? self.exactSectionPages : nil
                let reopenEst: WholeBookPagination? = (!isPdf && !self.sectionWeights.isEmpty)
                    ? estimateWholeBookPagination(
                        sectionWeights: self.sectionWeights,
                        observedSectionPages: [:],
                        currentSection: nextSec,
                        chapterPageCurrent: 1,
                        chapterPageTotal: 1,
                        exactSectionPages: currentExact
                    )
                    : nil

                let prevConv = self.settings.chineseConversion
                self.hasBookOverride = hasOverride
                if self.settings != parsedSettings {
                    self.observedSectionPages = [:]
                }
                self.settings = parsedSettings
                self.notes = refreshedNotes
                self.sectionIndex = nextSec
                self.pdfPageIndex = nextPdfPage
                self.pdfCropPaginated = cropPaginated
                self.exactSectionPages = isPdf ? nil : currentExact
                self.isExactPaginationReady = isPdf || secTotal <= 1 || currentExact != nil
                if isPdf {
                    self.pageCurrent = nextPdfPage + 1
                    self.pageTotal = pdfTot
                } else if let currentExact, let reopenEst {
                    _ = currentExact
                    self.pageCurrent = reopenEst.pageCurrent
                    self.pageTotal = reopenEst.pageTotal
                } else {
                    self.pageCurrent = 1
                    self.pageTotal = 0
                }
                self.overallFraction = progress?.fraction ?? reopenEst?.overallFraction ?? 0.0
                self.currentLocator = anchor ?? "page:\(nextPdfPage)"
                self.pendingWebAnchor = anchor
                if !isPdf && parsedSettings.chineseConversion != prevConv {
                    self.refreshTocForChineseConversion(bookId: initialBook.bookId, chineseMode: parsedSettings.chineseConversion)
                }
                self.scheduleDeferredOpenBookStateSync(
                    bookId: initialBook.bookId,
                    isPdf: isPdf,
                    initialSection: nextSec,
                    initialLocator: anchor ?? "page:\(nextPdfPage)",
                    initialPdfPage: nextPdfPage,
                    sessionToken: sessionToken
                )
            }
            return
        }

        initializedBookId = initialBook.bookId
        book = initialBook
        isLoading = true
        errorMessage = nil
        hasTextSelection = false

        Task {
            do {
                let engine = try ReaderEngineHolder.shared.engine()
                let parsedSettings: ViewSettingsState = try {
                    if let initialSettings { return initialSettings }
                    let settingsJson = try engine.getViewSettingsJson(isTablet: isTablet, bookId: initialBook.bookId)
                    return ViewSettingsState.fromJson(settingsJson)
                }()
                let isEpub = initialBook.format.caseInsensitiveCompare("EPUB") == .orderedSame
                let isTxt = initialBook.format.caseInsensitiveCompare("TXT") == .orderedSame
                let isPdf = initialBook.format.caseInsensitiveCompare("PDF") == .orderedSame
                let needCriticalToc = isTxt && (initialBook.pageCount == nil || initialBook.pageCount == 0)

                await BookProgressPersistenceCoordinator.shared.awaitPendingSaves(for: initialBook.bookId)
                guard self.openSessionToken == sessionToken else { return }

                async let progressTask = try? await engine.getProgress(bookId: initialBook.bookId)
                async let spineTask: [String] = isEpub
                    ? ((try? await engine.getEpubSpine(bookId: initialBook.bookId)) ?? [])
                    : []
                async let criticalTocTask: [TocItemDto] = needCriticalToc
                    ? ((try? await engine.getBookTocWithConv(bookId: initialBook.bookId, chineseMode: parsedSettings.chineseConversion)) ?? [])
                    : []

                let progress = await progressTask
                let spine = await spineTask
                let criticalToc = await criticalTocTask
                guard self.openSessionToken == sessionToken else { return }

                let cropPaginated = isPdf ? self.loadBookPdfCrop(engine: engine, bookId: initialBook.bookId, isScrolled: false) : .zero
                let cropScrolled = isPdf ? self.loadBookPdfCrop(engine: engine, bookId: initialBook.bookId, isScrolled: true) : .zero

                let totalSections = sectionCountFor(initialBook, spine: spine, toc: criticalToc)
                let latestTts = AppleTtsPlayer.shared.state
                let liveTtsSec = activeTtsSection ?? ((latestTts.active && latestTts.bookId == initialBook.bookId) ? latestTts.section : nil)
                let clampedSec = isPdf ? 0 : min(max(0, liveTtsSec ?? Int(progress?.sectionIndex ?? 0)), max(0, totalSections - 1))
                let pdfTotal = max(1, Int(initialBook.pageCount ?? progress?.pageTotal ?? 1))
                let pdfPage: Int = {
                    guard isPdf else { return 0 }
                    let raw = liveTtsSec ?? progress?.locator.replacingOccurrences(of: "page:", with: "").toInt ?? (Int(progress?.pageCurrent ?? 1) - 1)
                    return min(max(0, raw), max(0, pdfTotal - 1))
                }()

                let initialPageCur = isPdf ? (pdfPage + 1) : 1
                let initialPageTot = isPdf ? pdfTotal : 0
                let initialFraction: Double = {
                    if isPdf {
                        return pdfTotal <= 1 ? 0.0 : Double(pdfPage) / Double(pdfTotal - 1)
                    }
                    if let f = progress?.fraction, f > 0.0 { return f }
                    if initialBook.progressFraction > 0.0 { return initialBook.progressFraction }
                    return totalSections <= 1 ? 0.0 : Double(clampedSec) / Double(totalSections)
                }()

                let locator = (liveTtsSec != nil) ? "char:0" : (progress?.locator ?? (isPdf ? "page:\(pdfPage)" : "char:0"))

                self.book = initialBook
                self.toc = criticalToc
                self.epubSpine = spine
                self.sectionWeights = []
                self.observedSectionPages = [:]
                self.exactSectionPages = nil
                self.exactPaginationLayoutKey = nil
                self.isExactPaginationReady = isPdf || totalSections <= 1
                self.notes = []
                self.txtEncoding = "UTF-8"
                self.txtCustomRegex = nil
                self.hasBookOverride = false
                self.settings = parsedSettings
                self.sectionIndex = clampedSec
                self.pdfPageIndex = pdfPage
                self.pdfPageCount = pdfTotal
                self.pdfCropPaginated = cropPaginated
                self.pageCurrent = initialPageCur
                self.pageTotal = initialPageTot
                self.overallFraction = min(1.0, max(0.0, initialFraction))
                self.currentLocator = locator
                self.pendingWebAnchor = (isPdf || liveTtsSec != nil) ? nil : locator
                self.isLoading = false
                self.refreshVocabLexicon()
                self.scheduleDeferredOpenBookStateSync(
                    bookId: initialBook.bookId,
                    isPdf: isPdf,
                    initialSection: clampedSec,
                    initialLocator: locator,
                    initialPdfPage: pdfPage,
                    sessionToken: sessionToken
                )

                let capturedConv = parsedSettings.chineseConversion
                let capturedNotesSeq = self.notesEditSeq
                self.secondaryLoadTask = Task { [weak self] in
                    guard let self else { return }
                    async let freshBookTask = try? await engine.getBook(bookId: initialBook.bookId)
                    async let tocTask: [TocItemDto] = needCriticalToc
                        ? criticalToc
                        : ((try? await engine.getBookTocWithConv(bookId: initialBook.bookId, chineseMode: capturedConv)) ?? [])
                    async let weightsTask: [Int64] = !isPdf
                        ? ((try? await engine.getBookSectionWeights(bookId: initialBook.bookId)) ?? []).map { max(Int64(1), Int64($0)) }
                        : []
                    async let notesTask = (try? await engine.listNotes(bookId: initialBook.bookId)) ?? []
                    async let txtMetaTask = isTxt ? (try? await engine.getTxtMeta(bookId: initialBook.bookId)) : nil

                    let freshBook = await freshBookTask
                    let hasOverride = (try? engine.hasBookViewSettings(bookId: initialBook.bookId)) ?? false
                    let loadedToc = await tocTask
                    let weights = await weightsTask
                    let notes = await notesTask
                    let txtMeta = await txtMetaTask

                    guard !Task.isCancelled,
                          self.openSessionToken == sessionToken,
                          self.book?.bookId == initialBook.bookId
                    else { return }

                    if let freshBook {
                        self.book = freshBook
                        if isPdf {
                            let nextTot = max(1, Int(freshBook.pageCount ?? UInt32(self.pdfPageCount)))
                            if nextTot != self.pdfPageCount {
                                self.pdfPageCount = nextTot
                                self.pageTotal = nextTot
                            }
                        }
                    }
                    self.hasBookOverride = hasOverride
                    if !needCriticalToc && self.settings.chineseConversion == capturedConv {
                        self.toc = loadedToc
                    }
                    self.sectionWeights = weights
                    if self.notesEditSeq == capturedNotesSeq {
                        self.notes = notes
                    }
                    if let txtMeta {
                        self.txtEncoding = txtMeta.encoding
                        self.txtCustomRegex = txtMeta.customRegex
                    }
                    if !isPdf && self.exactSectionPages == nil && weights.count > 1 && self.userNavigatedSinceOpen {
                        let est = estimateWholeBookPagination(
                            sectionWeights: weights,
                            observedSectionPages: self.observedSectionPages,
                            currentSection: self.sectionIndex,
                            chapterPageCurrent: self.chapterPageCurrent,
                            chapterPageTotal: self.chapterPageTotal
                        )
                        self.overallFraction = est.overallFraction
                    }
                }
            } catch {
                guard self.openSessionToken == sessionToken else { return }
                self.isLoading = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func sectionCountFor(_ book: BookSummaryDto, spine: [String], toc: [TocItemDto]) -> Int {
        switch book.format.uppercased() {
        case "EPUB": return max(1, spine.count)
        case "TXT": return max(1, Int(book.pageCount ?? UInt32(toc.count)))
        default: return max(1, Int(book.pageCount ?? 1))
        }
    }

    func buildBridgeConfigJson(isWideViewport: Bool, isSystemDark: Bool) -> String {
        let palette = resolveReaderPalette(settings, isSystemDark: isSystemDark)
        let isTxt = book?.format.caseInsensitiveCompare("TXT") == .orderedSame
        let effCols = resolveEffectiveColumnCount(settings, isTabletOrDesktop: isTablet, isWideViewport: isWideViewport)
        let totalSections = book.map { sectionCountFor($0, spine: epubSpine, toc: toc) } ?? 1
        let useCustomSelection: Bool = {
            #if os(iOS)
            return true
            #else
            return false
            #endif
        }()

        let dict: [String: Any] = [
            "isTxt": isTxt,
            "customSelection": useCustomSelection,
            "hasPrevChapter": sectionIndex > 0,
            "hasNextChapter": sectionIndex + 1 < totalSections,
            "bgHex": palette.bgHex,
            "fgHex": palette.fgHex,
            "accentHex": palette.accentHex,
            "isDark": palette.isDark,
            "fontFamily": settings.fontFamily,
            "customFontId": "",
            "customFontFamily": "",
            "fontSizeSp": settings.fontSizeSp,
            "fontWeight": settings.fontWeight,
            "lineHeight": settings.lineHeight,
            "paragraphSpacingEm": settings.paragraphSpacingEm,
            "textIndentEm": settings.textIndentEm,
            "letterSpacingPx": settings.letterSpacingPx,
            "textAlignment": settings.textAlignment,
            "hyphenation": settings.hyphenation,
            "overrideBookFont": settings.overrideBookFont,
            "overrideBookLayout": settings.overrideBookLayout,
            "overrideBookColor": settings.overrideBookColor,
            "dimImagesInDark": settings.dimImagesInDark,
            "invertTransparentImagesInDark": settings.invertTransparentImagesInDark,
            "backgroundTextureId": "none",
            "backgroundTextureOpacity": 0,
            "marginTopDp": settings.marginTopDp,
            "marginBottomDp": settings.marginBottomDp,
            "marginLeftDp": settings.marginLeftDp,
            "marginRightDp": settings.marginRightDp,
            "readingFlow": settings.readingFlow,
            "pageTurnAnimation": "push",
            "nativeChapterPager": true,
            "nativeFirstPaint": true,
            "scrollNextHint": L10n.string("reader_scroll_next_chapter_hint"),
            "scrollPrevHint": L10n.string("reader_scroll_prev_chapter_hint"),
            "effectiveColumns": effCols,
            "columnGapDp": 32,
            "writingMode": "horizontal-tb",
            "hingeGapDp": 0,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8)
        else { return "{}" }
        return json
    }

    func setActivePdfCrop(_ crop: PdfCropInsets) {
        guard let bookId = book?.bookId else { return }
        let normalized = crop.clamped()
        pdfCropEditSeq += 1
        pdfCropPaginated = normalized
        PdfCropStore.save(normalized, bookId: bookId, isScrolled: false)
        let dto = PdfCropInsetsDto(top: normalized.top, bottom: normalized.bottom, left: normalized.left, right: normalized.right)
        Task.detached(priority: .utility) {
            try? ReaderEngineHolder.shared.engine().setBookPdfCrop(bookId: bookId, isScrolled: false, crop: dto)
            CloudSyncActions.triggerDebouncedBookStateSync(bookId: bookId)
        }
    }

    func updateSettings(_ transform: (inout ViewSettingsState) -> Void) {
        guard let bookId = book?.bookId else { return }
        let prevSettings = settings
        let prevConv = prevSettings.chineseConversion
        transform(&settings)
        let nextConv = settings.chineseConversion
        let convChanged = nextConv != prevConv
        var normalizedNext = settings
        normalizedNext.chineseConversion = prevConv
        let layoutChanged = normalizedNext != prevSettings
        if layoutChanged {
            hasBookOverride = true
        }
        observedSectionPages = [:]
        if convChanged {
            chineseConversionEditSeq += 1
            pendingWebAnchor = currentLocator.isEmpty ? "char:0" : currentLocator
        }
        let json = settings.toJson()
        Task.detached(priority: .utility) {
            if layoutChanged {
                try? ReaderEngineHolder.shared.engine().saveViewSettingsJson(scope: "book:\(bookId)", json: json)
            }
            if convChanged {
                try? ReaderEngineHolder.shared.engine().setBookChineseConversion(bookId: bookId, chineseMode: nextConv)
                CloudSyncActions.triggerDebouncedBookStateSync(bookId: bookId)
            }
        }
        if convChanged {
            refreshTocForChineseConversion(bookId: bookId, chineseMode: nextConv)
        }
    }

    func resetToGlobalDefaults() {
        guard let bookId = book?.bookId else { return }
        let prevConv = settings.chineseConversion
        Task {
            if let engine = try? ReaderEngineHolder.shared.engine() {
                try? engine.clearBookViewSettings(bookId: bookId)
                let hasOverride = (try? engine.hasBookViewSettings(bookId: bookId)) ?? false
                if let raw = try? engine.getViewSettingsJson(isTablet: self.isTablet, bookId: bookId) {
                    self.settings = ViewSettingsState.fromJson(raw)
                }
                self.hasBookOverride = hasOverride
                self.observedSectionPages = [:]
                self.snackbarMessage = L10n.string("reader_reset_to_defaults_done")
                if self.settings.chineseConversion != prevConv {
                    self.refreshTocForChineseConversion(bookId: bookId, chineseMode: self.settings.chineseConversion)
                }
            }
        }
    }

    private func refreshTocForChineseConversion(bookId: String, chineseMode: String) {
        guard book?.format.caseInsensitiveCompare("PDF") != .orderedSame else { return }
        Task {
            guard let engine = try? ReaderEngineHolder.shared.engine(),
                  let updated = try? await engine.getBookTocWithConv(bookId: bookId, chineseMode: chineseMode),
                  self.book?.bookId == bookId,
                  self.settings.chineseConversion == chineseMode
            else { return }
            self.toc = updated
        }
    }

    func onExactPaginationPending(_ layoutKey: String) {
        guard let book else { return }
        if book.format.caseInsensitiveCompare("PDF") == .orderedSame { return }
        let secTotal = sectionCountFor(book, spine: epubSpine, toc: toc)
        guard secTotal > 1 else { return }
        exactSectionPages = nil
        exactPaginationLayoutKey = layoutKey
        isExactPaginationReady = false
    }

    func onExactPaginationReady(layoutKey: String, pages: [Int]) {
        guard let book else { return }
        if book.format.caseInsensitiveCompare("PDF") == .orderedSame || pages.isEmpty { return }
        let secTotal = sectionCountFor(book, spine: epubSpine, toc: toc)
        guard pages.count == secTotal else { return }
        let clampedSec = min(max(0, sectionIndex), pages.count - 1)
        let est = estimateWholeBookPagination(
            sectionWeights: sectionWeights,
            observedSectionPages: observedSectionPages,
            currentSection: clampedSec,
            chapterPageCurrent: chapterPageCurrent,
            chapterPageTotal: chapterPageTotal,
            exactSectionPages: pages
        )
        exactSectionPages = pages
        exactPaginationLayoutKey = layoutKey
        isExactPaginationReady = true
        pageCurrent = est.pageCurrent
        pageTotal = est.pageTotal
        overallFraction = est.overallFraction
        scheduleProgressSave()
    }

    private func reconcileExactSectionPages(
        bookId: String,
        sectionIndex: Int,
        observedSectionTotal: Int,
        expectedSections: Int
    ) -> [Int]? {
        guard var existing = exactSectionPages, existing.count == expectedSections else { return nil }
        guard sectionIndex >= 0 && sectionIndex < existing.count else { return existing }
        let safeTotal = max(1, observedSectionTotal)
        if existing[sectionIndex] == safeTotal { return existing }
        existing[sectionIndex] = safeTotal
        exactSectionPages = existing
        if let key = exactPaginationLayoutKey, !key.isEmpty {
            PaginationCacheStore.save(bookId: bookId, layoutKey: key, pages: existing)
        }
        return existing
    }

    func onWebPositionChanged(pageCur: Int, pageTot: Int, chapterFraction: Double, locator: String) {
        guard let book else { return }
        let safeChapTotal = max(1, pageTot)
        let safeChapCur = min(max(1, pageCur), safeChapTotal)
        if observedSectionPages[sectionIndex] != safeChapTotal {
            observedSectionPages[sectionIndex] = safeChapTotal
        }
        let secTotal = sectionCountFor(book, spine: epubSpine, toc: toc)
        let isSingleSection = secTotal <= 1
        let reconciledExact = reconcileExactSectionPages(
            bookId: book.bookId,
            sectionIndex: sectionIndex,
            observedSectionTotal: safeChapTotal,
            expectedSections: secTotal
        )
        let hasExact = isSingleSection || reconciledExact != nil
        let est = estimateWholeBookPagination(
            sectionWeights: sectionWeights,
            observedSectionPages: observedSectionPages,
            currentSection: sectionIndex,
            chapterPageCurrent: safeChapCur,
            chapterPageTotal: safeChapTotal,
            exactSectionPages: reconciledExact
        )
        let nextPageCur = hasExact ? est.pageCurrent : pageCurrent
        let nextPageTot = hasExact ? est.pageTotal : pageTotal
        let preserveExistingFraction = !hasExact && sectionWeights.isEmpty && secTotal > 1
        let nextOverallFraction = preserveExistingFraction ? overallFraction : est.overallFraction
        let changed = chapterPageCurrent != safeChapCur
            || chapterPageTotal != safeChapTotal
            || isExactPaginationReady != hasExact
            || pageCurrent != nextPageCur
            || pageTotal != nextPageTot
            || abs(overallFraction - nextOverallFraction) > 1e-6
            || currentLocator != locator
        guard changed else { return }

        if chapterPageCurrent != safeChapCur { chapterPageCurrent = safeChapCur }
        if chapterPageTotal != safeChapTotal { chapterPageTotal = safeChapTotal }
        if isExactPaginationReady != hasExact { isExactPaginationReady = hasExact }
        if pageCurrent != nextPageCur { pageCurrent = nextPageCur }
        if pageTotal != nextPageTot { pageTotal = nextPageTot }
        if abs(overallFraction - nextOverallFraction) > 1e-6 { overallFraction = nextOverallFraction }
        if currentLocator != locator { currentLocator = locator }
        if !userNavigatedSinceOpen,
           shouldRestoreUserNavigationAfterResignActive(
               lastUserNavUptime: lastUserNavUptime,
               now: ProcessInfo.processInfo.systemUptime
           ),
           (lastFlushedSection != sectionIndex || lastFlushedLocator != currentLocator)
        {
            userNavigatedSinceOpen = true
        }
        recordPageTurnForUndo(pageKey: "web:\(sectionIndex):\(safeChapCur)")
        scheduleProgressSave()
    }

    func onSeamlessChapterTransition(
        newSectionIndex: Int,
        pageCur: Int,
        pageTot: Int,
        chapterFraction: Double,
        locator: String
    ) {
        guard let book else { return }
        recordUserNavigation()
        let secTotal = sectionCountFor(book, spine: epubSpine, toc: toc)
        let clampedSec = min(max(0, newSectionIndex), max(0, secTotal - 1))
        let safeChapTotal = max(1, pageTot)
        let safeChapCur = min(max(1, pageCur), safeChapTotal)
        observedSectionPages[clampedSec] = safeChapTotal
        let isSingleSection = secTotal <= 1
        let reconciledExact = reconcileExactSectionPages(
            bookId: book.bookId,
            sectionIndex: clampedSec,
            observedSectionTotal: safeChapTotal,
            expectedSections: secTotal
        )
        let hasExact = isSingleSection || reconciledExact != nil
        let est = estimateWholeBookPagination(
            sectionWeights: sectionWeights,
            observedSectionPages: observedSectionPages,
            currentSection: clampedSec,
            chapterPageCurrent: safeChapCur,
            chapterPageTotal: safeChapTotal,
            exactSectionPages: reconciledExact
        )
        sectionIndex = clampedSec
        chapterPageCurrent = safeChapCur
        chapterPageTotal = safeChapTotal
        isExactPaginationReady = hasExact
        if hasExact {
            pageCurrent = est.pageCurrent
            pageTotal = est.pageTotal
        }
        overallFraction = est.overallFraction
        currentLocator = locator.isEmpty ? "char:0" : locator
        pendingWebAnchor = nil
        pendingSearchQuery = nil
        hasTextSelection = false
        quickHighlightMenu = nil
        footnotePopup = nil
        recordPageTurnForUndo(pageKey: "web:\(clampedSec):\(safeChapCur)")
        scheduleProgressSave()
    }

    func onChapterBoundary(_ dir: Int) {
        guard let book else { return }
        recordUserNavigation()
        let secTotal = sectionCountFor(book, spine: epubSpine, toc: toc)
        let nextSec = sectionIndex + dir
        if nextSec < 0 {
            snackbarMessage = L10n.string("reader_first_chapter")
            return
        }
        if nextSec >= secTotal {
            snackbarMessage = L10n.string("reader_last_chapter")
            return
        }
        let exactForNext = (exactSectionPages != nil && nextSec < exactSectionPages!.count) ? exactSectionPages![nextSec] : nil
        let estPagesForNext = exactForNext ?? observedSectionPages[nextSec] ?? 1
        let estPageInNext = dir < 0 ? estPagesForNext : 1
        let est = estimateWholeBookPagination(
            sectionWeights: sectionWeights,
            observedSectionPages: observedSectionPages,
            currentSection: nextSec,
            chapterPageCurrent: dir < 0 ? estPageInNext : 1,
            chapterPageTotal: estPagesForNext,
            exactSectionPages: exactSectionPages
        )
        let hasExact = secTotal <= 1 || exactSectionPages != nil
        sectionIndex = nextSec
        pendingWebAnchor = dir < 0 ? "__LAST__" : "char:0"
        chapterPageCurrent = estPageInNext
        chapterPageTotal = estPagesForNext
        if hasExact {
            pageCurrent = est.pageCurrent
            pageTotal = est.pageTotal
        }
        overallFraction = est.overallFraction
        hasTextSelection = false
        quickHighlightMenu = nil
        footnotePopup = nil
    }

    func onPdfPageChanged(_ pageIdx: Int) {
        let clamped = min(max(0, pageIdx), max(0, pdfPageCount - 1))
        if clamped != pdfPageIndex {
            recordUserNavigation()
            pendingSearchQuery = nil
            quickHighlightMenu = nil
        }
        let frac = pdfPageCount <= 1 ? 1.0 : Double(clamped) / Double(pdfPageCount - 1)
        pdfPageIndex = clamped
        // PDF pages double as sections: sentence extraction fetches the page's
        // character stream by this index.
        sectionIndex = clamped
        // Underlines are per page, so refresh whenever the page changes.
        refreshPdfVocabMarks()
        pageCurrent = clamped + 1
        pageTotal = pdfPageCount
        overallFraction = min(1.0, max(0.0, frac))
        currentLocator = "page:\(clamped)"
        recordPageTurnForUndo(pageKey: "pdf:\(clamped)")
        scheduleProgressSave()
    }

    func nextPdfPage(step: Int = 1) {
        if pdfPageIndex + step >= pdfPageCount {
            snackbarMessage = L10n.string("reader_last_page")
            return
        }
        onPdfPageChanged(pdfPageIndex + step)
    }

    func prevPdfPage(step: Int = 1) {
        if pdfPageIndex - step < 0 {
            snackbarMessage = L10n.string("reader_first_page")
            return
        }
        onPdfPageChanged(pdfPageIndex - step)
    }

    func jumpToSection(_ targetSection: Int, pendingAnchor: String? = "char:0") {
        guard let book else { return }
        if book.format.caseInsensitiveCompare("PDF") == .orderedSame {
            onPdfPageChanged(targetSection)
            return
        }
        let secTotal = sectionCountFor(book, spine: epubSpine, toc: toc)
        let clamped = min(max(0, targetSection), max(0, secTotal - 1))
        if clamped == sectionIndex {
            // Already here: still honour the locator, otherwise a source on the
            // current chapter moves nothing.
            if let pendingAnchor {
                self.pendingWebAnchor = pendingAnchor
                hasTextSelection = false
                showSelectionMenu = false
            }
            return
        }
        recordUserNavigation()
        quickHighlightMenu = nil
        let chapPages = (exactSectionPages != nil && clamped < exactSectionPages!.count)
            ? exactSectionPages![clamped]
            : (observedSectionPages[clamped] ?? 1)
        let est = estimateWholeBookPagination(
            sectionWeights: sectionWeights,
            observedSectionPages: observedSectionPages,
            currentSection: clamped,
            chapterPageCurrent: 1,
            chapterPageTotal: chapPages,
            exactSectionPages: exactSectionPages
        )
        let hasExact = secTotal <= 1 || exactSectionPages != nil
        sectionIndex = clamped
        pendingWebAnchor = pendingAnchor
        chapterPageCurrent = 1
        chapterPageTotal = chapPages
        if hasExact {
            pageCurrent = est.pageCurrent
            pageTotal = est.pageTotal
        }
        overallFraction = est.overallFraction
        hasTextSelection = false
        footnotePopup = nil
    }

    private func pushUndoSnapshot(labelKey: String) {
        let now = Date()
        undoExpiryTask?.cancel()
        undoAwaitingLanding = true
        undoLastTrackedPageKey = nil
        undoPageTurnsSinceJump = 0
        undoSnapshot = JumpSnapshot(
            sectionIndex: sectionIndex,
            pdfPageIndex: pdfPageIndex,
            locator: currentLocator,
            fraction: overallFraction,
            label: L10n.string(labelKey),
            createdAt: now
        )
        undoExpiryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(undoJumpTimeoutSec * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            if self.undoSnapshot?.createdAt == now {
                self.dismissUndoJump()
            }
        }
    }

    private func recordPageTurnForUndo(pageKey: String) {
        guard let snap = undoSnapshot else { return }
        if Date().timeIntervalSince(snap.createdAt) >= undoJumpTimeoutSec {
            dismissUndoJump()
            return
        }
        if undoAwaitingLanding {
            undoAwaitingLanding = false
            undoLastTrackedPageKey = pageKey
            return
        }
        if pageKey != undoLastTrackedPageKey {
            undoLastTrackedPageKey = pageKey
            undoPageTurnsSinceJump += 1
            if undoPageTurnsSinceJump >= undoJumpMaxPageTurns {
                dismissUndoJump()
            }
        }
    }

    func dismissUndoJump() {
        undoExpiryTask?.cancel()
        undoExpiryTask = nil
        undoAwaitingLanding = false
        undoLastTrackedPageKey = nil
        undoPageTurnsSinceJump = 0
        undoSnapshot = nil
    }

    func expireUndoIfNeeded() {
        if let snap = undoSnapshot, Date().timeIntervalSince(snap.createdAt) >= undoJumpTimeoutSec {
            dismissUndoJump()
        }
    }

    func undoLastJump() {
        guard let snap = undoSnapshot else { return }
        recordUserNavigation()
        dismissUndoJump()
        if book?.format.caseInsensitiveCompare("PDF") == .orderedSame {
            onPdfPageChanged(snap.pdfPageIndex)
        } else {
            sectionIndex = snap.sectionIndex
            pendingWebAnchor = snap.locator
            overallFraction = snap.fraction
        }
    }

    func jumpToTocItem(_ item: TocItemDto) {
        guard let book else { return }
        recordUserNavigation()
        let secTotal = sectionCountFor(book, spine: epubSpine, toc: toc)
        pushUndoSnapshot(labelKey: "reader_jump_before_toc")
        showToc = false
        switch book.format.uppercased() {
        case "PDF":
            onPdfPageChanged(Int(item.page ?? 0))
        case "TXT":
            let targetSec = min(max(0, Int(item.page ?? item.index)), max(0, secTotal - 1))
            sectionIndex = targetSec
            pendingWebAnchor = "char:0"
            overallFraction = secTotal <= 1 ? 0.0 : Double(targetSec) / Double(secTotal)
        case "EPUB":
            jumpToEpubHref(item.href, webController: nil)
        default:
            break
        }
    }

    func jumpToEpubHref(_ href: String, webController: ReflowWebController? = nil) {
        var cleaned = href
            .replacingOccurrences(of: "https://reader.local", with: "")
            .replacingOccurrences(of: "reader://reader.local", with: "")
        cleaned = cleaned.replacingOccurrences(of: "^/book/[^/]+/epub/", with: "", options: .regularExpression)
        let parts = cleaned.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let rawPath = (String(parts.first ?? "").removingPercentEncoding ?? String(parts.first ?? "")).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let fragRaw = parts.count > 1 ? (String(parts[1]).removingPercentEncoding ?? String(parts[1])) : ""
        let frag = fragRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "char:0" : fragRaw

        var normSegments: [String] = []
        for seg in rawPath.split(separator: "/") {
            if seg == "." || seg.isEmpty { continue }
            if seg == ".." {
                if !normSegments.isEmpty { normSegments.removeLast() }
            } else {
                normSegments.append(String(seg))
            }
        }
        let basePath = normSegments.joined(separator: "/")
        guard let idx = epubSpine.firstIndex(where: { $0 == basePath || $0.hasSuffix("/\(basePath)") || basePath.hasSuffix("/\($0)") }) else {
            return
        }
        recordUserNavigation()
        pushUndoSnapshot(labelKey: "reader_jump_before_link")
        if idx == sectionIndex, let webController {
            webController.goToAnchor(frag)
        } else {
            let secTotal = max(1, epubSpine.count)
            sectionIndex = idx
            pendingWebAnchor = frag
            overallFraction = secTotal <= 1 ? 0.0 : Double(idx) / Double(secTotal)
        }
    }

    func jumpToOverallFraction(_ targetFraction: Double, webController: ReflowWebController) {
        guard let book else { return }
        recordUserNavigation()
        let clamped = min(1.0, max(0.0, targetFraction))
        pushUndoSnapshot(labelKey: "reader_jump_before_slider")
        if book.format.caseInsensitiveCompare("PDF") == .orderedSame {
            let targetPage = Int((clamped * Double(max(0, pdfPageCount - 1))).rounded())
            onPdfPageChanged(targetPage)
            return
        }
        let secTotal = sectionCountFor(book, spine: epubSpine, toc: toc)
        if secTotal <= 1 {
            webController.goToFraction(clamped)
        } else if sectionWeights.count == secTotal {
            let (targetSec, localFrac) = mapOverallFractionToSection(
                sectionWeights: sectionWeights,
                observedSectionPages: observedSectionPages,
                targetFraction: clamped,
                exactSectionPages: exactSectionPages
            )
            if targetSec == sectionIndex {
                webController.goToFraction(localFrac)
            } else {
                sectionIndex = targetSec
                pendingWebAnchor = "frac:\(localFrac)"
                overallFraction = clamped
                hasTextSelection = false
            }
        } else {
            let scaled = clamped * Double(secTotal)
            let targetSec = min(max(0, Int(scaled)), secTotal - 1)
            if targetSec == sectionIndex {
                webController.goToFraction(min(1.0, max(0.0, scaled - Double(targetSec))))
            } else {
                sectionIndex = targetSec
                pendingWebAnchor = "char:0"
                overallFraction = clamped
                hasTextSelection = false
            }
        }
    }

    func jumpToSearchHit(_ hit: SearchHitDto) {
        guard let book else { return }
        recordUserNavigation()
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        pushUndoSnapshot(labelKey: "reader_jump_before_search")
        showSearch = false
        if book.format.caseInsensitiveCompare("PDF") == .orderedSame {
            onPdfPageChanged(Int(hit.sectionIndex))
            pendingSearchQuery = q
        } else {
            let secTotal = sectionCountFor(book, spine: epubSpine, toc: toc)
            let targetSec = Int(hit.sectionIndex)
            if targetSec != sectionIndex {
                overallFraction = secTotal <= 1 ? 0.0 : Double(targetSec) / Double(secTotal)
            }
            sectionIndex = targetSec
            pendingSearchQuery = q
            pendingWebAnchor = "char:\(hit.matchOffset)"
        }
    }

    func jumpToNote(_ note: BookNoteDto) {
        guard let book else { return }
        recordUserNavigation()
        pushUndoSnapshot(labelKey: "reader_jump_before_note")
        showNotes = false
        if book.format.caseInsensitiveCompare("PDF") == .orderedSame {
            let pageIdx = note.locator.replacingOccurrences(of: "page:", with: "").toInt ?? Int(note.sectionIndex)
            onPdfPageChanged(pageIdx)
        } else {
            let secTotal = sectionCountFor(book, spine: epubSpine, toc: toc)
            let targetSec = Int(note.sectionIndex)
            if targetSec != sectionIndex {
                overallFraction = secTotal <= 1 ? 0.0 : Double(targetSec) / Double(secTotal)
            }
            sectionIndex = targetSec
            pendingWebAnchor = note.locator
        }
    }

    func toggleBookmark() {
        guard let book else { return }
        let isPdf = book.format.caseInsensitiveCompare("PDF") == .orderedSame
        let secIdx = UInt32(max(0, isPdf ? pdfPageIndex : sectionIndex))
        let loc = currentLocator
        let existing = notes.first { $0.noteType == "bookmark" && $0.sectionIndex == secIdx && $0.locator == loc }
        notesEditSeq += 1

        Task {
            guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
            if let existing {
                _ = try? await engine.deleteNote(noteId: existing.noteId)
                await refreshNotes(bookId: book.bookId)
                snackbarMessage = L10n.string("reader_bookmark_removed")
                CloudSyncActions.triggerDebouncedBookStateSync(bookId: book.bookId)
            } else {
                let label = isPdf
                    ? L10n.format("reader_pdf_bookmark_fmt", pdfPageIndex + 1)
                    : L10n.format("reader_section_bookmark_fmt", pageCurrent)
                let dto = BookNoteDto(
                    noteId: "",
                    bookId: book.bookId,
                    noteType: "bookmark",
                    sectionIndex: secIdx,
                    locator: loc,
                    quoteText: label,
                    noteText: nil,
                    color: "yellow",
                    style: "highlight",
                    createdAt: 0,
                    updatedAt: 0
                )
                _ = try? await engine.upsertNote(note: dto)
                await refreshNotes(bookId: book.bookId)
                snackbarMessage = L10n.string("reader_bookmark_added")
                CloudSyncActions.triggerDebouncedBookStateSync(bookId: book.bookId)
            }
        }
    }

    func saveSelectionHighlight(payload: SelectionPayload, color: String, style: String, noteText: String?) {
        guard let bookId = book?.bookId else { return }
        let isPdf = book?.format.caseInsensitiveCompare("PDF") == .orderedSame
        let targetSec = payload.sectionIndex ?? (isPdf ? pdfPageIndex : sectionIndex)
        let cleanedNote = noteText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalNote = (cleanedNote?.isEmpty == false) ? cleanedNote : nil
        let dto = BookNoteDto(
            noteId: "",
            bookId: bookId,
            noteType: finalNote == nil ? "highlight" : "note",
            sectionIndex: UInt32(max(0, targetSec)),
            locator: "range:\(payload.startChar):\(payload.endChar)",
            quoteText: payload.quote,
            noteText: finalNote,
            color: color,
            style: style,
            createdAt: 0,
            updatedAt: 0
        )
        notesEditSeq += 1
        Task {
            if let engine = try? ReaderEngineHolder.shared.engine() {
                _ = try? await engine.upsertNote(note: dto)
                await refreshNotes(bookId: bookId)
                self.hasTextSelection = false
                self.pendingNoteEdit = nil
                self.snackbarMessage = L10n.string(finalNote == nil ? "reader_highlight_added" : "reader_note_saved")
                CloudSyncActions.triggerDebouncedBookStateSync(bookId: bookId)
            }
        }
    }

    func createQuickHighlight(payload: SelectionPayload, anchorX: Float, topY: Float, bottomY: Float) {
        guard let bookId = book?.bookId else { return }
        let isPdf = book?.format.caseInsensitiveCompare("PDF") == .orderedSame
        let targetSec = payload.sectionIndex ?? (isPdf ? pdfPageIndex : sectionIndex)
        let dto = BookNoteDto(
            noteId: UUID().uuidString.lowercased(),
            bookId: bookId,
            noteType: "highlight",
            sectionIndex: UInt32(max(0, targetSec)),
            locator: "range:\(payload.startChar):\(payload.endChar)",
            quoteText: payload.quote,
            noteText: nil,
            color: defaultHighlightColor,
            style: "highlight",
            createdAt: 0,
            updatedAt: 0
        )
        notesEditSeq += 1
        let seq = notesEditSeq
        notes.append(dto)
        hasTextSelection = false
        showSelectionMenu = false
        quickHighlightMenu = QuickHighlightMenuState(
            note: dto,
            anchorX: anchorX,
            topY: topY,
            bottomY: bottomY
        )
        let prevTask = quickHighlightDbTask
        quickHighlightDbTask = Task {
            _ = await prevTask?.value
            if let engine = try? ReaderEngineHolder.shared.engine() {
                let saved = try? await engine.upsertNote(note: dto)
                if self.notesEditSeq == seq {
                    await refreshNotes(bookId: bookId)
                    if let saved, self.quickHighlightMenu?.note.noteId == saved.noteId {
                        self.quickHighlightMenu?.note = saved
                    }
                }
                CloudSyncActions.triggerDebouncedBookStateSync(bookId: bookId)
            }
        }
    }

    func updateQuickHighlightColor(_ colorId: String) {
        guard HIGHLIGHT_COLORS.contains(where: { $0.id == colorId }) else { return }
        defaultHighlightColor = colorId
        UserDefaults.standard.set(colorId, forKey: Self.defaultHighlightColorKey)
        guard let menu = quickHighlightMenu else { return }
        quickHighlightMenu = nil
        if menu.note.color == colorId { return }
        var updated = menu.note
        updated.color = colorId
        notesEditSeq += 1
        let seq = notesEditSeq
        if let idx = notes.firstIndex(where: { $0.noteId == updated.noteId }) {
            notes[idx] = updated
        }
        let prevTask = quickHighlightDbTask
        quickHighlightDbTask = Task {
            _ = await prevTask?.value
            if let engine = try? ReaderEngineHolder.shared.engine() {
                _ = try? await engine.upsertNote(note: updated)
                if self.notesEditSeq == seq {
                    await refreshNotes(bookId: updated.bookId)
                }
                CloudSyncActions.triggerDebouncedBookStateSync(bookId: updated.bookId)
            }
        }
    }

    func deleteQuickHighlight() {
        guard let menu = quickHighlightMenu else { return }
        let note = menu.note
        quickHighlightMenu = nil
        notesEditSeq += 1
        let seq = notesEditSeq
        notes.removeAll { $0.noteId == note.noteId }
        let prevTask = quickHighlightDbTask
        quickHighlightDbTask = Task {
            _ = await prevTask?.value
            if let engine = try? ReaderEngineHolder.shared.engine() {
                _ = try? await engine.deleteNote(noteId: note.noteId)
                if self.notesEditSeq == seq {
                    await refreshNotes(bookId: note.bookId)
                }
                CloudSyncActions.triggerDebouncedBookStateSync(bookId: note.bookId)
            }
        }
    }

    func dismissQuickHighlightMenu() {
        quickHighlightMenu = nil
    }

    func findOverlappingNotes(startChar: Int, endChar: Int, sectionIndex overrideSection: Int? = nil) -> [BookNoteDto] {
        let isPdf = book?.format.caseInsensitiveCompare("PDF") == .orderedSame
        let sec = UInt32(max(0, overrideSection ?? (isPdf ? pdfPageIndex : sectionIndex)))
        let selStart = min(startChar, endChar)
        let selEnd = max(startChar, endChar)
        return notes.filter { note in
            guard note.sectionIndex == sec, let range = parseNoteCharRange(note.locator) else { return false }
            return range.start < selEnd && range.end > selStart
        }
    }

    func deleteNotes(_ notesToDelete: [BookNoteDto]) {
        guard let first = notesToDelete.first else { return }
        let bookId = first.bookId
        notesEditSeq += 1
        Task {
            if let engine = try? ReaderEngineHolder.shared.engine() {
                for n in notesToDelete {
                    _ = try? await engine.deleteNote(noteId: n.noteId)
                }
                await refreshNotes(bookId: bookId)
                self.hasTextSelection = false
                self.snackbarMessage = L10n.string("reader_note_deleted")
                CloudSyncActions.triggerDebouncedBookStateSync(bookId: bookId)
            }
        }
    }

    func defaultPdfPageNoteTitle(pageIndex: Int) -> String {
        let pageLabel = L10n.format("search_page_label_fmt", pageIndex + 1)
        let tocRefs = toc.map { TocRef(index: Int($0.index), href: $0.href, page: $0.page.map { Int($0) }) }
        let matchedIdx = findCurrentTocIndex(
            format: "PDF",
            sectionIndex: pageIndex,
            pdfPageIndex: pageIndex,
            epubSpine: [],
            toc: tocRefs
        )
        let chapterTitle = (matchedIdx >= 0 && matchedIdx < toc.count) ? toc[matchedIdx].title : nil
        return formatPdfSectionTitle(pageLabel: pageLabel, chapterTitle: chapterTitle)
    }

    func openPdfPageNoteEditor() {
        pendingNoteEdit = NoteEditorContext(selection: nil, existingNote: nil, isPageNote: true)
    }

    func savePageNote(title: String?, color: String, noteText: String?) {
        guard let bookId = book?.bookId else { return }
        let pageIdx = max(0, pdfPageIndex)
        let cleanedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let finalTitle = cleanedTitle.isEmpty ? defaultPdfPageNoteTitle(pageIndex: pageIdx) : cleanedTitle
        let cleanedNote = noteText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalNote = (cleanedNote?.isEmpty == false) ? cleanedNote : nil
        let dto = BookNoteDto(
            noteId: "",
            bookId: bookId,
            noteType: "note",
            sectionIndex: UInt32(pageIdx),
            locator: "page:\(pageIdx)",
            quoteText: finalTitle,
            noteText: finalNote,
            color: color,
            style: "highlight",
            createdAt: 0,
            updatedAt: 0
        )
        notesEditSeq += 1
        Task {
            if let engine = try? ReaderEngineHolder.shared.engine() {
                _ = try? await engine.upsertNote(note: dto)
                await refreshNotes(bookId: bookId)
                self.pendingNoteEdit = nil
                self.snackbarMessage = L10n.string("reader_note_saved")
                CloudSyncActions.triggerDebouncedBookStateSync(bookId: bookId)
            }
        }
    }

    func updateExistingNote(_ note: BookNoteDto, color: String, style: String, noteText: String?, title: String? = nil) {
        let cleaned = noteText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalNote = (cleaned?.isEmpty == false) ? cleaned : nil
        let isPageNote = note.locator.hasPrefix("page:")
        var updated = note
        updated.noteType = (isPageNote || finalNote != nil) ? "note" : "highlight"
        updated.noteText = finalNote
        updated.color = color
        updated.style = style
        if isPageNote, let title {
            let cleanedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            updated.quoteText = cleanedTitle.isEmpty
                ? defaultPdfPageNoteTitle(pageIndex: Int(note.sectionIndex))
                : cleanedTitle
        }
        notesEditSeq += 1
        Task {
            if let engine = try? ReaderEngineHolder.shared.engine() {
                _ = try? await engine.upsertNote(note: updated)
                await refreshNotes(bookId: note.bookId)
                self.pendingNoteEdit = nil
                self.snackbarMessage = L10n.string("reader_note_updated")
                CloudSyncActions.triggerDebouncedBookStateSync(bookId: note.bookId)
            }
        }
    }

    func deleteNote(_ note: BookNoteDto) {
        notesEditSeq += 1
        Task {
            if let engine = try? ReaderEngineHolder.shared.engine() {
                try? await engine.deleteNote(noteId: note.noteId)
                await refreshNotes(bookId: note.bookId)
                self.snackbarMessage = L10n.string("reader_note_deleted")
                CloudSyncActions.triggerDebouncedBookStateSync(bookId: note.bookId)
            }
        }
    }

    func runSearch(_ query: String) {
        guard let bookId = book?.bookId else { return }
        searchQuery = query
        searchTask?.cancel()
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            searchResults = []
            isSearching = false
            pendingSearchQuery = nil
            return
        }
        isSearching = true
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            let hits = (try? await ReaderEngineHolder.shared.engine().searchBook(bookId: bookId, query: query)) ?? []
            guard !Task.isCancelled, self.searchQuery == query else { return }
            self.searchResults = hits
            self.isSearching = false
        }
    }

    func setTxtEncoding(_ encodingName: String) {
        guard let bookId = book?.bookId else { return }
        let convMode = settings.chineseConversion
        Task {
            do {
                let engine = try ReaderEngineHolder.shared.engine()
                let rawToc = try await engine.setTxtEncoding(bookId: bookId, encodingName: encodingName)
                let newToc = convMode == "none"
                    ? rawToc
                    : ((try? await engine.getBookTocWithConv(bookId: bookId, chineseMode: convMode)) ?? rawToc)
                let newBook = try? await engine.getBook(bookId: bookId)
                let weights = ((try? await engine.getBookSectionWeights(bookId: bookId)) ?? []).map { max(Int64(1), Int64($0)) }
                self.toc = newToc
                if let newBook { self.book = newBook }
                self.sectionWeights = weights
                self.observedSectionPages = [:]
                self.exactSectionPages = nil
                self.exactPaginationLayoutKey = nil
                self.isExactPaginationReady = newToc.count <= 1
                self.txtEncoding = encodingName
                self.sectionIndex = min(self.sectionIndex, max(0, newToc.count - 1))
                self.contentRevision += 1
                self.snackbarMessage = L10n.format("reader_encoding_switched_fmt", encodingName)
            } catch {
                self.snackbarMessage = L10n.format("reader_encoding_failed_fmt", error.localizedDescription)
            }
        }
    }

    func reindexTxtWithRegex(_ customRegex: String?) {
        guard let bookId = book?.bookId else { return }
        let cleaned = customRegex?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalRegex = (cleaned?.isEmpty == false) ? cleaned : nil
        let convMode = settings.chineseConversion
        Task {
            do {
                let engine = try ReaderEngineHolder.shared.engine()
                let rawToc = try await engine.reindexTxtChapters(bookId: bookId, customRegex: finalRegex)
                let newToc = convMode == "none"
                    ? rawToc
                    : ((try? await engine.getBookTocWithConv(bookId: bookId, chineseMode: convMode)) ?? rawToc)
                let newBook = try? await engine.getBook(bookId: bookId)
                let weights = ((try? await engine.getBookSectionWeights(bookId: bookId)) ?? []).map { max(Int64(1), Int64($0)) }
                self.toc = newToc
                if let newBook { self.book = newBook }
                self.sectionWeights = weights
                self.observedSectionPages = [:]
                self.exactSectionPages = nil
                self.exactPaginationLayoutKey = nil
                self.isExactPaginationReady = newToc.count <= 1
                self.txtCustomRegex = finalRegex
                self.sectionIndex = 0
                self.pendingWebAnchor = "char:0"
                self.contentRevision += 1
                self.snackbarMessage = L10n.format("reader_reindexed_fmt", newToc.count)
            } catch {
                self.snackbarMessage = L10n.format("reader_regex_invalid_fmt", error.localizedDescription)
            }
        }
    }

    // MARK: - Vocabulary book

    /// Reloads the marker lexicon and publishes it for the renderer.
    func refreshVocabLexicon(syncAfterChange: Bool = false) {
        if syncAfterChange, let bookId = book?.bookId {
            // Push immediately so a change made mid-book reaches other devices
            // without waiting for the reader to close.
            Task {
                _ = await CloudSyncActions.syncBookStateIfEnabled(bookId: bookId)
            }
        }
        Task {
            guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
            let lexicon = (try? await engine.vocabMarkLexicon()) ?? []
            let items: [[String: Any]] = lexicon.map { item in
                [
                    "lemma": item.lemma,
                    "depth": Int(item.depth),
                    "forms": item.forms,
                ]
            }
            let data = try? JSONSerialization.data(withJSONObject: items, options: [])
            let json = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
            await MainActor.run {
                self.vocabLexiconJson = json
                self.refreshPdfVocabMarks()
            }
        }
    }

    /// Resolves a selection; `nil` means the collect action must stay hidden.
    func resolveVocabSelection(selectedText: String, locator: String) {
        guard let bookId = book?.bookId, !selectedText.isEmpty else {
            vocabCollectible = nil
            return
        }
        guard let engine = try? ReaderEngineHolder.shared.engine() else {
            vocabCollectible = nil
            return
        }
        vocabCollectible = engine.vocabInspect(
            bookId: bookId,
            sectionIndex: UInt32(sectionIndex),
            locator: locator,
            selectedText: selectedText
        )
    }

    func clearVocabSelection() {
        if vocabCollectible != nil {
            vocabCollectible = nil
        }
    }

    /// Collects a selection, storing the sentence the renderer supplied.
    @discardableResult
    func collectVocab(
        selectedText: String,
        locator: String,
        contextText: String?,
        contextStart: UInt32?,
        contextEnd: UInt32?
    ) async -> Bool {
        guard let bookId = book?.bookId,
              let engine = try? ReaderEngineHolder.shared.engine()
        else { return false }
        let added = (try? await engine.vocabAddEntry(
            bookId: bookId,
            sectionIndex: UInt32(sectionIndex),
            locator: locator,
            selectedText: selectedText,
            contextText: contextText,
            contextStart: contextStart,
            contextEnd: contextEnd
        )) != nil
        if added {
            vocabCollectible = nil
            refreshVocabLexicon(syncAfterChange: true)
        }
        return added
    }

    /// Reloads PDF markers for the current page (and adjacent pages for spreads/turns).
    func refreshPdfVocabMarks() {
        guard let bookId = book?.bookId,
              book?.format.caseInsensitiveCompare("PDF") == .orderedSame
        else {
            pdfVocabMarksByPage = [:]
            return
        }
        let page = UInt32(max(0, pdfPageIndex))
        let cacheKey = "\(bookId)|\(page)|\(vocabLexiconJson)|\(pdfCropKey())"

        if let cached = pdfMarkCache[cacheKey] {
            pdfVocabMarksByPage[Int(page)] = cached
            prefetchPdfVocabMarks(around: page)
            return
        }
        Task {
            guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
            let marks = (try? await engine.vocabPdfMarks(
                bookId: bookId,
                pageIndex: page
            )) ?? []
            await MainActor.run {
                self.pdfMarkCache[cacheKey] = marks
                self.pdfVocabMarksByPage[Int(page)] = marks
            }
            self.prefetchPdfVocabMarks(around: page)
        }
    }

    /// Fetches neighbouring pages' marks so turns and two-page spreads paint immediately.
    private func prefetchPdfVocabMarks(around page: UInt32) {
        guard let bookId = book?.bookId else { return }
        let lexicon = vocabLexiconJson
        let crop = pdfCropKey()
        let total = max(0, pdfPageCount)
        for delta in [1, -1, 2, -2] {
            let neighbour = Int(page) + delta
            guard neighbour >= 0, neighbour < total else { continue }
            let key = "\(bookId)|\(neighbour)|\(lexicon)|\(crop)"
            if let cached = pdfMarkCache[key] {
                if pdfVocabMarksByPage[neighbour] == nil {
                    pdfVocabMarksByPage[neighbour] = cached
                }
                continue
            }
            Task {
                guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
                let marks = (try? await engine.vocabPdfMarks(
                    bookId: bookId,
                    pageIndex: UInt32(neighbour)
                )) ?? []
                await MainActor.run {
                    self.pdfMarkCache[key] = marks
                    if self.vocabLexiconJson == lexicon, self.pdfCropKey() == crop {
                        self.pdfVocabMarksByPage[neighbour] = marks
                    }
                }
            }
        }
    }

    func openVocabDetail(lemma: String) {
        vocabDetailLemma = lemma
    }

    func dismissVocabDetail() {
        vocabDetailLemma = nil
    }

    func onHighlightTap(_ noteId: String) {
        quickHighlightMenu = nil
        guard let note = notes.first(where: { $0.noteId == noteId }) else { return }
        pendingNoteEdit = NoteEditorContext(selection: nil, existingNote: note)
    }

    func onSelectionChanged(hasSelection: Bool, normX: Float, normTop: Float, normBottom: Float) {
        hasTextSelection = hasSelection
        selectionAnchorX = normX
        selectionTopY = normTop
        selectionBottomY = normBottom
        if hasSelection {
            quickHighlightMenu = nil
        } else {
            showSelectionMenu = false
            translationCard = nil
        }
    }

    func requestSelectionMenu(normX: Float, normTop: Float, normBottom: Float) {
        guard hasTextSelection else { return }
        selectionAnchorX = normX
        selectionTopY = normTop
        selectionBottomY = normBottom
        selectionMenuAnchorX = normX
        selectionMenuAnchorY = normTop
        showSelectionMenu = true
    }

    func openSelectionContextMenu(normX: Float, normY: Float) {
        guard hasTextSelection else { return }
        selectionMenuAnchorX = min(1, max(0, normX))
        selectionMenuAnchorY = min(1, max(0, normY))
        showSelectionMenu = true
    }

    func dismissSelectionMenu() {
        showSelectionMenu = false
    }

    func showFootnote(title: String, body: String, normX: Float, normTop: Float, normBottom: Float) {
        quickHighlightMenu = nil
        footnotePopup = FootnotePopupState(title: title, body: body, anchorX: normX, anchorTopY: normTop, anchorBottomY: normBottom)
    }

    func refreshTranslationAvailability() {
        Task {
            let available: Bool = await Task.detached(priority: .userInitiated) {
                guard let engine = try? ReaderEngineHolder.shared.engine(),
                      let cfg = try? await engine.translationLoadConfig(),
                      cfg.enabled,
                      cfg.lastTestOk
                else { return false }
                let sec = KeychainCredentialStore.shared.loadTranslationSecrets()
                return TranslationHelpers.isTranslationAvailable(cfg, apiKey: sec.apiKey)
            }.value
            translationAvailable = available
        }
    }

    func dismissTranslationCard() {
        if let prevId = activeTranslationRequestId {
            activeTranslationRequestId = nil
            translationTask?.cancel()
            translationTask = nil
            if let engine = try? ReaderEngineHolder.shared.engine() {
                engine.cancelTranslation(requestId: prevId)
            }
        }
        translationCard = nil
    }

    func translateSelection(
        text: String,
        isPdf: Bool,
        normX: Float,
        normTop: Float,
        normBottom: Float
    ) {
        guard let bookId = book?.bookId else { return }
        if let prevId = activeTranslationRequestId {
            translationTask?.cancel()
            if let engine = try? ReaderEngineHolder.shared.engine() {
                engine.cancelTranslation(requestId: prevId)
            }
        }

        translationRequestCounter &+= 1
        let reqId = "tr-\(translationRequestCounter)-\(UUID().uuidString)"
        activeTranslationRequestId = reqId

        quickHighlightMenu = nil
        footnotePopup = nil
        translationCard = TranslationCardState(
            requestId: reqId,
            sourceText: text,
            isPdf: isPdf,
            targetLang: translationCard?.targetLang ?? "zh-Hans",
            isLoading: true,
            anchorX: normX,
            anchorTopY: normTop,
            anchorBottomY: normBottom
        )

        translationTask = Task {
            do {
                let engine = try ReaderEngineHolder.shared.engine()
                let bookLang = (try? await engine.translationGetBookLang(bookId: bookId)) ?? nil
                let defaultLang = (try? await engine.translationLoadConfig().defaultTargetLang) ?? "zh-Hans"
                let effectiveLang = bookLang ?? defaultLang
                if activeTranslationRequestId != reqId { return }
                if var cur = translationCard, cur.requestId == reqId {
                    cur.targetLang = effectiveLang
                    translationCard = cur
                }

                let sec = KeychainCredentialStore.shared.loadTranslationSecrets()
                let secDto = TranslationSecretsDto(
                    apiKey: sec.apiKey,
                    extraHeaders: sec.extraHeaders.map { TranslationHeaderDto(name: $0.name, value: $0.value) }
                )
                let res = try await engine.translateSelection(
                    requestId: reqId,
                    bookId: bookId,
                    text: text,
                    isPdf: isPdf,
                    secrets: secDto
                )
                guard activeTranslationRequestId == reqId else { return }
                if var cur = translationCard, cur.requestId == reqId {
                    cur.isLoading = false
                    cur.translatedText = res.text
                    cur.targetLang = res.targetLang
                    cur.errorMessage = nil
                    translationCard = cur
                }
            } catch {
                guard activeTranslationRequestId == reqId else { return }
                if var cur = translationCard, cur.requestId == reqId {
                    cur.isLoading = false
                    cur.errorMessage = TranslationHelpers.localizedErrorText(error)
                    translationCard = cur
                }
            }
        }
    }

    func translateChangingLang(_ newTargetLang: String) {
        guard let card = translationCard, let bookId = book?.bookId else { return }
        if let prevId = activeTranslationRequestId {
            translationTask?.cancel()
            if let engine = try? ReaderEngineHolder.shared.engine() {
                engine.cancelTranslation(requestId: prevId)
            }
        }

        translationRequestCounter &+= 1
        let reqId = "tr-\(translationRequestCounter)-\(UUID().uuidString)"
        activeTranslationRequestId = reqId

        translationCard = TranslationCardState(
            requestId: reqId,
            sourceText: card.sourceText,
            isPdf: card.isPdf,
            targetLang: newTargetLang,
            isLoading: true,
            translatedText: nil,
            errorMessage: nil,
            anchorX: card.anchorX,
            anchorTopY: card.anchorTopY,
            anchorBottomY: card.anchorBottomY
        )

        translationTask = Task {
            do {
                let engine = try ReaderEngineHolder.shared.engine()
                let sec = KeychainCredentialStore.shared.loadTranslationSecrets()
                let secDto = TranslationSecretsDto(
                    apiKey: sec.apiKey,
                    extraHeaders: sec.extraHeaders.map { TranslationHeaderDto(name: $0.name, value: $0.value) }
                )
                let res = try await engine.translateAndSetBookLang(
                    requestId: reqId,
                    bookId: bookId,
                    text: card.sourceText,
                    isPdf: card.isPdf,
                    targetLang: newTargetLang,
                    secrets: secDto
                )
                guard activeTranslationRequestId == reqId else { return }
                if var cur = translationCard, cur.requestId == reqId {
                    cur.isLoading = false
                    cur.translatedText = res.text
                    cur.targetLang = res.targetLang
                    cur.errorMessage = nil
                    translationCard = cur
                }
                CloudSyncActions.triggerDebouncedBookStateSync(bookId: bookId)
            } catch {
                guard activeTranslationRequestId == reqId else { return }
                if var cur = translationCard, cur.requestId == reqId {
                    cur.isLoading = false
                    cur.errorMessage = TranslationHelpers.localizedErrorText(error)
                    translationCard = cur
                }
            }
        }
    }

    func retryTranslation() {
        guard let card = translationCard, !isOffline else { return }
        translateSelection(
            text: card.sourceText,
            isPdf: card.isPdf,
            normX: card.anchorX,
            normTop: card.anchorTopY,
            normBottom: card.anchorBottomY
        )
    }

    private func recordUserNavigation() {
        userNavigatedSinceOpen = true
        lastUserNavUptime = ProcessInfo.processInfo.systemUptime
    }

    func markUserNavigated() {
        recordUserNavigation()
        quickHighlightMenu = nil
    }

    private func scheduleDeferredOpenBookStateSync(
        bookId: String,
        isPdf: Bool,
        initialSection: Int,
        initialLocator: String,
        initialPdfPage: Int,
        sessionToken: Int
    ) {
        deferredSyncFallbackTask?.cancel()
        pendingDeferredSync = DeferredBookSyncParams(
            bookId: bookId,
            isPdf: isPdf,
            initialSection: initialSection,
            initialLocator: initialLocator,
            initialPdfPage: initialPdfPage,
            sessionToken: sessionToken
        )
        deferredSyncFallbackTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, !Task.isCancelled else { return }
            self.triggerPendingOpenBookStateSync(expectedToken: sessionToken)
        }
    }

    func notifyFirstPaintReady() {
        deferredSyncFallbackTask?.cancel()
        deferredSyncFallbackTask = nil
        triggerPendingOpenBookStateSync(expectedToken: openSessionToken)
    }

    private func triggerPendingOpenBookStateSync(expectedToken: Int) {
        guard openSessionToken == expectedToken, let params = pendingDeferredSync else { return }
        pendingDeferredSync = nil
        startOpenBookStateSync(
            bookId: params.bookId,
            isPdf: params.isPdf,
            initialSection: params.initialSection,
            initialLocator: params.initialLocator,
            initialPdfPage: params.initialPdfPage,
            sessionToken: params.sessionToken
        )
    }

    private func startOpenBookStateSync(
        bookId: String,
        isPdf: Bool,
        initialSection: Int,
        initialLocator: String,
        initialPdfPage: Int,
        sessionToken: Int
    ) {
        bookStateSyncTask?.cancel()
        isInitialBookSyncInFlight = true
        lastBookStateSyncUptime = ProcessInfo.processInfo.systemUptime
        bookStateSyncTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.openSessionToken == sessionToken {
                    self.isInitialBookSyncInFlight = false
                }
            }
            let capturedConvSeq = self.chineseConversionEditSeq
            let capturedCropSeq = self.pdfCropEditSeq
            guard let outcome = await CloudSyncActions.syncBookStateIfEnabled(bookId: bookId) else {
                if self.openSessionToken == sessionToken {
                    self.isInitialBookSyncInFlight = false
                    if self.userNavigatedSinceOpen {
                        self.scheduleProgressSave()
                    }
                }
                return
            }
            guard !Task.isCancelled,
                  self.openSessionToken == sessionToken,
                  self.book?.bookId == bookId
            else { return }

            if outcome.statesDownloaded > 0 {
                await self.refreshNotes(bookId: bookId)
                self.refreshVocabLexicon()
                if !isPdf && self.chineseConversionEditSeq == capturedConvSeq,
                   let engine = try? ReaderEngineHolder.shared.engine(),
                   let syncedConv = try? engine.getBookChineseConversion(bookId: bookId)
                {
                    guard !Task.isCancelled,
                          self.openSessionToken == sessionToken,
                          self.book?.bookId == bookId,
                          self.chineseConversionEditSeq == capturedConvSeq
                    else { return }
                    if syncedConv != self.settings.chineseConversion {
                        self.settings.chineseConversion = syncedConv
                        self.observedSectionPages = [:]
                        self.exactSectionPages = nil
                        self.exactPaginationLayoutKey = nil
                        let secCount = self.book.map { self.sectionCountFor($0, spine: self.epubSpine, toc: self.toc) } ?? 1
                        self.isExactPaginationReady = secCount <= 1
                        self.pendingWebAnchor = self.currentLocator.isEmpty ? "char:0" : self.currentLocator
                        self.refreshTocForChineseConversion(bookId: bookId, chineseMode: syncedConv)
                    }
                }
                if isPdf && self.pdfCropEditSeq == capturedCropSeq,
                   let engine = try? ReaderEngineHolder.shared.engine()
                {
                    let syncedPag = (try? engine.getBookPdfCrop(bookId: bookId, isScrolled: false)).map {
                        PdfCropInsets(top: $0.top, bottom: $0.bottom, left: $0.left, right: $0.right).clamped()
                    }
                    let syncedScr = (try? engine.getBookPdfCrop(bookId: bookId, isScrolled: true)).map {
                        PdfCropInsets(top: $0.top, bottom: $0.bottom, left: $0.left, right: $0.right).clamped()
                    }
                    guard !Task.isCancelled,
                          self.openSessionToken == sessionToken,
                          self.book?.bookId == bookId,
                          self.pdfCropEditSeq == capturedCropSeq
                    else { return }
                    if let syncedPag {
                        self.pdfCropPaginated = syncedPag
                        PdfCropStore.save(syncedPag, bookId: bookId, isScrolled: false)
                    }
                }
                let liveTts = AppleTtsPlayer.shared.state
                let ttsDriving = liveTts.active && liveTts.bookId == bookId
                if !self.userNavigatedSinceOpen && !ttsDriving,
                   let engine = try? ReaderEngineHolder.shared.engine(),
                   let syncedProgress = try? await engine.getProgress(bookId: bookId)
                {
                    guard !Task.isCancelled,
                          self.openSessionToken == sessionToken,
                          self.book?.bookId == bookId,
                          !self.userNavigatedSinceOpen
                    else { return }

                    if isPdf {
                        let pdfTot = max(1, self.pdfPageCount)
                        let rawPage = syncedProgress.locator
                            .replacingOccurrences(of: "page:", with: "")
                            .toInt ?? (Int(syncedProgress.pageCurrent) - 1)
                        let targetPage = min(max(0, rawPage), max(0, pdfTot - 1))
                        if targetPage != initialPdfPage {
                            self.saveProgressTask?.cancel()
                            self.pdfPageIndex = targetPage
                            self.pageCurrent = targetPage + 1
                            self.pageTotal = pdfTot
                            self.overallFraction = pdfTot <= 1 ? 0.0 : Double(targetPage) / Double(pdfTot - 1)
                            self.currentLocator = "page:\(targetPage)"
                        }
                    } else if let currentBook = self.book {
                        let secTotal = self.sectionCountFor(currentBook, spine: self.epubSpine, toc: self.toc)
                        let targetSec = min(max(0, Int(syncedProgress.sectionIndex)), max(0, secTotal - 1))
                        let targetLoc = syncedProgress.locator.isEmpty ? "char:0" : syncedProgress.locator
                        if targetSec != initialSection || targetLoc != initialLocator {
                            self.saveProgressTask?.cancel()
                            self.sectionIndex = targetSec
                            self.currentLocator = targetLoc
                            self.pendingWebAnchor = targetLoc
                            self.overallFraction = min(1.0, max(0.0, syncedProgress.fraction))
                            if let exact = self.exactSectionPages, !self.sectionWeights.isEmpty {
                                let est = estimateWholeBookPagination(
                                    sectionWeights: self.sectionWeights,
                                    observedSectionPages: self.observedSectionPages,
                                    currentSection: targetSec,
                                    chapterPageCurrent: 1,
                                    chapterPageTotal: exact.indices.contains(targetSec) ? exact[targetSec] : 1,
                                    exactSectionPages: exact
                                )
                                self.pageCurrent = est.pageCurrent
                                self.pageTotal = est.pageTotal
                            }
                        }
                    }
                }
            }

            if self.openSessionToken == sessionToken {
                self.isInitialBookSyncInFlight = false
                if self.userNavigatedSinceOpen {
                    self.scheduleProgressSave()
                }
            }
        }
    }

    func resumeBookStateSync() {
        guard let book else { return }
        if isLoading || isInitialBookSyncInFlight || pendingDeferredSync != nil || userNavigatedSinceOpen {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastBookStateSyncUptime, now - last < 3.0 {
            return
        }
        let isPdf = book.format.caseInsensitiveCompare("PDF") == .orderedSame
        startOpenBookStateSync(
            bookId: book.bookId,
            isPdf: isPdf,
            initialSection: sectionIndex,
            initialLocator: currentLocator,
            initialPdfPage: pdfPageIndex,
            sessionToken: openSessionToken
        )
    }

    private func enqueueFlushedProgress(
        book: BookSummaryDto,
        onSaved: (@MainActor @Sendable () -> Void)? = nil,
        onSynced: (@MainActor @Sendable () -> Void)? = nil
    ) {
        userNavigatedSinceOpen = false
        let isPdf = book.format.caseInsensitiveCompare("PDF") == .orderedSame
        let secIdx = UInt32(max(0, isPdf ? 0 : sectionIndex))
        let loc = currentLocator
        let frac = overallFraction
        let cur = UInt32(max(1, pageCurrent))
        let tot = UInt32(max(1, pageTotal))
        lastFlushedSection = Int(secIdx)
        lastFlushedLocator = loc
        #if os(iOS)
        let bgToken = IosBackgroundTaskToken(name: "reader.progressFlush")
        #endif
        BookProgressPersistenceCoordinator.shared.enqueueSave(bookId: book.bookId) {
            #if os(iOS)
            defer {
                Task { @MainActor in
                    bgToken.end()
                }
            }
            #endif
            _ = try? await ReaderEngineHolder.shared.engine().saveProgress(
                bookId: book.bookId,
                sectionIndex: secIdx,
                locator: loc,
                fraction: frac,
                pageCurrent: cur,
                pageTotal: tot
            )
            if let onSaved {
                await MainActor.run { onSaved() }
            }
            CloudSyncActions.triggerBookStateSync(bookId: book.bookId, onSynced: onSynced)
        }
    }

    /// Non-destructive progress save & cloud sync used when macOS or iOS resigns active
    /// without closing the reader view.
    func flushProgressOnResignActive() {
        saveProgressTask?.cancel()
        periodicProgressSyncTask?.cancel()
        periodicProgressSyncTask = nil
        guard userNavigatedSinceOpen, let book else { return }
        lastProgressCloudSyncUptime = ProcessInfo.processInfo.systemUptime
        enqueueFlushedProgress(book: book)
    }

    func flushProgress(onSaved: (@MainActor @Sendable () -> Void)? = nil, onSynced: (@MainActor @Sendable () -> Void)? = nil) {
        saveProgressTask?.cancel()
        periodicProgressSyncTask?.cancel()
        periodicProgressSyncTask = nil
        lastProgressCloudSyncUptime = ProcessInfo.processInfo.systemUptime
        secondaryLoadTask?.cancel()
        secondaryLoadTask = nil
        deferredSyncFallbackTask?.cancel()
        deferredSyncFallbackTask = nil
        pendingDeferredSync = nil
        bookStateSyncTask?.cancel()
        bookStateSyncTask = nil
        isInitialBookSyncInFlight = false
        guard userNavigatedSinceOpen, let book else {
            if let onSaved {
                Task { @MainActor in onSaved() }
            }
            return
        }
        enqueueFlushedProgress(book: book, onSaved: onSaved, onSynced: onSynced)
    }

    private func scheduleProgressSave() {
        // Passive WebView render, exact pagination measurement, layout/font/image relayout, and
        // applying remote synced progress must never write saveProgress() or bump updated_at.
        guard shouldScheduleProgressSave(userNavigatedSinceOpen: userNavigatedSinceOpen) else {
            return
        }
        saveProgressTask?.cancel()
        saveProgressTask = Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, self.userNavigatedSinceOpen, let book = self.book else { return }
            let isPdf = book.format.caseInsensitiveCompare("PDF") == .orderedSame
            let secIdx = UInt32(max(0, isPdf ? 0 : self.sectionIndex))
            let loc = self.currentLocator
            let frac = self.overallFraction
            let cur = UInt32(max(1, self.pageCurrent))
            let tot = UInt32(max(1, self.pageTotal))
            let saveTask = BookProgressPersistenceCoordinator.shared.enqueueSave(bookId: book.bookId) {
                _ = try? await ReaderEngineHolder.shared.engine().saveProgress(
                    bookId: book.bookId,
                    sectionIndex: secIdx,
                    locator: loc,
                    fraction: frac,
                    pageCurrent: cur,
                    pageTotal: tot
                )
            }
            await saveTask.value
            guard !Task.isCancelled, self.userNavigatedSinceOpen, self.book?.bookId == book.bookId else { return }
            self.scheduleLowFreqProgressCloudSync(bookId: book.bookId)
        }
    }

    private func scheduleLowFreqProgressCloudSync(bookId: String) {
        let now = ProcessInfo.processInfo.systemUptime
        if lastProgressCloudSyncUptime == nil {
            lastProgressCloudSyncUptime = now
        }
        if let last = lastProgressCloudSyncUptime, now - last >= 60.0 {
            periodicProgressSyncTask?.cancel()
            periodicProgressSyncTask = nil
            lastProgressCloudSyncUptime = now
            CloudSyncActions.triggerDebouncedBookStateSync(bookId: bookId)
            return
        }
        periodicProgressSyncTask?.cancel()
        periodicProgressSyncTask = Task {
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard !Task.isCancelled, self.userNavigatedSinceOpen, self.book?.bookId == bookId else { return }
            self.lastProgressCloudSyncUptime = ProcessInfo.processInfo.systemUptime
            CloudSyncActions.triggerDebouncedBookStateSync(bookId: bookId)
        }
    }

    private func refreshNotes(bookId: String) async {
        notes = (try? await ReaderEngineHolder.shared.engine().listNotes(bookId: bookId)) ?? []
    }
}

private extension String {
    var toInt: Int? { Int(self.trimmingCharacters(in: .whitespacesAndNewlines)) }
}
