import ImageIO
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct ReaderView: View {
    let initialBook: BookSummaryDto
    let systemColorScheme: ColorScheme
    var onBack: () -> Void
    var onLibraryRefreshNeeded: @MainActor @Sendable () -> Void = {}
    var onContentReady: () -> Void = {}

    private let initialSettings: ViewSettingsState?

    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var vm = ReaderViewModel()
    @StateObject private var webController = ReflowWebController()
    @ObservedObject private var tts = AppleTtsPlayer.shared

    @State private var showTts = false
    @State private var showTtsExitConfirm = false
    @State private var showExportShare = false
    @State private var isWideViewport: Bool = ReaderEngineHolder.isTabletLike
    @State private var overlappingSelectionNotes: [BookNoteDto] = []
    @State private var pdfSelection: PdfActiveSelection? = nil
    @State private var didNotifyContentReady = false
    @State private var contentViewportSize: CGSize = .zero
    /// Lemma whose in-reader detail sheet is open. Declared outside the iOS
    /// block because the macOS PDF path reports taps too.
    @State private var vocabDetailLemmaPresented: String?
    /// Selection the presented word card was opened from.
    @State private var vocabCardSource: SelectionPayload?
    /// Word waiting for a confirmation before every source is removed.
    @State private var confirmUnsaveWord: String?
    /// Bumped to make the open card refetch its sources.
    @State private var vocabCardReloadToken = 0
    #if os(iOS)
    @State private var showExpandedSelectionCard = false
    @State private var selectionPillSize: CGSize = .zero
    @State private var selectionCardHeight: CGFloat = 0
    #endif
    /// Bumped when the OS appearance changes, so a reader in System mode re-resolves
    /// its palette even though its own preferredColorScheme overrides the environment.
    @State private var systemAppearanceTick = 0
    /// The OS style as observed from inside this view, which is the only place that sees
    /// the window's real traits while this reader forces its own colour scheme.
    @State private var observedSystemIsDark: Bool? = nil
    @State private var showDelayedSpinner = false
    #if os(macOS)
    @StateObject private var macWindowHolder = MacWindowHolder()
    @State private var hoverLeftEdge = false
    @State private var hoverRightEdge = false
    @State private var showMacToc = false
    @State private var showMacAnnotations = false
    @State private var showMacSearch = false
    @State private var macPdfZoomScale: CGFloat = 1.0

    private var hasAnyMacPopover: Bool {
        showMacToc || showMacAnnotations || showMacSearch || vm.showSettings || showTts
    }

    private var isMacControlsVisible: Bool {
        macWindowHolder.isTopBarHovered || hasAnyMacPopover
    }
    #endif

    init(
        initialBook: BookSummaryDto,
        systemColorScheme: ColorScheme,
        onBack: @escaping () -> Void,
        onLibraryRefreshNeeded: @escaping @MainActor @Sendable () -> Void = {},
        onContentReady: @escaping () -> Void = {}
    ) {
        self.initialBook = initialBook
        self.systemColorScheme = systemColorScheme
        self.onBack = onBack
        self.onLibraryRefreshNeeded = onLibraryRefreshNeeded
        self.onContentReady = onContentReady
        if let engine = try? ReaderEngineHolder.shared.engine(),
           let json = try? engine.getViewSettingsJson(isTablet: ReaderEngineHolder.isTabletLike, bookId: initialBook.bookId) {
            self.initialSettings = ViewSettingsState.fromJson(json)
        } else {
            self.initialSettings = nil
        }
    }

    private var isPdf: Bool {
        (vm.book?.format ?? initialBook.format).caseInsensitiveCompare("PDF") == .orderedSame
    }

    private var effectiveSettings: ViewSettingsState {
        (vm.isLoading ? initialSettings : nil) ?? vm.settings
    }

    private var palette: ResolvedPalette {
        // systemColorScheme is handed down by the root view, which sits outside this
        // reader's own .preferredColorScheme and therefore sees the real system style.
        // Reading it here instead of querying UIKit stopped the two sources disagreeing.
        // `systemAppearanceTick` is read so a reported flip invalidates this value even
        // when the passed-in scheme has not been refreshed yet.
        resolveReaderPalette(
            effectiveSettings,
            isSystemDark: usesDarkSystemAppearance
        )
    }

    /// The OS style, preferring what this view observed directly.
    ///
    /// `systemColorScheme` is passed in from outside, but a full-screen cover does not
    /// inherit the presenter's environment updates, so it can go stale while the reader
    /// is open. The observer inside this view is attached to the window that is actually
    /// on screen, and the tick is a real read of the @State that drives re-evaluation.
    private var usesDarkSystemAppearance: Bool {
        // The comparison against the tick is a genuine read, so SwiftUI records the
        // dependency; `_ = tick` could be treated as not participating.
        let seen = systemAppearanceTick >= 0
        guard seen else { return false }
        // macOS: ask the app's appearance directly. The environment scheme here has
        // already been overwritten by this reader's own preferredColorScheme, so going
        // from System to Light/Dark left the system value stale and the page did not
        // change while the settings panel did.
        #if os(macOS)
        return SystemAppearance.isDark
        #else
        return observedSystemIsDark ?? (systemColorScheme == .dark)
        #endif
    }

    private var tocRefs: [TocRef] {
        vm.toc.map { TocRef(index: Int($0.index), href: $0.href, page: $0.page.map { Int($0) }) }
    }

    private var currentTocIdx: Int {
        findCurrentTocIndex(
            format: vm.book?.format ?? initialBook.format,
            sectionIndex: vm.sectionIndex,
            pdfPageIndex: vm.pdfPageIndex,
            epubSpine: vm.epubSpine,
            toc: tocRefs
        )
    }

    private var currentSectionTitle: String {
        if currentTocIdx >= 0 && currentTocIdx < vm.toc.count {
            return vm.toc[currentTocIdx].title.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    var body: some View {
        attachPresentationSheets(attachLifecycleHandlers(readerBaseBody))
    }

    @ViewBuilder
    private var readerBaseBody: some View {
        let bgColor = Color(hex: palette.bgHex)
        let fgColor = Color(hex: palette.fgHex)
        let chromeColor = fgColor.opacity(0.62)
        let barBgColor = Color.lerp(bgColor, fgColor, fraction: palette.isDark ? 0.07 : 0.04)
        let surfaceHighColor = Color.lerp(bgColor, fgColor, fraction: palette.isDark ? 0.13 : 0.08)

        GeometryReader { geo in
            let wide = geo.size.width >= 760
            #if os(macOS)
            let macTopInset = geo.safeAreaInsets.top
            let macFullWidth = max(1, geo.size.width)
            let macFullHeight = max(1, geo.size.height + macTopInset)
            #else
            let dockSettings = ReaderEngineHolder.isTabletLike && wide
            #endif
            let pdfTwoPage = isPdf && ReaderEngineHolder.isTabletLike && wide

            ZStack(alignment: .topLeading) {
                bgColor.ignoresSafeArea()

                if vm.isLoading {
                    if showDelayedSpinner {
                        ProgressView()
                            .tint(fgColor)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else if let err = vm.errorMessage {
                    VStack(spacing: 12) {
                        Text(err)
                            .font(.body)
                            .foregroundColor(fgColor)
                        Button(L10n.string("reader_back_to_library")) {
                            vm.flushProgress(onSaved: onLibraryRefreshNeeded, onSynced: onLibraryRefreshNeeded)
                            onBack()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let book = vm.book {
                    let isReaderChromeVisible = isPdf || webController.hasPaintedActiveSlot

                    ZStack {
                        VStack(spacing: 0) {
                            #if os(macOS)
                            // Reserve the 48pt transparent top strip for MacReaderTopBarOverlay
                            // (2-line centered title/chapter + hover-revealed unified controls).
                            Color.clear
                                .frame(height: max(48, macTopInset))
                            #else
                            if vm.settings.showHeader {
                                HStack(spacing: 12) {
                                    Text(book.title)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(currentSectionTitle)
                                        .lineLimit(1)
                                }
                                .font(.system(size: vm.settings.headerFooterFontSizeSp))
                                .foregroundColor(chromeColor)
                                .padding(.horizontal, ReaderEngineHolder.isTabletLike ? 24 : 18)
                                .padding(.top, 4)
                                .padding(.bottom, 2)
                                .opacity(isReaderChromeVisible ? 1 : 0)
                                .animation(.easeOut(duration: 0.14), value: isReaderChromeVisible)
                            }
                            #endif

                        ZStack {
                            if isPdf {
                                PdfReaderView(
                                    bookId: book.bookId,
                                    pageCount: vm.pdfPageCount,
                                    currentPage: vm.pdfPageIndex,
                                    twoPageSpread: pdfTwoPage,
                                    keepCoverSingle: vm.pdfKeepCoverSpread,
                                    fitWidth: vm.pdfFitWidth,
                                    isDarkTheme: palette.isDark,
                                    darkBgHex: palette.bgHex,
                                    darkFgHex: palette.fgHex,
                                    highlightQuery: vm.pendingSearchQuery,
                                    cropInsets: vm.activePdfCrop,
                                    notes: vm.notes,
                                    activeSelection: $pdfSelection,
                                    macZoomScale: {
                                        #if os(macOS)
                                        return $macPdfZoomScale
                                        #else
                                        return nil
                                        #endif
                                    }(),
                                    onPageSelected: { page in
                                        if tts.state.active && tts.state.bookId == book.bookId && page != tts.state.section {
                                            pauseAutoFollowIfTtsActive()
                                        }
                                        vm.onPdfPageChanged(page)
                                    },
                                    onNextPage: {
                                        pauseAutoFollowIfTtsActive()
                                        vm.nextPdfPage(step: pdfTwoPage ? 2 : 1)
                                    },
                                    onPrevPage: {
                                        pauseAutoFollowIfTtsActive()
                                        vm.prevPdfPage(step: pdfTwoPage ? 2 : 1)
                                    },
                                    onTap: { nx, ny in
                                        handleReaderTap(normX: nx, normY: ny, pdfTwoPage: pdfTwoPage)
                                    },
                                    onHighlightTap: { noteId in
                                        vm.onHighlightTap(noteId)
                                    },
                                    vocabMarksByPage: vm.pdfVocabMarksByPage,
                                    onVocabTap: { raw in
                                        openVocabFromTap(raw)
                                    },
                                    onSelectionMenuRequested: { nx, top, bot in
                                        #if os(iOS)
                                        vm.requestSelectionMenu(normX: nx, normTop: top, normBottom: bot)
                                        #endif
                                    },
                                    onSelectionMenuDismissed: {
                                        #if os(iOS)
                                        showExpandedSelectionCard = false
                                        vm.dismissSelectionMenu()
                                        #endif
                                    },
                                    onSelectionContextMenu: { nx, ny in
                                        #if os(macOS)
                                        vm.openSelectionContextMenu(normX: nx, normY: ny)
                                        #endif
                                    }
                                )
                            } else {
                                let activeTtsText: String? = (tts.state.active && tts.state.bookId == book.bookId && tts.state.section == vm.sectionIndex && !tts.state.currentText.isEmpty)
                                    ? tts.state.currentText
                                    : nil
                                let totalSections: Int = book.format.caseInsensitiveCompare("EPUB") == .orderedSame
                                    ? max(1, vm.epubSpine.count)
                                    : max(1, Int(book.pageCount ?? UInt32(vm.toc.count)))

                                ReflowWebView(
                                    bookId: book.bookId,
                                    bookTitle: book.title,
                                    format: book.format,
                                    sectionIndex: vm.sectionIndex,
                                    epubSpine: vm.epubSpine,
                                    totalSections: totalSections,
                                    contentRevision: vm.contentRevision,
                                    chineseMode: vm.settings.chineseConversion,
                                    paletteBgHex: palette.bgHex,
                                    paletteFgHex: palette.fgHex,
                                    bridgeConfigJson: vm.buildBridgeConfigJson(
                                        isWideViewport: wide,
                                        isSystemDark: usesDarkSystemAppearance
                                    ),
                                    notes: vm.notes,
                                    vocabLexiconJson: vm.vocabLexiconJson,
                                    pendingAnchor: vm.pendingWebAnchor,
                                    pendingSearchQuery: vm.pendingSearchQuery,
                                    activeTtsText: activeTtsText,
                                    ttsAutoFollow: tts.state.autoFollow,
                                    hasTextSelection: vm.hasTextSelection,
                                    animatePageTurn: true,
                                    controller: webController,
                                    onTap: { nx, ny in
                                        handleReaderTap(normX: nx, normY: ny, pdfTwoPage: false)
                                    },
                                    onChapterBoundary: { dir in
                                        pauseAutoFollowIfTtsActive()
                                        vm.onChapterBoundary(dir)
                                    },
                                    onSeamlessChapterTransition: { newSec, cur, tot, frac, loc in
                                        pauseAutoFollowIfTtsActive()
                                        vm.onSeamlessChapterTransition(
                                            newSectionIndex: newSec,
                                            pageCur: cur,
                                            pageTot: tot,
                                            chapterFraction: frac,
                                            locator: loc
                                        )
                                    },
                                    onPositionChanged: { cur, tot, frac, loc in
                                        vm.onWebPositionChanged(pageCur: cur, pageTot: tot, chapterFraction: frac, locator: loc)
                                    },
                                    onSelectionChanged: { hasSel, nx, top, bot in
                                        vm.onSelectionChanged(hasSelection: hasSel, normX: nx, normTop: top, normBottom: bot)
                                        // Resolve the selection so the pill knows
                                        // whether "collect word" applies.
                                        if hasSel {
                                            extractActiveSelection { payload in
                                                guard let payload else {
                                                    vm.clearVocabSelection()
                                                    return
                                                }
                                                vm.resolveVocabSelection(
                                                    selectedText: payload.quote,
                                                    locator: "range:\(payload.startChar):\(payload.endChar)"
                                                )
                                            }
                                        } else {
                                            vm.clearVocabSelection()
                                        }
                                    },
                                    onSelectionMenuRequested: { nx, top, bot in
                                        #if os(iOS)
                                        vm.requestSelectionMenu(normX: nx, normTop: top, normBottom: bot)
                                        #endif
                                    },
                                    onSelectionMenuDismissed: {
                                        #if os(iOS)
                                        showExpandedSelectionCard = false
                                        vm.dismissSelectionMenu()
                                        #endif
                                    },
                                    onSelectionContextMenu: { nx, ny in
                                        #if os(macOS)
                                        vm.openSelectionContextMenu(normX: nx, normY: ny)
                                        #endif
                                    },
                                    onHighlightTap: { noteId in
                                        vm.onHighlightTap(noteId)
                                    },
                                    onVocabTap: { raw in
                                        openVocabFromTap(raw)
                                    },
                                    onImageTap: { url in
                                        vm.fullscreenImageUrl = url
                                    },
                                    onFootnoteTap: { title, body, nx, top, bot in
                                        vm.showFootnote(title: title, body: body, normX: nx, normTop: top, normBottom: bot)
                                    },
                                    onInternalLink: { href in
                                        pauseAutoFollowIfTtsActive()
                                        vm.jumpToEpubHref(href, webController: webController)
                                    },
                                    onAnchorApplied: {
                                        vm.pendingWebAnchor = nil
                                    },
                                    onSearchHighlightApplied: {
                                        vm.pendingSearchQuery = nil
                                    },
                                    onExactPaginationPending: { layoutKey in
                                        vm.onExactPaginationPending(layoutKey)
                                    },
                                    onExactPaginationReady: { layoutKey, pages in
                                        vm.onExactPaginationReady(layoutKey: layoutKey, pages: pages)
                                    },
                                    onUserNavigate: {
                                        pauseAutoFollowIfTtsActive()
                                    },
                                    onTtsMarkVisible: {
                                        resumeAutoFollowIfOnTtsPage()
                                    }
                                )
                                #if os(macOS)
                                if !isPdf && !webController.hasPaintedActiveSlot {
                                    bgColor
                                        .allowsHitTesting(false)
                                }
                                #endif
                            }

                            if vm.hasTextSelection && vm.showSelectionMenu {
                                let handleHighlight: (String, String) -> Void = { colorId, style in
                                    extractActiveSelection { payload in
                                        guard let payload else { return }
                                        vm.saveSelectionHighlight(payload: payload, color: colorId, style: style, noteText: nil)
                                        clearActiveSelection()
                                    }
                                }
                                let handleAddNote: () -> Void = {
                                    extractActiveSelection { payload in
                                        guard let payload else { return }
                                        vm.pendingNoteEdit = NoteEditorContext(selection: payload, existingNote: nil)
                                        clearActiveSelection()
                                    }
                                }
                                let handleReadFromHere: (() -> Void)? = isPdf ? nil : {
                                    extractActiveSelection { payload in
                                        guard let payload else { return }
                                        let ttsSettings = AppleTtsPlayer.loadBookSettings(bookId: book.bookId)
                                        let snippet = payload.readSnippet.isEmpty ? payload.quote : payload.readSnippet
                                        let targetSection = payload.sectionIndex ?? vm.sectionIndex
                                        clearActiveSelection()
                                        tts.start(
                                            bookId: book.bookId,
                                            bookTitle: book.title,
                                            startSection: targetSection,
                                            settings: ttsSettings,
                                            visibleSnippet: snippet
                                        )
                                    }
                                }
                                let handleCopy: () -> Void = {
                                    extractActiveSelection { payload in
                                        if let payload {
                                            copyToPlatformClipboard(payload.quote)
                                        }
                                        clearActiveSelection()
                                    }
                                }
                                let handleTranslate: () -> Void = {
                                    let anchorX = vm.selectionAnchorX
                                    let topY = vm.selectionTopY
                                    let botY = vm.selectionBottomY
                                    extractActiveSelection { payload in
                                        guard let payload else { return }
                                        #if os(macOS)
                                        vm.dismissSelectionMenu()
                                        #endif
                                        vm.translateSelection(
                                            text: payload.quote,
                                            isPdf: isPdf,
                                            normX: anchorX,
                                            normTop: topY,
                                            normBottom: botY
                                        )
                                    }
                                }
                                // The menu only opens the card; saving happens
                                // on the card itself so a lookup never writes.
                                let handleOpenWordCard: (() -> Void)? =
                                    vm.vocabCollectible?.lemma != nil
                                    ? {
                                        extractActiveSelection { payload in
                                            vocabCardSource = payload.map { source in
                                                var copy = source
                                                copy.bookId = vm.book?.bookId ?? initialBook.bookId
                                                if copy.sectionIndex == nil {
                                                    copy.sectionIndex = isPdf ? vm.pdfPageIndex : vm.sectionIndex
                                                }
                                                return copy
                                            }
                                            clearActiveSelection()
                                            if let lemma = vm.vocabCollectible?.lemma {
                                                vocabDetailLemmaPresented = lemma
                                            }
                                        }
                                    }
                                    : nil

                                #if os(macOS)
                                GeometryReader { contentGeo in
                                    let w = max(1, contentGeo.size.width)
                                    let h = max(1, contentGeo.size.height)
                                    let menuW: CGFloat = 184
                                    let menuH: CGFloat = (!overlappingSelectionNotes.isEmpty ? 277 : 247)
                                        + (isPdf ? 0 : 28)
                                        + (vm.translationAvailable ? 28 : 0)
                                        + (handleOpenWordCard != nil ? 28 : 0)
                                    let clickX = CGFloat(min(1, max(0, vm.selectionMenuAnchorX))) * w
                                    let clickY = CGFloat(min(1, max(0, vm.selectionMenuAnchorY))) * h
                                    let originX = min(max(10, clickX + 4), max(10, w - menuW - 10))
                                    let originY = clickY + menuH + 10 <= h
                                        ? max(10, clickY + 4)
                                        : max(10, min(h - menuH - 10, clickY - menuH - 4))
                                    ZStack(alignment: .topLeading) {
                                        Color.black.opacity(0.001)
                                            .contentShape(Rectangle())
                                            .onTapGesture {
                                                vm.dismissSelectionMenu()
                                            }
                                        MacSelectionContextMenuView(
                                            containerColor: surfaceHighColor,
                                            contentColor: fgColor,
                                            hasOverlappingHighlight: !overlappingSelectionNotes.isEmpty,
                                            onHighlightColor: handleHighlight,
                                            onAddNote: handleAddNote,
                                            onReadFromHere: handleReadFromHere,
                                            onCopy: handleCopy,
                                            onTranslate: vm.translationAvailable ? handleTranslate : nil,
                                            onOpenWordCard: handleOpenWordCard
                                        )
                                        .offset(x: originX, y: originY)
                                    }
                                }
                                #else
                                if vm.translationCard == nil {
                                    let handleQuickHighlight: () -> Void = {
                                        showExpandedSelectionCard = false
                                        let anchorX = vm.selectionAnchorX
                                        let topY = vm.selectionTopY
                                        let botY = vm.selectionBottomY
                                        extractActiveSelection { payload in
                                            guard let payload else { return }
                                            vm.createQuickHighlight(
                                                payload: payload,
                                                anchorX: anchorX,
                                                topY: topY,
                                                bottomY: botY
                                            )
                                            clearActiveSelection()
                                        }
                                    }
                                    let effectiveViewport = (contentViewportSize.width > 1 && contentViewportSize.height > 1)
                                        ? contentViewportSize
                                        : geo.size
                                    let pillY = mobileSelectionPillY(
                                        topNorm: vm.selectionTopY,
                                        bottomNorm: vm.selectionBottomY,
                                        viewportHeight: effectiveViewport.height
                                    )
                                    let fallbackPillW = min(300, max(180, effectiveViewport.width - 24))
                                    let pillW = selectionPillSize.width > 1 ? selectionPillSize.width : fallbackPillW
                                    let pillH = selectionPillSize.height > 1 ? selectionPillSize.height : 38
                                    let pillRect = CGRect(
                                        x: max(0, (effectiveViewport.width - pillW) / 2),
                                        y: pillY,
                                        width: pillW,
                                        height: pillH
                                    )
                                    if showExpandedSelectionCard {
                                        let actionCount = 3
                                            + (vm.translationAvailable ? 1 : 0)
                                            + (!isPdf ? 1 : 0)
                                            + (!overlappingSelectionNotes.isEmpty ? 1 : 0)
                                        let estimatedH = SelectionFullActionsCardView.estimatedHeight(actionCount: actionCount)
                                        let cardHeight = selectionCardHeight > 1 ? selectionCardHeight : estimatedH
                                        let cardLayout = SelectionActionsCardLayout.compute(
                                            viewportSize: effectiveViewport,
                                            pillRect: pillRect,
                                            estimatedCardHeight: cardHeight
                                        )
                                        ZStack(alignment: .topLeading) {
                                            Color.black.opacity(0.001)
                                                .contentShape(Rectangle())
                                                .onTapGesture {
                                                    withAnimation(.easeOut(duration: 0.14)) {
                                                        showExpandedSelectionCard = false
                                                    }
                                                }
                                            SelectionFullActionsCardView(
                                                containerColor: surfaceHighColor,
                                                contentColor: fgColor,
                                                hasOverlappingHighlight: !overlappingSelectionNotes.isEmpty,
                                                translationAvailable: vm.translationAvailable,
                                                onQuickHighlight: handleQuickHighlight,
                                                onAddNote: {
                                                    showExpandedSelectionCard = false
                                                    handleAddNote()
                                                },
                                                onReadFromHere: handleReadFromHere.map { readAction in
                                                    {
                                                        showExpandedSelectionCard = false
                                                        readAction()
                                                    }
                                                },
                                                onCopy: {
                                                    showExpandedSelectionCard = false
                                                    handleCopy()
                                                },
                                                onTranslate: {
                                                    showExpandedSelectionCard = false
                                                    handleTranslate()
                                                },
                                                onOpenWordCard: handleOpenWordCard.map { openCard in
                                                    {
                                                        showExpandedSelectionCard = false
                                                        openCard()
                                                    }
                                                },
                                                cardWidth: cardLayout.cardWidth,
                                                maxHeight: cardLayout.maxCardHeight
                                            )
                                            .background(
                                                GeometryReader { cardGeo in
                                                    Color.clear
                                                        .onAppear {
                                                            if cardGeo.size.height > 1 {
                                                                selectionCardHeight = cardGeo.size.height
                                                            }
                                                        }
                                                        .onChange(of: cardGeo.size.height) { next in
                                                            if next > 1 && abs(next - selectionCardHeight) > 0.5 {
                                                                selectionCardHeight = next
                                                            }
                                                        }
                                                }
                                            )
                                            .offset(x: cardLayout.originX, y: cardLayout.originY)
                                        }
                                    } else {
                                        let selectionPill = SelectionActionPillView(
                                            containerColor: surfaceHighColor,
                                            contentColor: fgColor,
                                            hasOverlappingHighlight: !overlappingSelectionNotes.isEmpty,
                                            translationAvailable: vm.translationAvailable,
                                            onQuickHighlight: handleQuickHighlight,
                                            onAddNote: handleAddNote,
                                            onReadFromHere: handleReadFromHere,
                                            onCopy: handleCopy,
                                            onTranslate: handleTranslate,
                                            onOpenWordCard: handleOpenWordCard,
                                            onDismiss: { clearActiveSelection() },
                                            onShowAllActions: {
                                                withAnimation(.easeOut(duration: 0.16)) {
                                                    showExpandedSelectionCard = true
                                                }
                                            }
                                        )
                                        VStack {
                                            selectionPill
                                                .background(
                                                    GeometryReader { pillGeo in
                                                        Color.clear
                                                            .onAppear { selectionPillSize = pillGeo.size }
                                                            .onChange(of: pillGeo.size) { next in
                                                                selectionPillSize = next
                                                            }
                                                    }
                                                )
                                                .padding(.top, pillY)
                                            Spacer()
                                        }
                                    }
                                }
                                #endif
                            }

                            #if os(iOS)
                            if let quickMenu = vm.quickHighlightMenu {
                                let selViewportH = contentViewportSize.height > 1 ? contentViewportSize.height : geo.size.height
                                let barY = mobileSelectionPillY(
                                    topNorm: quickMenu.topY,
                                    bottomNorm: quickMenu.bottomY,
                                    viewportHeight: selViewportH
                                )
                                VStack {
                                    QuickHighlightColorBarView(
                                        containerColor: surfaceHighColor,
                                        contentColor: fgColor,
                                        selectedColor: quickMenu.note.color,
                                        onSelectColor: { colorId in
                                            vm.updateQuickHighlightColor(colorId)
                                        },
                                        onDelete: {
                                            vm.deleteQuickHighlight()
                                        }
                                    )
                                    .padding(.top, barY)
                                    Spacer()
                                }
                                .transition(.opacity.combined(with: .scale(scale: 0.94)))
                            }
                            #endif

                            if let footnote = vm.footnotePopup {
                                InlineFootnotePopoverView(
                                    popup: footnote,
                                    viewportSize: geo.size,
                                    containerColor: surfaceHighColor,
                                    contentColor: fgColor,
                                    onDismiss: { vm.footnotePopup = nil }
                                )
                            }

                            if let card = vm.translationCard {
                                TranslationCardView(
                                    card: card,
                                    isOffline: vm.isOffline,
                                    viewportSize: (contentViewportSize.width > 1 && contentViewportSize.height > 1)
                                        ? contentViewportSize
                                        : geo.size,
                                    containerColor: surfaceHighColor,
                                    contentColor: fgColor,
                                    onSelectTargetLang: { vm.translateChangingLang($0) },
                                    onCopy: { copyToPlatformClipboard($0) },
                                    onRetry: { vm.retryTranslation() },
                                    onDismiss: {
                                        vm.dismissTranslationCard()
                                        clearActiveSelection()
                                    }
                                )
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(
                            GeometryReader { contentGeo in
                                Color.clear
                                    .onAppear {
                                        contentViewportSize = contentGeo.size
                                    }
                                    .onChange(of: contentGeo.size) { nextSize in
                                        contentViewportSize = nextSize
                                    }
                            }
                        )

                        if vm.settings.showFooter {
                            let leftText: String = {
                                if isPdf {
                                    if let chapLeft = computePdfChapterRemainingPages(
                                        pdfPageIndex: vm.pdfPageIndex,
                                        pdfPageCount: vm.pdfPageCount,
                                        currentTocIdx: currentTocIdx,
                                        toc: tocRefs
                                    ) {
                                        return L10n.format("reader_chapter_remaining_pages_fmt", chapLeft)
                                    }
                                    return L10n.format("reader_remaining_pages_fmt", max(0, vm.pageTotal - vm.pageCurrent))
                                }
                                return L10n.format("reader_chapter_remaining_pages_fmt", max(0, vm.chapterPageTotal - vm.chapterPageCurrent))
                            }()
                            let rightText: String = {
                                if isPdf {
                                    return vm.pageTotal > 0 ? "\(vm.pageCurrent) / \(vm.pageTotal)" : ""
                                }
                                if vm.isExactPaginationReady && vm.pageTotal > 0 {
                                    return "\(vm.pageCurrent) / \(vm.pageTotal)"
                                }
                                return "…"
                            }()

                            HStack {
                                Text(leftText).lineLimit(1)
                                Spacer()
                                if !rightText.isEmpty {
                                    Text(rightText).lineLimit(1)
                                }
                            }
                            .font(.system(size: vm.settings.headerFooterFontSizeSp))
                            .foregroundColor(chromeColor)
                            #if os(macOS)
                            .padding(.horizontal, 36)
                            .padding(.top, 6)
                            .padding(.bottom, 14)
                            #else
                            .padding(.horizontal, ReaderEngineHolder.isTabletLike ? 24 : 18)
                            .padding(.bottom, 4)
                            .padding(.top, 2)
                            #endif
                            .opacity(isReaderChromeVisible ? 1 : 0)
                            .animation(.easeOut(duration: 0.14), value: isReaderChromeVisible)
                        }
                    }

                    #if os(macOS)
                    if !hasAnyMacPopover && !vm.hasTextSelection && vm.footnotePopup == nil {
                        MacEdgePageButtons(
                            fgColor: fgColor,
                            bgColor: barBgColor,
                            hoverLeft: $hoverLeftEdge,
                            hoverRight: $hoverRightEdge,
                            onPrev: { handlePrevKey(pdfStep: pdfTwoPage ? 2 : 1) },
                            onNext: { handleNextKey(pdfStep: pdfTwoPage ? 2 : 1) }
                        )
                    }

                    if let snap = vm.undoSnapshot {
                        VStack {
                            Spacer()
                            MacReaderUndoPill(
                                label: snap.label,
                                isDarkPalette: palette.isDark,
                                onUndo: {
                                    pauseAutoFollowIfTtsActive()
                                    vm.undoLastJump()
                                },
                                onDismiss: { vm.dismissUndoJump() }
                            )
                            .padding(.bottom, 34)
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .zIndex(15)
                    }
                    #endif
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    #if os(iOS)
                    // HUD Overlay (iOS / iPadOS)
                    if vm.showHud {
                        ReaderHudOverlayView(
                            book: book,
                            vm: vm,
                            isPdf: isPdf,
                            isDarkPalette: palette.isDark,
                            isTtsActive: tts.state.active && tts.state.bookId == book.bookId,
                            pageBgColor: bgColor,
                            barBgColor: barBgColor,
                            barFgColor: fgColor,
                            onBack: requestExitReader,
                            onOpenTts: { if !isPdf { showTts = true } },
                            onUndoJump: {
                                pauseAutoFollowIfTtsActive()
                                vm.undoLastJump()
                            }
                        )
                        .transition(.opacity)
                    }

                    // Docked Settings on Wide iPad
                    if vm.showSettings && dockSettings {
                        HStack {
                            Color.black.opacity(0.01)
                                .contentShape(Rectangle())
                                .onTapGesture { vm.showSettings = false }
                            ViewSettingsEditor(
                                settings: vm.settings,
                                isGlobalDefaultMode: false,
                                isTablet: vm.isTablet,
                                isTxt: book.format.caseInsensitiveCompare("TXT") == .orderedSame,
                                isPdf: isPdf,
                                txtEncoding: vm.txtEncoding,
                                txtCustomRegex: vm.txtCustomRegex,
                                pdfFitWidth: vm.pdfFitWidth,
                                pdfKeepCoverSpread: vm.pdfKeepCoverSpread,
                                onUpdateSettings: { vm.updateSettings($0) },
                                onTxtEncodingChange: { vm.setTxtEncoding($0) },
                                onTxtReindexRegex: { vm.reindexTxtWithRegex($0) },
                                onTogglePdfFitWidth: { vm.pdfFitWidth.toggle() },
                                onTogglePdfKeepCover: { vm.pdfKeepCoverSpread.toggle() },
                                onDismiss: { vm.showSettings = false }
                            )
                            .frame(width: 360)
                            .background(barBgColor)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .shadow(color: Color.black.opacity(0.24), radius: 12)
                            .padding(12)
                        }
                    }
                    #endif

                    // Always-visible bottom-left circular TTS control button whenever Read Aloud is active
                    if !isPdf && tts.state.active && tts.state.bookId == book.bookId {
                        let activeSec = isPdf ? vm.pdfPageIndex : vm.sectionIndex
                        let detached = !tts.state.autoFollow || tts.state.section != activeSec
                        VStack {
                            Spacer()
                            HStack {
                                TtsMiniBarView(
                                    ttsState: tts.state,
                                    detachedFromReading: detached,
                                    containerColor: barBgColor,
                                    contentColor: fgColor,
                                    onLocateReadingPosition: {
                                        locateTtsReadingPosition()
                                    },
                                    onOpenTtsPanel: { showTts = true },
                                    onStop: { tts.stop() }
                                )
                                Spacer()
                            }
                            #if os(macOS)
                            .padding(.leading, 24)
                            .padding(.bottom, 34)
                            #else
                            .padding(.leading, 18)
                            .padding(.bottom, vm.showHud ? 88 : 30)
                            .animation(.easeInOut(duration: 0.2), value: vm.showHud)
                            #endif
                        }
                        .zIndex(25)
                    }
                }

                #if os(macOS)
                // Always render the macOS top-bar overlay (including traffic lights) even while loading
                // or showing an error so the window can always be closed, minimized, or zoomed.
                let macActiveBook = vm.book ?? initialBook
                let macHeaderReady = !vm.isLoading && vm.errorMessage == nil && (isPdf || webController.hasPaintedActiveSlot)
                VStack(spacing: 0) {
                    MacReaderTopBarOverlay(
                        book: macActiveBook,
                        currentSectionTitle: currentSectionTitle,
                        currentTocIndex: currentTocIdx,
                        vm: vm,
                        windowHolder: macWindowHolder,
                        isPdf: isPdf,
                        isTtsActive: tts.state.active && tts.state.bookId == macActiveBook.bookId,
                        isDarkPalette: palette.isDark,
                        topInset: macTopInset,
                        fgColor: fgColor,
                        showHeaderTitle: vm.settings.showHeader && macHeaderReady,
                        forceControlsVisible: (vm.isLoading && showDelayedSpinner) || vm.errorMessage != nil || hasAnyMacPopover,
                        showTocPopover: $showMacToc,
                        showAnnotationsPopover: $showMacAnnotations,
                        showSearchPopover: $showMacSearch,
                        showTts: $showTts,
                        pdfZoomScale: macPdfZoomScale,
                        onPdfZoomIn: {
                            macPdfZoomScale = min(4.0, (macPdfZoomScale + 0.25))
                        },
                        onPdfZoomOut: {
                            macPdfZoomScale = max(1.0, (macPdfZoomScale - 0.25))
                        },
                        onCloseWindow: {
                            requestMacCloseReaderWindow()
                        },
                        onMiniaturizeWindow: {
                            macWindowHolder.window?.miniaturize(nil)
                        },
                        onZoomWindow: {
                            guard let win = macWindowHolder.window else { return }
                            if NSEvent.modifierFlags.contains(.option) {
                                win.zoom(nil)
                            } else {
                                win.toggleFullScreen(nil)
                            }
                        },
                        onEditNote: { note in
                            vm.onHighlightTap(note.noteId)
                        },
                        onStartTtsFromCurrentPage: { ttsSettings in
                            startTtsFromCurrentPage(activeBook: macActiveBook, ttsSettings: ttsSettings)
                        },
                        onLocateTtsReading: {
                            locateTtsReadingPosition()
                        },
                        onUserNavigate: {
                            pauseAutoFollowIfTtsActive()
                        }
                    )
                    Spacer(minLength: 0)
                }
                .zIndex(30)
                #endif
            }
            #if os(macOS)
            .frame(width: macFullWidth, height: macFullHeight, alignment: .topLeading)
            .offset(y: -macTopInset)
            #endif
            .onAppear {
                isWideViewport = wide
                #if os(macOS)
                vm.isPdfTwoPageSpread = pdfTwoPage
                #endif
            }
            .onChange(of: wide) { val in
                isWideViewport = val
            }
            #if os(macOS)
            .onChange(of: pdfTwoPage) { val in vm.isPdfTwoPageSpread = val }
            #endif
        }
        .readerToast(
            message: $vm.snackbarMessage,
            duration: 2.4,
            bottomPadding: {
                #if os(macOS)
                44
                #else
                20
                #endif
            }(),
            foreground: bgColor,
            background: fgColor
        )
        .ignoresSafeArea(.keyboard)
        #if os(macOS)
        .background(
            MacWindowBridge(
                frameAutosaveKey: MacWindowFrameKey.reader,
                defaultSize: CGSize(width: 1040, height: 760),
                minSize: CGSize(width: 680, height: 520),
                bookId: vm.book?.bookId ?? initialBook.bookId,
                cascadeMultipleWindows: true,
                trafficLightsVisible: isMacControlsVisible,
                hideSystemTrafficLights: true,
                windowAppearanceOverride: effectiveSettings.colorMode == "system" ? nil : (palette.isDark ? .dark : .light),
                windowHolder: macWindowHolder,
                tracksTopHover: true,
                onKeyDown: { event, hostWin, targetWin in
                    handleMacKeyDown(event: event, hostWin: hostWin, targetWin: targetWin)
                },
                onWindowWillClose: {
                    flushMacProgressOnCloseOnce()
                }
            )
            .ignoresSafeArea()
        )
        .preferredColorScheme(palette.isDark ? .dark : .light)
        #else
        .background(ReaderModalDismissGuard { isDark in
            observedSystemIsDark = isDark
            systemAppearanceTick &+= 1
        })
        // Always an explicit scheme, never nil. Under "System" a nil let each sheet pick
        // up whatever the window had been forced to earlier, so the panels kept the old
        // appearance while the page itself followed the OS. The palette already resolves
        // the OS style, so stating it here is both correct and stable.
        .preferredColorScheme(palette.isDark ? .dark : .light)
        // UIKit does not notify a view whose traits this app has overridden, which is why
        // the delegate callbacks above never fired in System mode. A light poll of the
        // screen's traits is the one signal nothing in this view can mask; it runs only
        // while the reader follows the system, and posts only on an actual flip.
        .onReceive(Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()) { _ in
            guard effectiveSettings.colorMode == "system" else { return }
            let isDark = SystemAppearance.isDark
            guard isDark != (observedSystemIsDark ?? (systemColorScheme == .dark)) else { return }
            observedSystemIsDark = isDark
            systemAppearanceTick &+= 1
        }
        #endif
    }

    @ViewBuilder
    private func attachLifecycleHandlers<Content: View>(_ content: Content) -> some View {
        attachSelectionLifecycleHandlers(
            content
        // The window's own scheme is fixed by the palette, so an OS appearance change
        // never reaches us through the environment. Watch the system directly, and only
        // while following it.
        .onReceive(NotificationCenter.default.publisher(for: SystemAppearance.didChangeNotification)) { _ in
            #if os(iOS)
            observedSystemIsDark = SystemAppearance.isDark
            #endif
            systemAppearanceTick &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerVocabDidChange)) { notification in
            if (notification.object as? String) == "reader" { return }
            vm.refreshVocabLexicon(syncAfterChange: false)
        }
        #if os(iOS)
        .onChange(of: vm.settings.colorMode) { mode in
            if mode == "system" {
                observedSystemIsDark = SystemAppearance.isDark
                systemAppearanceTick &+= 1
            }
        }
        #endif
        .onAppear {
            let liveTts = tts.state
            let activeSec = (liveTts.active && liveTts.bookId == initialBook.bookId) ? liveTts.section : nil
            if activeSec != nil { tts.setAutoFollow(true) }
            vm.isTtsPanelPresented = showTts
            vm.openBook(
                initialBook,
                isTablet: ReaderEngineHolder.isTabletLike,
                activeTtsSection: activeSec,
                initialSettings: initialSettings
            )
            showDelayedSpinner = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                if vm.isLoading { showDelayedSpinner = true }
            }
            checkContentReady()
            #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = effectiveSettings.keepScreenOn
            #elseif os(macOS)
            macWindowHolder.bookId = initialBook.bookId
            hoverLeftEdge = false
            hoverRightEdge = false
            showMacToc = false
            showMacAnnotations = false
            showMacSearch = false
            macWindowHolder.didFlushOnClose = false
            macWindowHolder.isWindowClosing = false
            macWindowHolder.lastRepeatPageTurnTime = 0
            macWindowHolder.setTopBarHovered(false)
            macWindowHolder.reevaluateTopHover(forceSync: true)
            #endif
        }
        .onDisappear {
            #if os(macOS)
            if macWindowHolder.isWindowClosing || macWindowHolder.window == nil {
                macWindowHolder.teardownMonitors()
                flushMacProgressOnCloseOnce()
            }
            #else
            webController.commitPendingTransitionIfNeeded()
            vm.flushProgress(onSaved: onLibraryRefreshNeeded, onSynced: onLibraryRefreshNeeded)
            UIApplication.shared.isIdleTimerDisabled = false
            #endif
        }
        #if os(iOS)
        .onChange(of: vm.settings.keepScreenOn) { keepOn in
            UIApplication.shared.isIdleTimerDisabled = keepOn
        }
        #endif
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                webController.commitPendingTransitionIfNeeded()
                vm.flushProgress(onSaved: onLibraryRefreshNeeded, onSynced: onLibraryRefreshNeeded)
            } else if phase == .active {
                vm.resumeBookStateSync()
                syncWebTtsHighlight(tts.state)
            }
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            webController.commitPendingTransitionIfNeeded()
            vm.flushProgressOnResignActive()
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerAppWillTerminateFlush)) { _ in
            flushMacProgressOnCloseOnce()
        }
        #else
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            webController.commitPendingTransitionIfNeeded()
            vm.flushProgressOnResignActive()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
            webController.commitPendingTransitionIfNeeded()
            vm.flushProgress(onSaved: onLibraryRefreshNeeded, onSynced: onLibraryRefreshNeeded)
        }
        #endif
        .onChange(of: showTts) { presented in
            vm.isTtsPanelPresented = presented
        }
        .onChange(of: tts.state) { newTts in
            syncWebTtsHighlight(newTts)
        }
        .onChange(of: webController.bridgeReadyTick) { _ in
            syncWebTtsHighlight(tts.state)
            checkContentReady()
        }
        .onChange(of: webController.hasPaintedActiveSlot) { _ in
            checkContentReady()
        }
        .onChange(of: vm.isLoading) { _ in
            checkContentReady()
        }
        .onChange(of: vm.book?.bookId) { _ in
            checkContentReady()
        }
        .onChange(of: vm.errorMessage) { _ in
            checkContentReady()
        }
        )
    }

    @ViewBuilder
    private func attachSelectionLifecycleHandlers<Content: View>(_ content: Content) -> some View {
        content
        .onChange(of: vm.hasTextSelection) { hasSel in
            #if os(iOS)
            if !hasSel {
                showExpandedSelectionCard = false
            }
            #endif
            refreshOverlappingSelectionNotes()
        }
        #if os(iOS)
        .onChange(of: vm.showSelectionMenu) { shown in
            if !shown {
                showExpandedSelectionCard = false
            }
        }
        .onChange(of: showExpandedSelectionCard) { expanded in
            if !expanded {
                selectionCardHeight = 0
            }
        }
        #endif
        .onChange(of: vm.selectionTopY) { _ in
            refreshOverlappingSelectionNotes()
        }
        .onChange(of: vm.selectionAnchorX) { _ in
            refreshOverlappingSelectionNotes()
        }
        .onChange(of: vm.notes.count) { _ in
            refreshOverlappingSelectionNotes()
        }
        .onChange(of: pdfSelection) { nextSel in
            if let nextSel {
                vm.onSelectionChanged(
                    hasSelection: true,
                    normX: nextSel.anchorNormX,
                    normTop: nextSel.topNormY,
                    normBottom: nextSel.bottomNormY
                )
                refreshOverlappingSelectionNotes()
                // PDF selections skip the WebView path, so resolve the word here.
                vm.resolveVocabSelection(
                    selectedText: nextSel.text,
                    locator: "range:\(nextSel.startChar):\(nextSel.endChar)"
                )
            } else if isPdf {
                vm.onSelectionChanged(hasSelection: false, normX: 0.5, normTop: 0, normBottom: 0)
                vm.clearVocabSelection()
                overlappingSelectionNotes = []
            }
        }
        .onChange(of: vm.pdfPageIndex) { _ in
            if pdfSelection != nil {
                pdfSelection = nil
            }
        }
        .onChange(of: vm.activePdfCrop) { _ in
            if pdfSelection != nil {
                pdfSelection = nil
            }
        }
    }

    @ViewBuilder
    private func attachPresentationSheets<Content: View>(_ content: Content) -> some View {
        content
        #if os(iOS)
        .sheet(isPresented: $showTts) {
            let activeBook = vm.book ?? initialBook
            NavigationStack {
                TtsPanelView(
                    bookId: activeBook.bookId,
                    bookTitle: activeBook.title,
                    section: isPdf ? vm.pdfPageIndex : vm.sectionIndex,
                    onStartFromCurrentPage: { ttsSettings in
                        startTtsFromCurrentPage(activeBook: activeBook, ttsSettings: ttsSettings)
                    },
                    onLocateReadingPosition: {
                        showTts = false
                        locateTtsReadingPosition()
                    },
                    onDismiss: { showTts = false },
                    showInlineHeader: false
                )
                .navigationTitle(L10n.string("tts_panel_title"))
                .navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
            .readerSheetAppearance(isDark: palette.isDark, grouped: true, interactiveThroughHalf: true)
        }
        .sheet(isPresented: Binding(
            get: { vm.showSettings && !(ReaderEngineHolder.isTabletLike && isWideViewport) },
            set: { if !$0 { vm.showSettings = false } }
        )) {
            let activeBook = vm.book ?? initialBook
            NavigationStack {
                ViewSettingsEditor(
                    settings: vm.settings,
                    isGlobalDefaultMode: false,
                    isTablet: vm.isTablet,
                    isTxt: activeBook.format.caseInsensitiveCompare("TXT") == .orderedSame,
                    isPdf: isPdf,
                    txtEncoding: vm.txtEncoding,
                    txtCustomRegex: vm.txtCustomRegex,
                    pdfFitWidth: vm.pdfFitWidth,
                    pdfKeepCoverSpread: vm.pdfKeepCoverSpread,
                    showInlineHeader: false,
                    onUpdateSettings: { vm.updateSettings($0) },
                    onTxtEncodingChange: { vm.setTxtEncoding($0) },
                    onTxtReindexRegex: { vm.reindexTxtWithRegex($0) },
                    onTogglePdfFitWidth: { vm.pdfFitWidth.toggle() },
                    onTogglePdfKeepCover: { vm.pdfKeepCoverSpread.toggle() },
                    onDismiss: { vm.showSettings = false }
                )
                .navigationTitle(L10n.string("settings_sheet_title"))
                .navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .readerSheetAppearance(isDark: palette.isDark, grouped: true, interactiveThroughHalf: true)
        }
        .sheet(isPresented: $vm.showToc) {
            NavigationStack {
                ReaderTocSheet(
                    toc: vm.toc,
                    currentTocIndex: currentTocIdx,
                    isPdf: isPdf,
                    onSelect: {
                        pauseAutoFollowIfTtsActive()
                        vm.jumpToTocItem($0)
                    },
                    onDismiss: { vm.showToc = false },
                    showInlineHeader: false
                )
                .navigationTitle(L10n.string("panel_title_toc"))
                .navigationBarTitleDisplayMode(.inline)
            }
            .presentationDragIndicator(.visible)
            .readerSheetAppearance(isDark: palette.isDark, grouped: false)
        }
        .sheet(isPresented: $vm.showSearch) {
            ReaderSearchSheet(
                query: vm.searchQuery,
                results: vm.searchResults,
                isSearching: vm.isSearching,
                isPdf: isPdf,
                toc: vm.toc,
                format: vm.book?.format ?? initialBook.format,
                epubSpine: vm.epubSpine,
                onQueryChange: { vm.runSearch($0) },
                onSelectHit: {
                    pauseAutoFollowIfTtsActive()
                    vm.jumpToSearchHit($0)
                },
                onDismiss: { vm.showSearch = false }
            )
            .presentationDragIndicator(.visible)
            .readerSheetAppearance(isDark: palette.isDark, grouped: false)
        }
        .sheet(isPresented: $vm.showNotes) {
            NavigationStack {
                ReaderNotesSheet(
                    notes: vm.notes,
                    toc: vm.toc,
                    isPdf: isPdf,
                    format: vm.book?.format ?? initialBook.format,
                    epubSpine: vm.epubSpine,
                    onJump: {
                        pauseAutoFollowIfTtsActive()
                        vm.jumpToNote($0)
                    },
                    onEdit: { note in
                        vm.showNotes = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            vm.onHighlightTap(note.noteId)
                        }
                    },
                    onDelete: { vm.deleteNote($0) },
                    onAddPageNote: nil,
                    onDismiss: { vm.showNotes = false },
                    showInlineHeader: false
                )
                .navigationTitle(L10n.string("panel_title_notes"))
                .navigationBarTitleDisplayMode(.inline)
            }
            .presentationDragIndicator(.visible)
            .readerSheetAppearance(isDark: palette.isDark, grouped: false)
        }
        #endif
        #if os(macOS)
        .overlay {
            if let lemma = vocabDetailLemmaPresented {
                ZStack {
                    Color.black.opacity(0.08)
                        .ignoresSafeArea()
                        .onTapGesture {
                            vocabDetailLemmaPresented = nil
                            vocabCardSource = nil
                        }
                    WordDetailSheet(
                        lemma: lemma,
                        pendingSource: vocabCardSource,
                        currentBookId: vm.book?.bookId ?? initialBook.bookId,
                        reloadToken: vocabCardReloadToken,
                        onDeleteEntry: { _ in
                            // WordDetailSheet syncs the deleted source's own book.
                            vm.refreshVocabLexicon(syncAfterChange: false)
                        },
                        onCollected: {
                            vm.refreshVocabLexicon(syncAfterChange: true)
                        },
                        onUnsaveWord: { confirmUnsaveWord = lemma },
                        embedded: true
                    )
                    .frame(width: 440)
                    .frame(maxHeight: 560)
                    .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.22), radius: 20, y: 8)
                }
                .zIndex(40)
            }
        }
        .confirmationDialog(
            L10n.string("vocab_unsave_confirm_title"),
            isPresented: Binding(
                get: { confirmUnsaveWord != nil },
                set: { if !$0 { confirmUnsaveWord = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(L10n.string("vocab_unsave_confirm_ok"), role: .destructive) {
                let target = confirmUnsaveWord
                confirmUnsaveWord = nil
                guard let target else { return }
                Task {
                    guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
                    let entries = (try? await engine.vocabEntries(lemma: target)) ?? []
                    let affectedBooks = Set(entries.map(\.bookId).filter { !$0.isEmpty })
                    for entry in entries {
                        _ = try? await engine.vocabRemoveEntry(entryId: entry.entryId)
                    }
                    // A word's sources can live in several books; sync all of them,
                    // not only the book currently open.
                    for bookId in affectedBooks {
                        CloudSyncActions.triggerBookStateSync(bookId: bookId)
                    }
                    vm.refreshVocabLexicon(syncAfterChange: false)
                    vocabCardReloadToken += 1
                    NotificationCenter.default.post(name: .readerVocabDidChange, object: "reader")
                }
            }
            Button(L10n.string("action_cancel"), role: .cancel) { confirmUnsaveWord = nil }
        } message: {
            Text(L10n.string("vocab_unsave_confirm_body"))
        }
        #else
        .sheet(
            isPresented: Binding(
                get: { vocabDetailLemmaPresented != nil },
                set: { presented in
                    if !presented {
                        vocabDetailLemmaPresented = nil
                        vocabCardSource = nil
                    }
                }
            )
        ) {
            if let lemma = vocabDetailLemmaPresented {
                WordDetailSheet(
                    lemma: lemma,
                    pendingSource: vocabCardSource,
                    currentBookId: vm.book?.bookId ?? initialBook.bookId,
                    reloadToken: vocabCardReloadToken,
                    onDeleteEntry: { _ in
                        // WordDetailSheet syncs the deleted source's own book.
                        vm.refreshVocabLexicon(syncAfterChange: false)
                    },
                    onCollected: {
                        // The lexicon changed, so the reader repaints marks.
                        // Keep `vocabCardSource` intact while the sheet is open
                        // so the right-side context bookmark can toggle off/on.
                        vm.refreshVocabLexicon(syncAfterChange: true)
                    },
                    onUnsaveWord: { confirmUnsaveWord = lemma }
                )
                .presentationDragIndicator(.visible)
                .readerSheetAppearance(isDark: palette.isDark, grouped: true)
                .confirmationDialog(
                    L10n.string("vocab_unsave_confirm_title"),
                    isPresented: Binding(
                        get: { confirmUnsaveWord != nil },
                        set: { if !$0 { confirmUnsaveWord = nil } }
                    ),
                    titleVisibility: .visible
                ) {
                    Button(L10n.string("vocab_unsave_confirm_ok"), role: .destructive) {
                        let target = confirmUnsaveWord
                        confirmUnsaveWord = nil
                        guard let target else { return }
                        Task {
                            guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
                            let entries = (try? await engine.vocabEntries(lemma: target)) ?? []
                            let affectedBooks = Set(entries.map(\.bookId).filter { !$0.isEmpty })
                            for entry in entries {
                                _ = try? await engine.vocabRemoveEntry(entryId: entry.entryId)
                            }
                            for bookId in affectedBooks {
                                CloudSyncActions.triggerBookStateSync(bookId: bookId)
                            }
                            // Keep the card open and let it reload so the
                            // bookmark flips back to hollow.
                            vm.refreshVocabLexicon(syncAfterChange: false)
                            vocabCardReloadToken += 1
                            NotificationCenter.default.post(name: .readerVocabDidChange, object: "reader")
                        }
                    }
                    Button(L10n.string("action_cancel"), role: .cancel) { confirmUnsaveWord = nil }
                } message: {
                    Text(L10n.string("vocab_unsave_confirm_body"))
                }
            }
        }
        #endif
        .sheet(item: $vm.pendingNoteEdit) { ctx in
            let isPage = ctx.isPageNote || (ctx.existingNote?.locator.hasPrefix("page:") == true)
            let pageIdx = ctx.existingNote.map { Int($0.sectionIndex) } ?? vm.pdfPageIndex
            NoteEditorSheet(
                quote: ctx.selection?.quote,
                existingNote: ctx.existingNote,
                isPageNote: isPage,
                defaultTitle: isPage ? vm.defaultPdfPageNoteTitle(pageIndex: pageIdx) : nil,
                defaultColor: vm.defaultHighlightColor,
                onSave: { title, color, style, body in
                    if let existing = ctx.existingNote {
                        vm.updateExistingNote(existing, color: color, style: style, noteText: body, title: isPage ? title : nil)
                    } else if ctx.isPageNote {
                        vm.savePageNote(title: title, color: color, noteText: body)
                    } else if let sel = ctx.selection {
                        vm.saveSelectionHighlight(payload: sel, color: color, style: style, noteText: body)
                    }
                },
                onDeleteExisting: ctx.existingNote.map { note in
                    {
                        vm.deleteNote(note)
                        vm.pendingNoteEdit = nil
                    }
                },
                onDismiss: { vm.pendingNoteEdit = nil }
            )
            #if os(iOS)
            .readerSheetAppearance(isDark: palette.isDark, grouped: false)
            #endif
        }
        .sheet(isPresented: $vm.showPdfCropEditor) {
            if let book = vm.book, isPdf {
                PdfCropEditorSheet(
                    bookId: book.bookId,
                    pageIndex: vm.pdfPageIndex,
                    isDarkTheme: palette.isDark,
                    darkBgHex: palette.bgHex,
                    darkFgHex: palette.fgHex,
                    initialCrop: vm.activePdfCrop,
                    onApply: { nextCrop in
                        vm.setActivePdfCrop(nextCrop)
                        vm.showPdfCropEditor = false
                    },
                    onDismiss: {
                        vm.showPdfCropEditor = false
                    }
                )
                #if os(iOS)
                .readerSheetAppearance(isDark: palette.isDark, grouped: false)
                #endif
            }
        }
        .sheet(item: Binding(
            get: { vm.fullscreenImageUrl.map { IdentifiableString($0) } },
            set: { if $0 == nil { vm.fullscreenImageUrl = nil } }
        )) { wrap in
            EpubImageLightboxSheet(
                imageUrl: wrap.value,
                bookId: vm.book?.bookId ?? initialBook.bookId,
                onDismiss: { vm.fullscreenImageUrl = nil }
            )
        }
        .alert(L10n.string("tts_exit_confirm_title"), isPresented: $showTtsExitConfirm) {
            Button(L10n.string("tts_exit_confirm_action"), role: .destructive) {
                tts.stop()
                #if os(macOS)
                flushMacProgressOnCloseOnce()
                DispatchQueue.main.async {
                    onBack()
                    if let win = macWindowHolder.window, win.isVisible {
                        win.close()
                    }
                }
                #else
                vm.showHud = false
                webController.commitPendingTransitionIfNeeded()
                vm.flushProgress(onSaved: onLibraryRefreshNeeded, onSynced: onLibraryRefreshNeeded)
                DispatchQueue.main.async {
                    onBack()
                }
                #endif
            }
            Button(L10n.string("action_cancel"), role: .cancel) {}
        } message: {
            Text(L10n.string("tts_exit_confirm_body"))
        }
    }

    private func openVocabFromTap(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if trimmed.hasPrefix("{"),
           let data = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let lemma = (obj["lemma"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !lemma.isEmpty
        {
            let startChar = (obj["startChar"] as? NSNumber)?.intValue ?? -1
            let endChar = (obj["endChar"] as? NSNumber)?.intValue ?? -1
            let sectionIndex = (obj["sectionIndex"] as? NSNumber)?.intValue
                ?? (isPdf ? vm.pdfPageIndex : vm.sectionIndex)
            let rawQuote = (obj["quote"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let quote = (rawQuote?.isEmpty == false ? rawQuote! : lemma)
            if startChar >= 0, endChar > startChar {
                vocabCardSource = SelectionPayload(
                    quote: quote,
                    startChar: startChar,
                    endChar: endChar,
                    readSnippet: quote,
                    sectionIndex: sectionIndex,
                    contextText: obj["contextText"] as? String,
                    contextStart: (obj["contextStart"] as? NSNumber)?.intValue,
                    contextEnd: (obj["contextEnd"] as? NSNumber)?.intValue,
                    bookId: vm.book?.bookId ?? initialBook.bookId
                )
            } else {
                vocabCardSource = nil
            }
            vocabDetailLemmaPresented = lemma
            return
        }
        vocabCardSource = nil
        vocabDetailLemmaPresented = trimmed
    }

    private func extractActiveSelection(completion: @escaping (SelectionPayload?) -> Void) {
        if isPdf {
            completion(pdfSelection?.toSelectionPayload())
        } else {
            webController.extractSelection(completion: completion)
        }
    }

    #if os(iOS)
    private func mobileSelectionPillY(topNorm: Float, bottomNorm: Float, viewportHeight: CGFloat) -> CGFloat {
        let topPx = CGFloat(topNorm) * viewportHeight
        let botPx = CGFloat(bottomNorm) * viewportHeight
        return topPx >= 78 ? max(8, topPx - 66) : min(max(8, viewportHeight - 52), botPx + 26)
    }
    #endif

    private func clearActiveSelection() {
        if isPdf {
            pdfSelection = nil
            vm.onSelectionChanged(hasSelection: false, normX: 0.5, normTop: 0, normBottom: 0)
        } else {
            webController.clearSelection()
        }
    }

    private func refreshOverlappingSelectionNotes() {
        guard vm.hasTextSelection else {
            overlappingSelectionNotes = []
            return
        }
        if isPdf {
            if let sel = pdfSelection {
                overlappingSelectionNotes = vm.findOverlappingNotes(
                    startChar: sel.startChar,
                    endChar: sel.endChar,
                    sectionIndex: sel.pageIndex
                )
            } else {
                overlappingSelectionNotes = []
            }
            return
        }
        webController.extractSelection { payload in
            if let payload {
                overlappingSelectionNotes = vm.findOverlappingNotes(startChar: payload.startChar, endChar: payload.endChar)
            } else {
                overlappingSelectionNotes = []
            }
        }
    }

    private func startTtsFromCurrentPage(activeBook: BookSummaryDto, ttsSettings: TtsUserSettings) {
        guard !isPdf else { return }
        webController.getVisibleAnchorSnippet { snippet in
            tts.start(
                bookId: activeBook.bookId,
                bookTitle: activeBook.title,
                startSection: vm.sectionIndex,
                settings: ttsSettings,
                visibleSnippet: snippet
            )
        }
    }

    #if os(macOS)
    private func flushMacProgressOnCloseOnce() {
        guard !macWindowHolder.didFlushOnClose else { return }
        macWindowHolder.didFlushOnClose = true
        webController.commitPendingTransitionIfNeeded()
        vm.flushProgress(onSaved: onLibraryRefreshNeeded, onSynced: onLibraryRefreshNeeded)
    }

    private func requestMacCloseReaderWindow() {
        let activeId = vm.book?.bookId ?? initialBook.bookId
        if tts.state.active && tts.state.bookId == activeId {
            if let win = macWindowHolder.window, win.attachedSheet == nil {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = L10n.string("tts_exit_confirm_title")
                alert.informativeText = L10n.string("tts_exit_confirm_body_mac")
                let confirmBtn = alert.addButton(withTitle: L10n.string("tts_exit_confirm_action"))
                confirmBtn.hasDestructiveAction = true
                alert.addButton(withTitle: L10n.string("action_cancel"))
                alert.beginSheetModal(for: win) { response in
                    if response == .alertFirstButtonReturn {
                        tts.stop()
                        flushMacProgressOnCloseOnce()
                        DispatchQueue.main.async {
                            onBack()
                            if win.isVisible {
                                win.close()
                            }
                        }
                    }
                }
            } else {
                showTtsExitConfirm = true
            }
        } else {
            flushMacProgressOnCloseOnce()
            onBack()
        }
    }
    #endif

    private func requestExitReader() {
        let activeBookId = vm.book?.bookId ?? initialBook.bookId
        if tts.state.active && tts.state.bookId == activeBookId {
            showTtsExitConfirm = true
        } else {
            vm.showHud = false
            webController.commitPendingTransitionIfNeeded()
            vm.flushProgress(onSaved: onLibraryRefreshNeeded, onSynced: onLibraryRefreshNeeded)
            onBack()
        }
    }

    private func pauseAutoFollowIfTtsActive() {
        vm.markUserNavigated()
        guard !isPdf else { return }
        let activeBookId = vm.book?.bookId ?? initialBook.bookId
        if tts.state.active && tts.state.bookId == activeBookId && tts.state.autoFollow {
            tts.setAutoFollow(false)
        }
    }

    private func resumeAutoFollowIfOnTtsPage() {
        guard !isPdf else { return }
        let activeBookId = vm.book?.bookId ?? initialBook.bookId
        guard tts.state.active, tts.state.bookId == activeBookId, !tts.state.autoFollow else { return }
        if tts.state.section == vm.sectionIndex {
            tts.setAutoFollow(true)
        }
    }

    private func locateTtsReadingPosition() {
        guard !isPdf else { return }
        let activeBookId = vm.book?.bookId ?? initialBook.bookId
        guard tts.state.active && tts.state.bookId == activeBookId else { return }
        tts.setAutoFollow(true)
        if tts.state.section != vm.sectionIndex {
            vm.jumpToSection(tts.state.section, pendingAnchor: nil)
        } else if !tts.state.currentText.isEmpty {
            webController.highlightTtsText(tts.state.currentText, autoFollow: true)
        }
    }

    private func checkContentReady() {
        guard !didNotifyContentReady else { return }
        let ready = vm.errorMessage != nil ||
            (!vm.isLoading && vm.book != nil && (isPdf || webController.hasPaintedActiveSlot))
        if ready {
            didNotifyContentReady = true
            vm.notifyFirstPaintReady()
            onContentReady()
        }
    }

    private func syncWebTtsHighlight(_ ttsState: TtsPlaybackState) {
        guard !isPdf, !vm.isLoading else { return }
        let activeBookId = vm.book?.bookId ?? initialBook.bookId
        if ttsState.active && ttsState.bookId == activeBookId {
            if ttsState.autoFollow && ttsState.section != vm.sectionIndex {
                vm.jumpToSection(ttsState.section, pendingAnchor: nil)
            } else if webController.bridgeReady && ttsState.section == vm.sectionIndex && !ttsState.currentText.isEmpty {
                if ttsState.autoFollow {
                    vm.markUserNavigated()
                }
                webController.highlightTtsText(ttsState.currentText, autoFollow: ttsState.autoFollow)
            }
        } else if webController.bridgeReady {
            webController.clearTtsHighlight()
        }
    }

    private func handleReaderTap(normX: Float, normY: Float, pdfTwoPage: Bool) {
        if vm.hasTextSelection {
            clearActiveSelection()
            vm.hasTextSelection = false
            return
        }
        #if os(iOS)
        if vm.quickHighlightMenu != nil {
            vm.dismissQuickHighlightMenu()
            return
        }
        #endif
        if vm.footnotePopup != nil {
            vm.footnotePopup = nil
            return
        }
        if vm.showSettings {
            vm.showSettings = false
            return
        }
        if showTts {
            showTts = false
            return
        }
        #if os(macOS)
        if showMacToc || showMacAnnotations || showMacSearch {
            showMacToc = false
            showMacAnnotations = false
            showMacSearch = false
            return
        }
        if vm.showHud {
            vm.showHud = false
            vm.pendingSearchQuery = nil
            if !isPdf { webController.clearSearchHighlight() }
            macWindowHolder.reevaluateTopHover(forceSync: true)
            return
        }
        macWindowHolder.reevaluateTopHover(forceSync: true)
        let step = pdfTwoPage ? 2 : 1
        let clearCenterSearch = {
            vm.pendingSearchQuery = nil
            if !isPdf { webController.clearSearchHighlight() }
        }
        if normX < 0.08 {
            pauseAutoFollowIfTtsActive()
            if isPdf { vm.prevPdfPage(step: step) } else { webController.prevPage() }
        } else if normX > 0.92 {
            pauseAutoFollowIfTtsActive()
            if isPdf { vm.nextPdfPage(step: step) } else { webController.nextPage() }
        } else {
            clearCenterSearch()
        }
        #else
        let step = pdfTwoPage ? 2 : 1
        let toggleHud = {
            if !vm.showHud {
                vm.expireUndoIfNeeded()
            }
            vm.showHud.toggle()
            vm.pendingSearchQuery = nil
            if !isPdf { webController.clearSearchHighlight() }
        }
        if normX < 0.10 {
            pauseAutoFollowIfTtsActive()
            if isPdf { vm.prevPdfPage(step: step) } else { webController.prevPage() }
        } else if normX > 0.90 {
            pauseAutoFollowIfTtsActive()
            if isPdf { vm.nextPdfPage(step: step) } else { webController.nextPage() }
        } else {
            toggleHud()
        }
        #endif
    }

    private func handleNextKey(pdfStep: Int = 1) {
        #if os(macOS)
        if vm.showHud { vm.showHud = false }
        macWindowHolder.reevaluateTopHover(forceSync: true)
        #endif
        pauseAutoFollowIfTtsActive()
        let pdfMode = (vm.book?.format ?? initialBook.format).caseInsensitiveCompare("PDF") == .orderedSame
        if pdfMode { vm.nextPdfPage(step: pdfStep) } else { webController.nextPage() }
    }

    private func handlePrevKey(pdfStep: Int = 1) {
        #if os(macOS)
        if vm.showHud { vm.showHud = false }
        macWindowHolder.reevaluateTopHover(forceSync: true)
        #endif
        pauseAutoFollowIfTtsActive()
        let pdfMode = (vm.book?.format ?? initialBook.format).caseInsensitiveCompare("PDF") == .orderedSame
        if pdfMode { vm.prevPdfPage(step: pdfStep) } else { webController.prevPage() }
    }

    #if os(macOS)
    private func handleMacKeyDown(event: NSEvent, hostWin: NSWindow, targetWin: NSWindow) -> NSEvent? {
        if hostWin.attachedSheet != nil
            || vm.pendingNoteEdit != nil || vm.fullscreenImageUrl != nil
        {
            return event
        }

        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let isEditingText: Bool = {
            if let tv = targetWin.firstResponder as? NSTextView, tv.isEditable { return true }
            if let tv = hostWin.firstResponder as? NSTextView, tv.isEditable { return true }
            return false
        }()

        // macOS standard reader shortcuts with Command modifier
        if mods == .command {
            if (chars == "c" || event.keyCode == 8),
               !isEditingText,
               isPdf,
               let sel = pdfSelection,
               !sel.text.isEmpty
            {
                copyToPlatformClipboard(sel.text)
                // Generic copy confirmation: this is PDF text selection, not an export.
                vm.snackbarMessage = L10n.string("reader_copied_toast")
                return nil
            }
            if chars == "w" {
                requestMacCloseReaderWindow()
                return nil
            }
            if chars == "m" {
                hostWin.miniaturize(nil)
                return nil
            }
            if chars == "f" {
                showMacToc = false
                showMacAnnotations = false
                showTts = false
                vm.showSettings = false
                showMacSearch = true
                return nil
            }
            if chars == "d" {
                vm.toggleBookmark()
                return nil
            }
            if chars == "\\" {
                let next = !showMacToc
                showMacAnnotations = false
                showMacSearch = false
                showTts = false
                vm.showSettings = false
                showMacToc = next
                return nil
            }
            return event
        }

        if isEditingText {
            if event.keyCode == 53 && showMacSearch {
                showMacSearch = false
                return nil
            }
            return event
        }

        if mods.contains(.command) || mods.contains(.control) || mods.contains(.option) {
            return event
        }

        let pdfStep = vm.isPdfTwoPageSpread ? 2 : 1
        let shouldFirePaging = {
            if event.isARepeat {
                let now = ProcessInfo.processInfo.systemUptime
                if now - macWindowHolder.lastRepeatPageTurnTime < 0.16 {
                    return false
                }
                macWindowHolder.lastRepeatPageTurnTime = now
            } else {
                macWindowHolder.lastRepeatPageTurnTime = ProcessInfo.processInfo.systemUptime
            }
            return true
        }
        let turnNext = {
            if shouldFirePaging() {
                handleNextKey(pdfStep: pdfStep)
            }
        }
        let turnPrev = {
            if shouldFirePaging() {
                handlePrevKey(pdfStep: pdfStep)
            }
        }

        switch event.keyCode {
        case 124, 125, 121: // Right, Down, PageDown
            turnNext()
            return nil
        case 123, 126, 116: // Left, Up, PageUp
            turnPrev()
            return nil
        case 49: // Space (Shift+Space -> previous page)
            if mods.contains(.shift) {
                turnPrev()
            } else {
                turnNext()
            }
            return nil
        case 53: // Escape
            if vm.hasTextSelection {
                clearActiveSelection()
                return nil
            }
            if vm.pendingSearchQuery != nil {
                vm.pendingSearchQuery = nil
                return nil
            }
            if !isPdf {
                webController.clearSearchHighlight()
            }
            if vm.footnotePopup != nil {
                vm.footnotePopup = nil
                return nil
            }
            if vm.showSettings {
                vm.showSettings = false
                return nil
            }
            if showTts {
                showTts = false
                return nil
            }
            if showMacToc || showMacAnnotations || showMacSearch {
                showMacToc = false
                showMacAnnotations = false
                showMacSearch = false
                return nil
            }
            if vm.showHud {
                vm.showHud = false
                return nil
            }
            return event
        default:
            if let special = event.specialKey {
                switch special {
                case .rightArrow, .downArrow, .pageDown:
                    turnNext()
                    return nil
                case .leftArrow, .upArrow, .pageUp:
                    turnPrev()
                    return nil
                default:
                    break
                }
            }
            if chars == "j" {
                turnNext()
                return nil
            }
            if chars == "k" {
                turnPrev()
                return nil
            }
            return event
        }
    }
    #endif
}

#if os(macOS)
private struct MacEdgePageButtons: View {
    let fgColor: Color
    let bgColor: Color
    @Binding var hoverLeft: Bool
    @Binding var hoverRight: Bool
    var onPrev: () -> Void
    var onNext: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            edgeStrip(systemName: "chevron.left", hovering: $hoverLeft, action: onPrev)
            Spacer()
            edgeStrip(systemName: "chevron.right", hovering: $hoverRight, action: onNext)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func edgeStrip(systemName: String, hovering: Binding<Bool>, action: @escaping () -> Void) -> some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
            Button(action: action) {
                Image(systemName: systemName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(fgColor)
                    .frame(width: 36, height: 56)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(bgColor.opacity(0.86))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(fgColor.opacity(0.16), lineWidth: 1)
                            )
                            .shadow(color: Color.black.opacity(0.14), radius: 6, y: 2)
                    )
            }
            .buttonStyle(.plain)
            .opacity(hovering.wrappedValue ? 0.88 : 0.0)
            .animation(.easeInOut(duration: 0.16), value: hovering.wrappedValue)
        }
        .frame(width: 52, height: 140)
        .onHover { over in
            hovering.wrappedValue = over
        }
    }
}
#endif

private struct ReaderHudOverlayView: View {
    let book: BookSummaryDto
    @ObservedObject var vm: ReaderViewModel
    let isPdf: Bool
    let isDarkPalette: Bool
    let isTtsActive: Bool
    let pageBgColor: Color
    let barBgColor: Color
    let barFgColor: Color
    var onBack: () -> Void
    var onOpenTts: () -> Void
    var onUndoJump: () -> Void

    private var isBookmarked: Bool {
        let sec = UInt32(max(0, isPdf ? vm.pdfPageIndex : vm.sectionIndex))
        return vm.notes.contains { $0.noteType == "bookmark" && $0.sectionIndex == sec && $0.locator == vm.currentLocator }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top floating glass chrome bar
            HStack(spacing: 10) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(barFgColor)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                        .readerHudCircleChrome(isDark: isDarkPalette, bgColor: barBgColor, fgColor: barFgColor)
                }
                .buttonStyle(ReaderHudPressStyle())
                .help(L10n.string("reader_back_to_library"))

                Text(book.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(barFgColor)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 2) {
                    Button { vm.toggleBookmark() } label: {
                        Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                            .font(.system(size: 15.5, weight: .medium))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(isBookmarked ? Color.orange : barFgColor)
                            .frame(width: 38, height: 38)
                            .contentShape(Circle())
                    }
                    .buttonStyle(ReaderHudPressStyle())
                    .help(L10n.string(isBookmarked ? "reader_hud_bookmark_remove" : "reader_hud_bookmark_add"))

                    Button { vm.showSearch = true } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 15.5, weight: .medium))
                            .foregroundStyle(barFgColor)
                            .frame(width: 38, height: 38)
                            .contentShape(Circle())
                    }
                    .buttonStyle(ReaderHudPressStyle())
                    .help(L10n.string("reader_hud_search"))

                    if !isPdf {
                        Button(action: onOpenTts) {
                            Image(systemName: isTtsActive ? "waveform" : "speaker.wave.2")
                                .font(.system(size: 15.5, weight: .medium))
                                .symbolRenderingMode(.hierarchical)
                                .foregroundStyle(isTtsActive ? Color.accentColor : barFgColor)
                                .frame(width: 38, height: 38)
                                .contentShape(Circle())
                        }
                        .buttonStyle(ReaderHudPressStyle())
                        .help(L10n.string("reader_hud_tts"))
                    }

                    if isPdf {
                        let hasCrop = !vm.activePdfCrop.isEmpty
                        Button { vm.showPdfCropEditor = true } label: {
                            Image(systemName: "crop")
                                .font(.system(size: 15.5, weight: .medium))
                                .foregroundStyle(hasCrop ? Color.accentColor : barFgColor)
                                .frame(width: 38, height: 38)
                                .contentShape(Circle())
                        }
                        .buttonStyle(ReaderHudPressStyle())
                        .help(L10n.string("reader_pdf_crop_title"))
                    }
                }
                .padding(.horizontal, 4)
                .frame(height: 40)
                .readerHudCapsuleChrome(isDark: isDarkPalette, bgColor: barBgColor, fgColor: barFgColor)
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 12)
            .background(
                LinearGradient(
                    colors: [
                        pageBgColor.opacity(0.95),
                        pageBgColor.opacity(0.76),
                        pageBgColor.opacity(0.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea(edges: .top)
            )

            Spacer(minLength: 0)

            // Floating undo pill above dock
            if let snap = vm.undoSnapshot {
                HStack(spacing: 8) {
                    Button {
                        onUndoJump()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.caption.weight(.semibold))
                            Text(L10n.format("reader_return_undo_fmt", snap.label))
                                .font(.caption.weight(.medium))
                        }
                        .foregroundStyle(barFgColor)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(ReaderHudPressStyle())

                    Button {
                        vm.dismissUndoJump()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(barFgColor.opacity(0.55))
                            .padding(.trailing, 10)
                    }
                    .buttonStyle(.plain)
                }
                .readerHudCapsuleChrome(isDark: isDarkPalette, bgColor: barBgColor, fgColor: barFgColor)
                .padding(.bottom, 10)
            }

            // Bottom floating icon-only reading dock
            HStack(spacing: 10) {
                dockActionButton(
                    icon: "list.bullet",
                    title: L10n.string("reader_hud_toc"),
                    helpKey: "reader_hud_toc",
                    action: { vm.showToc = true }
                )

                dockActionButton(
                    icon: "highlighter",
                    title: L10n.string("reader_hud_annotations"),
                    helpKey: "reader_hud_notes",
                    action: { vm.showNotes = true }
                )

                dockActionButton(
                    icon: "textformat.size",
                    title: L10n.string("reader_hud_settings_short"),
                    helpKey: "reader_hud_settings",
                    action: { vm.showSettings = true }
                )
            }
            .foregroundStyle(barFgColor)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .readerHudCardChrome(cornerRadius: 22, isDark: isDarkPalette, bgColor: barBgColor, fgColor: barFgColor)
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
    }

    private func dockActionButton(
        icon: String,
        title: String,
        helpKey: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(barFgColor)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(barFgColor.opacity(isDarkPalette ? 0.09 : 0.055))
                )
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(ReaderHudPressStyle())
        .accessibilityLabel(title)
        .help(L10n.string(helpKey))
    }
}

private struct ReaderHudPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1.0)
            .opacity(configuration.isPressed ? 0.78 : 1.0)
            .animation(.easeOut(duration: 0.13), value: configuration.isPressed)
    }
}

private extension View {
    @ViewBuilder
    func readerHudCircleChrome(isDark: Bool, bgColor: Color, fgColor: Color) -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: Circle())
        } else {
            self.background(
                Circle()
                    .fill(.ultraThinMaterial)
                    .overlay(Circle().fill(bgColor.opacity(isDark ? 0.45 : 0.55)))
                    .overlay(Circle().stroke(fgColor.opacity(isDark ? 0.16 : 0.10), lineWidth: 0.5))
                    .shadow(color: Color.black.opacity(isDark ? 0.34 : 0.12), radius: 8, y: 3)
            )
        }
        #else
        self.background(
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(Circle().fill(bgColor.opacity(isDark ? 0.50 : 0.62)))
                .overlay(Circle().stroke(fgColor.opacity(isDark ? 0.16 : 0.10), lineWidth: 0.5))
                .shadow(color: Color.black.opacity(isDark ? 0.30 : 0.12), radius: 8, y: 3)
        )
        #endif
    }

    @ViewBuilder
    func readerHudCapsuleChrome(isDark: Bool, bgColor: Color, fgColor: Color) -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: Capsule())
        } else {
            self.background(
                Capsule(style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(Capsule(style: .continuous).fill(bgColor.opacity(isDark ? 0.45 : 0.55)))
                    .overlay(Capsule(style: .continuous).stroke(fgColor.opacity(isDark ? 0.16 : 0.10), lineWidth: 0.5))
                    .shadow(color: Color.black.opacity(isDark ? 0.34 : 0.12), radius: 8, y: 3)
            )
        }
        #else
        self.background(
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(Capsule(style: .continuous).fill(bgColor.opacity(isDark ? 0.50 : 0.62)))
                .overlay(Capsule(style: .continuous).stroke(fgColor.opacity(isDark ? 0.16 : 0.10), lineWidth: 0.5))
                .shadow(color: Color.black.opacity(isDark ? 0.30 : 0.12), radius: 8, y: 3)
        )
        #endif
    }

    @ViewBuilder
    func readerHudCardChrome(cornerRadius: CGFloat, isDark: Bool, bgColor: Color, fgColor: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #if os(iOS)
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(
                shape
                    .fill(.ultraThinMaterial)
                    .overlay(shape.fill(bgColor.opacity(isDark ? 0.52 : 0.66)))
                    .overlay(shape.stroke(fgColor.opacity(isDark ? 0.16 : 0.10), lineWidth: 0.5))
                    .shadow(color: Color.black.opacity(isDark ? 0.40 : 0.14), radius: 14, y: 6)
            )
        }
        #else
        self.background(
            shape
                .fill(.ultraThinMaterial)
                .overlay(shape.fill(bgColor.opacity(isDark ? 0.58 : 0.72)))
                .overlay(shape.stroke(fgColor.opacity(isDark ? 0.16 : 0.10), lineWidth: 0.5))
                .shadow(color: Color.black.opacity(isDark ? 0.36 : 0.14), radius: 14, y: 6)
        )
        #endif
    }
}

private struct IdentifiableString: Identifiable {
    let value: String
    var id: String { value }
    init(_ value: String) { self.value = value }
}

private func copyToPlatformClipboard(_ text: String) {
    #if canImport(UIKit)
    UIPasteboard.general.string = text
    #elseif canImport(AppKit)
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.setString(text, forType: .string)
    #endif
}

#if os(iOS)
private struct ReaderModalDismissGuard: UIViewControllerRepresentable {
    /// Called with the system's light/dark state whenever the reader's own traits change.
    var onSystemStyleChange: (Bool) -> Void = { _ in }

    func makeUIViewController(context: Context) -> GuardViewController {
        GuardViewController()
    }

    func updateUIViewController(_ uiViewController: GuardViewController, context: Context) {
        uiViewController.applyModalGuard()
        uiViewController.onSystemStyleChange = onSystemStyleChange
    }

    final class GuardViewController: UIViewController {
        var onSystemStyleChange: (Bool) -> Void = { _ in }
        private var lastReportedStyle: UIUserInterfaceStyle = .unspecified

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            applyModalGuard()
            reportStyleIfNeeded()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            applyModalGuard()
            reportStyleIfNeeded()
        }

        override func traitCollectionDidChange(_ previous: UITraitCollection?) {
            super.traitCollectionDidChange(previous)
            reportStyleIfNeeded()
        }

        /// Reports the *device* style, not this view's.
        ///
        /// `traitCollection` on a view inside the reader reflects the reader's own
        /// `.preferredColorScheme`, so under "Light" it always said light and the palette
        /// never moved to the system value. The screen's traits are the OS setting and
        /// nothing in this view can override them.
        private func reportStyleIfNeeded() {
            let style = UIScreen.main.traitCollection.userInterfaceStyle
            guard style != .unspecified, style != lastReportedStyle else { return }
            lastReportedStyle = style
            onSystemStyleChange(style == .dark)
        }

        func applyModalGuard() {
            var ancestor: UIViewController? = parent
            while let vc = ancestor {
                vc.isModalInPresentation = true
                ancestor = vc.parent
            }
        }
    }
}
#endif
