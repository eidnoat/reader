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
    @State private var didNotifyContentReady = false
    @State private var showDelayedSpinner = false
    #if os(macOS)
    @State private var macWindowHolder = MacWindowHolder()
    @State private var keyMonitor: Any? = nil
    @State private var hoverLeftEdge = false
    @State private var hoverRightEdge = false
    @State private var hoverTopBar = false
    @State private var isMacFullscreen = false
    @State private var macInitialTopBarVisible = true
    @State private var macInitialTopBarWorkItem: DispatchWorkItem? = nil
    @State private var showMacToc = false
    @State private var showMacAnnotations = false
    @State private var showMacSearch = false

    private var hasAnyMacPopover: Bool {
        showMacToc || showMacAnnotations || showMacSearch || vm.showSettings || showTts
    }

    private var isMacControlsVisible: Bool {
        isMacFullscreen || vm.showHud || hoverTopBar || macInitialTopBarVisible || hasAnyMacPopover
    }

    private var isMacBottomBarVisible: Bool {
        vm.showHud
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
        resolveReaderPalette(effectiveSettings, isSystemDark: systemColorScheme == .dark)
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
        if isPdf {
            let base = (currentTocIdx >= 0 && currentTocIdx < vm.toc.count) ? vm.toc[currentTocIdx].title : nil
            if let base {
                return "\(base) · \(vm.pdfPageIndex + 1)/\(vm.pdfPageCount)"
            }
            return L10n.format("reader_pdf_page_of_fmt", vm.pdfPageIndex + 1, vm.pdfPageCount)
        }
        if currentTocIdx >= 0 && currentTocIdx < vm.toc.count {
            return vm.toc[currentTocIdx].title
        }
        return ""
    }

    var body: some View {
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
            let pdfTwoPage = isPdf && ReaderEngineHolder.isTabletLike && wide && vm.settings.readingFlow != "scrolled"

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
                            vm.flushProgress(onSaved: {}, onSynced: onLibraryRefreshNeeded)
                            onBack()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let book = vm.book {
                    let isReaderChromeVisible = isPdf || webController.hasPaintedActiveSlot
                    #if os(macOS)
                    let hideFooterForMacChrome = isMacBottomBarVisible
                    #else
                    let hideFooterForMacChrome = false
                    #endif

                    ZStack {
                        VStack(spacing: 0) {
                            #if os(macOS)
                            if isMacFullscreen {
                                if vm.settings.showHeader {
                                    VStack(spacing: 1) {
                                        Text(book.title)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundStyle(fgColor.opacity(0.62))
                                            .lineLimit(1)
                                        if !currentSectionTitle.isEmpty {
                                            Text(currentSectionTitle)
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(fgColor.opacity(0.46))
                                                .lineLimit(1)
                                        }
                                    }
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: .infinity)
                                    .padding(.horizontal, 48)
                                    .padding(.top, 12)
                                    .padding(.bottom, 6)
                                    .opacity(isReaderChromeVisible ? 1 : 0)
                                    .animation(.easeOut(duration: 0.14), value: isReaderChromeVisible)
                                }
                            } else if macTopInset > 0 {
                                // Reserve the transparent titlebar strip where the centered 2-line title/chapter sits on paper
                                Color.clear
                                    .frame(height: macTopInset)
                            }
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
                                    isScrolled: vm.settings.readingFlow == "scrolled",
                                    fitWidth: vm.pdfFitWidth,
                                    isDarkTheme: palette.isDark,
                                    darkBgHex: palette.bgHex,
                                    darkFgHex: palette.fgHex,
                                    highlightQuery: vm.pendingSearchQuery,
                                    onPageSelected: { vm.onPdfPageChanged($0) },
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
                                        isSystemDark: systemColorScheme == .dark
                                    ),
                                    notes: vm.notes,
                                    pendingAnchor: vm.pendingWebAnchor,
                                    pendingSearchQuery: vm.pendingSearchQuery,
                                    readingFlow: vm.settings.readingFlow,
                                    writingMode: vm.settings.writingMode,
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
                                    },
                                    onHighlightTap: { noteId in
                                        vm.onHighlightTap(noteId)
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
                                    }
                                )
                            }

                            if vm.hasTextSelection && !isPdf {
                                let selectionPill = SelectionActionPillView(
                                    containerColor: surfaceHighColor,
                                    contentColor: fgColor,
                                    hasOverlappingHighlight: !overlappingSelectionNotes.isEmpty,
                                    onHighlightColor: { colorId, style in
                                        webController.extractSelection { payload in
                                            guard let payload else { return }
                                            vm.saveSelectionHighlight(payload: payload, color: colorId, style: style, noteText: nil)
                                            webController.clearSelection()
                                        }
                                    },
                                    onAddNote: {
                                        webController.extractSelection { payload in
                                            guard let payload else { return }
                                            vm.pendingNoteEdit = NoteEditorContext(selection: payload, existingNote: nil)
                                            webController.clearSelection()
                                        }
                                    },
                                    onReadFromHere: {
                                        webController.extractSelection { payload in
                                            guard let payload else { return }
                                            let ttsSettings = TtsUserSettings.load()
                                            let snippet = payload.readSnippet.isEmpty ? payload.quote : payload.readSnippet
                                            webController.clearSelection()
                                            tts.start(
                                                bookId: book.bookId,
                                                bookTitle: book.title,
                                                startSection: vm.sectionIndex,
                                                settings: ttsSettings,
                                                visibleSnippet: snippet
                                            )
                                        }
                                    },
                                    onCopy: {
                                        webController.extractSelection { payload in
                                            if let payload {
                                                copyToPlatformClipboard(payload.quote)
                                            }
                                            webController.clearSelection()
                                        }
                                    },
                                    onDeleteHighlight: {
                                        if !overlappingSelectionNotes.isEmpty {
                                            vm.deleteNotes(overlappingSelectionNotes)
                                            overlappingSelectionNotes = []
                                            webController.clearSelection()
                                        }
                                    },
                                    onDismiss: { webController.clearSelection() }
                                )

                                #if os(macOS)
                                GeometryReader { contentGeo in
                                    let w = max(1, contentGeo.size.width)
                                    let h = max(1, contentGeo.size.height)
                                    let halfW: CGFloat = 152
                                    let anchorX = CGFloat(min(1, max(0, vm.selectionAnchorX))) * w
                                    let clampedX = min(max(halfW, anchorX), max(halfW, w - halfW))
                                    let topPx = CGFloat(min(1, max(0, vm.selectionTopY))) * h
                                    let botPx = CGFloat(min(1, max(0, vm.selectionBottomY))) * h
                                    let pillCenterY: CGFloat = topPx >= 86
                                        ? max(44, topPx - 44)
                                        : min(max(44, h - 44), botPx + 44)
                                    selectionPill
                                        .position(x: clampedX, y: pillCenterY)
                                }
                                #else
                                let pillY: CGFloat = {
                                    let topPx = CGFloat(vm.selectionTopY) * geo.size.height
                                    let botPx = CGFloat(vm.selectionBottomY) * geo.size.height
                                    return topPx >= 96 ? max(24, topPx - 78) : min(max(24, geo.size.height - 90), botPx + 26)
                                }()
                                VStack {
                                    selectionPill
                                        .padding(.top, pillY)
                                    Spacer()
                                }
                                #endif
                            }

                            if let footnote = vm.footnotePopup {
                                InlineFootnotePopoverView(
                                    popup: footnote,
                                    viewportSize: geo.size,
                                    containerColor: surfaceHighColor,
                                    contentColor: fgColor,
                                    onDismiss: { vm.footnotePopup = nil }
                                )
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        if vm.settings.showFooter {
                            let leftText: String = isPdf
                                ? L10n.format("reader_remaining_pages_fmt", max(0, vm.pageTotal - vm.pageCurrent))
                                : L10n.format("reader_chapter_remaining_pages_fmt", max(0, vm.chapterPageTotal - vm.chapterPageCurrent))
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
                            .opacity((isReaderChromeVisible && !hideFooterForMacChrome) ? 1 : 0)
                            .animation(.easeOut(duration: 0.14), value: isReaderChromeVisible)
                            .animation(.easeOut(duration: 0.14), value: hideFooterForMacChrome)
                        }
                    }

                    // TTS Mini Bar (above footer when HUD & sheets are closed)
                    if tts.state.active &&
                        tts.state.bookId == book.bookId &&
                        !vm.showHud &&
                        !vm.showSettings &&
                        !vm.showToc
                    {
                        let activeSec = isPdf ? vm.pdfPageIndex : vm.sectionIndex
                        let detached = !tts.state.autoFollow || tts.state.section != activeSec
                        VStack {
                            Spacer()
                            TtsMiniBarView(
                                ttsState: tts.state,
                                detachedFromReading: detached,
                                containerColor: barBgColor,
                                contentColor: fgColor,
                                onJumpBackToReading: {
                                    tts.setAutoFollow(true)
                                    vm.jumpToSection(tts.state.section, pendingAnchor: nil)
                                    if !isPdf && !tts.state.currentText.isEmpty {
                                        webController.highlightTtsText(tts.state.currentText, autoFollow: true)
                                    }
                                },
                                onOpenTtsPanel: { showTts = true },
                                onStop: { tts.stop() }
                            )
                            .padding(.horizontal, 16)
                            .padding(.bottom, 28)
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

                    if isMacBottomBarVisible {
                        VStack {
                            Spacer()
                            MacReaderBottomScrubber(
                                vm: vm,
                                isPdf: isPdf,
                                isDarkPalette: palette.isDark,
                                onJumpFraction: { f in
                                    pauseAutoFollowIfTtsActive()
                                    vm.jumpToOverallFraction(f, webController: webController)
                                },
                                onPrevStep: {
                                    pauseAutoFollowIfTtsActive()
                                    if isPdf { vm.prevPdfPage(step: pdfTwoPage ? 2 : 1) }
                                    else { vm.onChapterBoundary(-1) }
                                },
                                onNextStep: {
                                    pauseAutoFollowIfTtsActive()
                                    if isPdf { vm.nextPdfPage(step: pdfTwoPage ? 2 : 1) }
                                    else { vm.onChapterBoundary(1) }
                                }
                            )
                            .padding(.horizontal, 20)
                            .padding(.bottom, 20)
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .zIndex(15)
                    }
                    #endif
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .animation(.easeInOut(duration: 0.18), value: hideFooterForMacChrome)

                    #if os(iOS)
                    // HUD Overlay (iOS / iPadOS)
                    if vm.showHud {
                        ReaderHudOverlayView(
                            book: book,
                            vm: vm,
                            isPdf: isPdf,
                            pdfTwoPage: pdfTwoPage,
                            isDarkPalette: palette.isDark,
                            isTtsActive: tts.state.active && tts.state.bookId == book.bookId,
                            pageBgColor: bgColor,
                            barBgColor: barBgColor,
                            barFgColor: fgColor,
                            onBack: requestExitReader,
                            onOpenTts: { showTts = true },
                            onJumpFraction: { f in
                                pauseAutoFollowIfTtsActive()
                                vm.jumpToOverallFraction(f, webController: webController)
                            },
                            onPrevStep: {
                                pauseAutoFollowIfTtsActive()
                                if isPdf { vm.prevPdfPage(step: pdfTwoPage ? 2 : 1) }
                                else { vm.onChapterBoundary(-1) }
                            },
                            onNextStep: {
                                pauseAutoFollowIfTtsActive()
                                if isPdf { vm.nextPdfPage(step: pdfTwoPage ? 2 : 1) }
                                else { vm.onChapterBoundary(1) }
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
                                customFonts: vm.customFonts,
                                customTextures: vm.customTextures,
                                isGlobalDefaultMode: false,
                                isTablet: vm.isTablet,
                                hasBookOverride: vm.hasBookOverride,
                                isTxt: book.format.caseInsensitiveCompare("TXT") == .orderedSame,
                                isPdf: isPdf,
                                txtEncoding: vm.txtEncoding,
                                txtCustomRegex: vm.txtCustomRegex,
                                pdfFitWidth: vm.pdfFitWidth,
                                pdfKeepCoverSpread: vm.pdfKeepCoverSpread,
                                onUpdateSettings: { vm.updateSettings($0) },
                                onResetToDefaults: { vm.resetToGlobalDefaults() },
                                onImportCustomAsset: { kind, url in vm.importCustomAsset(kind: kind, url: url) },
                                onDeleteCustomAsset: { vm.deleteCustomAsset($0) },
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
                }
            }
            #if os(macOS)
            .frame(width: macFullWidth, height: macFullHeight, alignment: .topLeading)
            .offset(y: -macTopInset)
            #endif
            .readerToast(
                message: $vm.snackbarMessage,
                duration: 2.4,
                bottomPadding: 20,
                foreground: bgColor,
                background: fgColor
            )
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
        .ignoresSafeArea(.keyboard)
        #if os(macOS)
        .background(
            MacWindowBridge(
                frameAutosaveKey: MacWindowFrameKey.reader,
                defaultSize: CGSize(width: 1040, height: 760),
                minSize: CGSize(width: 680, height: 520),
                cascadeMultipleWindows: true,
                trafficLightsVisible: isMacControlsVisible,
                windowHolder: macWindowHolder,
                onTopHoverChanged: { hovering in
                    if hoverTopBar != hovering {
                        hoverTopBar = hovering
                    }
                },
                onFullscreenChanged: { fs in
                    if isMacFullscreen != fs {
                        isMacFullscreen = fs
                    }
                },
                onWindowWillClose: {
                    teardownMacMonitors()
                }
            )
        )
        .modifier(
            MacReaderToolbarModifier(
                book: vm.book ?? initialBook,
                currentSectionTitle: currentSectionTitle,
                currentTocIndex: currentTocIdx,
                vm: vm,
                isPdf: isPdf,
                isTtsActive: tts.state.active && tts.state.bookId == (vm.book?.bookId ?? initialBook.bookId),
                isDarkPalette: palette.isDark,
                fgColor: fgColor,
                showHeaderTitle: vm.settings.showHeader && (isPdf || webController.hasPaintedActiveSlot),
                controlsVisible: isMacControlsVisible,
                showTocPopover: $showMacToc,
                showAnnotationsPopover: $showMacAnnotations,
                showSearchPopover: $showMacSearch,
                showTts: $showTts,
                onEditNote: { note in
                    vm.onHighlightTap(note.noteId)
                },
                onCopyExported: { text in
                    copyToPlatformClipboard(text)
                },
                onStartTtsFromCurrentPage: { ttsSettings in
                    startTtsFromCurrentPage(activeBook: vm.book ?? initialBook, ttsSettings: ttsSettings)
                }
            )
        )
        .preferredColorScheme(palette.isDark ? .dark : .light)
        #else
        .background(ReaderModalDismissGuard())
        .preferredColorScheme(effectiveSettings.colorMode == "system" ? nil : (palette.isDark ? .dark : .light))
        #endif
        .onAppear {
            let liveTts = tts.state
            let activeSec = (liveTts.active && liveTts.bookId == initialBook.bookId) ? liveTts.section : nil
            if activeSec != nil { tts.setAutoFollow(true) }
            vm.isTtsPanelPresented = showTts
            vm.openBook(initialBook, isTablet: ReaderEngineHolder.isTabletLike, activeTtsSection: activeSec)
            showDelayedSpinner = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                if vm.isLoading { showDelayedSpinner = true }
            }
            checkContentReady()
            #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = effectiveSettings.keepScreenOn
            #elseif os(macOS)
            hoverLeftEdge = false
            hoverRightEdge = false
            hoverTopBar = false
            showMacToc = false
            showMacAnnotations = false
            showMacSearch = false
            macInitialTopBarVisible = true
            macInitialTopBarWorkItem?.cancel()
            let hideWork = DispatchWorkItem {
                macInitialTopBarVisible = false
            }
            macInitialTopBarWorkItem = hideWork
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: hideWork)
            installKeyMonitorIfNeeded()
            #endif
        }
        .onDisappear {
            #if os(macOS)
            teardownMacMonitors()
            vm.flushProgress(onSaved: onLibraryRefreshNeeded, onSynced: onLibraryRefreshNeeded)
            #else
            vm.flushProgress(onSaved: {}, onSynced: onLibraryRefreshNeeded)
            UIApplication.shared.isIdleTimerDisabled = false
            #endif
        }
        #if os(iOS)
        .onChange(of: vm.settings.keepScreenOn) { keepOn in
            UIApplication.shared.isIdleTimerDisabled = keepOn
        }
        #endif
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                syncWebTtsHighlight(tts.state)
            }
        }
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
        .onChange(of: vm.hasTextSelection) { _ in
            refreshOverlappingSelectionNotes()
        }
        .onChange(of: vm.selectionTopY) { _ in
            refreshOverlappingSelectionNotes()
        }
        .onChange(of: vm.selectionAnchorX) { _ in
            refreshOverlappingSelectionNotes()
        }
        .onChange(of: vm.notes.count) { _ in
            refreshOverlappingSelectionNotes()
        }
        #if os(iOS)
        .sheet(isPresented: $showTts) {
            let activeBook = vm.book ?? initialBook
            TtsPanelView(
                bookId: activeBook.bookId,
                bookTitle: activeBook.title,
                section: isPdf ? vm.pdfPageIndex : vm.sectionIndex,
                onStartFromCurrentPage: { ttsSettings in
                    startTtsFromCurrentPage(activeBook: activeBook, ttsSettings: ttsSettings)
                },
                onDismiss: { showTts = false }
            )
        }
        .sheet(isPresented: Binding(
            get: { vm.showSettings && !(ReaderEngineHolder.isTabletLike && isWideViewport) },
            set: { if !$0 { vm.showSettings = false } }
        )) {
            let activeBook = vm.book ?? initialBook
            NavigationStack {
                ViewSettingsEditor(
                    settings: vm.settings,
                    customFonts: vm.customFonts,
                    customTextures: vm.customTextures,
                    isGlobalDefaultMode: false,
                    isTablet: vm.isTablet,
                    hasBookOverride: vm.hasBookOverride,
                    isTxt: activeBook.format.caseInsensitiveCompare("TXT") == .orderedSame,
                    isPdf: isPdf,
                    txtEncoding: vm.txtEncoding,
                    txtCustomRegex: vm.txtCustomRegex,
                    pdfFitWidth: vm.pdfFitWidth,
                    pdfKeepCoverSpread: vm.pdfKeepCoverSpread,
                    showInlineHeader: false,
                    onUpdateSettings: { vm.updateSettings($0) },
                    onResetToDefaults: { vm.resetToGlobalDefaults() },
                    onImportCustomAsset: { kind, url in vm.importCustomAsset(kind: kind, url: url) },
                    onDeleteCustomAsset: { vm.deleteCustomAsset($0) },
                    onTxtEncodingChange: { vm.setTxtEncoding($0) },
                    onTxtReindexRegex: { vm.reindexTxtWithRegex($0) },
                    onTogglePdfFitWidth: { vm.pdfFitWidth.toggle() },
                    onTogglePdfKeepCover: { vm.pdfKeepCoverSpread.toggle() },
                    onDismiss: { vm.showSettings = false }
                )
                .navigationTitle(L10n.string(vm.hasBookOverride ? "settings_scope_book_custom" : "settings_scope_book_following_default"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if vm.hasBookOverride {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L10n.string("settings_reset_default_btn")) {
                                vm.resetToGlobalDefaults()
                            }
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.string("action_done")) {
                            vm.showSettings = false
                        }
                    }
                }
            }
            .presentationDetents([.fraction(0.65), .large])
            .presentationDragIndicator(.visible)
            .readerSettingsSheetChrome()
        }
        .sheet(isPresented: $vm.showToc) {
            ReaderTocSheet(
                toc: vm.toc,
                currentTocIndex: currentTocIdx,
                isPdf: isPdf,
                onSelect: { vm.jumpToTocItem($0) },
                onDismiss: { vm.showToc = false }
            )
        }
        .sheet(isPresented: $vm.showSearch) {
            ReaderSearchSheet(
                query: vm.searchQuery,
                results: vm.searchResults,
                isSearching: vm.isSearching,
                isPdf: isPdf,
                toc: vm.toc,
                onQueryChange: { vm.runSearch($0) },
                onSelectHit: { vm.jumpToSearchHit($0) },
                onDismiss: { vm.showSearch = false }
            )
        }
        .sheet(isPresented: $vm.showNotes) {
            ReaderNotesSheet(
                notes: vm.notes,
                toc: vm.toc,
                isPdf: isPdf,
                exportedMarkdown: $vm.exportedMarkdown,
                onJump: { vm.jumpToNote($0) },
                onEdit: { note in
                    vm.showNotes = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        vm.onHighlightTap(note.noteId)
                    }
                },
                onDelete: { vm.deleteNote($0) },
                onExportMarkdown: { vm.exportNotesMarkdown() },
                onCopyExported: { text in
                    copyToPlatformClipboard(text)
                },
                onDismiss: { vm.showNotes = false }
            )
        }
        #endif
        .sheet(item: $vm.pendingNoteEdit) { ctx in
            NoteEditorSheet(
                quote: ctx.selection?.quote,
                existingNote: ctx.existingNote,
                onSave: { color, style, body in
                    if let existing = ctx.existingNote {
                        vm.updateExistingNote(existing, color: color, style: style, noteText: body)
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
        .sheet(item: Binding(
            get: { vm.pdfExtractedText.map { IdentifiableString($0) } },
            set: { if $0 == nil { vm.pdfExtractedText = nil } }
        )) { wrap in
            PdfExtractedTextSheet(
                text: wrap.value,
                onCopyAll: {
                    copyToPlatformClipboard(wrap.value)
                    vm.pdfExtractedText = nil
                },
                onDismiss: { vm.pdfExtractedText = nil }
            )
        }
        .alert(L10n.string("tts_exit_confirm_title"), isPresented: $showTtsExitConfirm) {
            Button(L10n.string("tts_exit_confirm_action"), role: .destructive) {
                tts.stop()
                vm.flushProgress(onSaved: {}, onSynced: onLibraryRefreshNeeded)
                onBack()
            }
            Button(L10n.string("action_cancel"), role: .cancel) {}
        } message: {
            Text(L10n.string("tts_exit_confirm_body"))
        }
    }

    private func refreshOverlappingSelectionNotes() {
        guard vm.hasTextSelection && !isPdf else {
            overlappingSelectionNotes = []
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
        if isPdf {
            tts.start(
                bookId: activeBook.bookId,
                bookTitle: activeBook.title,
                startSection: vm.pdfPageIndex,
                settings: ttsSettings
            )
        } else {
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
    }

    private func requestExitReader() {
        let activeBookId = vm.book?.bookId ?? initialBook.bookId
        if tts.state.active && tts.state.bookId == activeBookId {
            showTtsExitConfirm = true
        } else {
            vm.showHud = false
            vm.flushProgress(onSaved: {}, onSynced: onLibraryRefreshNeeded)
            onBack()
        }
    }

    private func pauseAutoFollowIfTtsActive() {
        let activeBookId = vm.book?.bookId ?? initialBook.bookId
        if tts.state.active && tts.state.bookId == activeBookId && tts.state.autoFollow {
            tts.setAutoFollow(false)
        }
    }

    private func checkContentReady() {
        guard !didNotifyContentReady else { return }
        let ready = vm.errorMessage != nil ||
            (!vm.isLoading && vm.book != nil && (isPdf || webController.hasPaintedActiveSlot))
        if ready {
            didNotifyContentReady = true
            onContentReady()
        }
    }

    private func syncWebTtsHighlight(_ ttsState: TtsPlaybackState) {
        guard !vm.isLoading else { return }
        let activeBookId = vm.book?.bookId ?? initialBook.bookId
        if ttsState.active && ttsState.bookId == activeBookId {
            let activeSec = isPdf ? vm.pdfPageIndex : vm.sectionIndex
            if ttsState.autoFollow && ttsState.section != activeSec {
                vm.jumpToSection(ttsState.section, pendingAnchor: nil)
            } else if !isPdf && webController.bridgeReady && ttsState.section == vm.sectionIndex && !ttsState.currentText.isEmpty {
                webController.highlightTtsText(ttsState.currentText, autoFollow: ttsState.autoFollow)
            }
        } else if !isPdf && webController.bridgeReady {
            webController.clearTtsHighlight()
        }
    }

    private func handleReaderTap(normX: Float, normY: Float, pdfTwoPage: Bool) {
        if vm.hasTextSelection {
            webController.clearSelection()
            vm.hasTextSelection = false
            return
        }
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
        #endif
        if vm.showHud {
            vm.showHud = false
            #if os(macOS)
            macInitialTopBarVisible = false
            #endif
            return
        }
        #if os(macOS)
        macInitialTopBarVisible = false
        #endif
        let step = pdfTwoPage ? 2 : 1
        switch vm.settings.tapZoneMode {
        case "fullscreennext":
            if normX >= 0.35 && normX <= 0.65 && normY >= 0.35 && normY <= 0.65 {
                vm.expireUndoIfNeeded()
                vm.showHud = true
            } else {
                pauseAutoFollowIfTtsActive()
                if isPdf { vm.nextPdfPage(step: step) } else { webController.nextPage() }
            }
        case "swapped":
            if normX < 0.33 {
                pauseAutoFollowIfTtsActive()
                if isPdf { vm.nextPdfPage(step: step) } else { webController.nextPage() }
            } else if normX > 0.67 {
                pauseAutoFollowIfTtsActive()
                if isPdf { vm.prevPdfPage(step: step) } else { webController.prevPage() }
            } else {
                vm.expireUndoIfNeeded()
                vm.showHud = true
            }
        default:
            if normX < 0.33 {
                pauseAutoFollowIfTtsActive()
                if isPdf { vm.prevPdfPage(step: step) } else { webController.prevPage() }
            } else if normX > 0.67 {
                pauseAutoFollowIfTtsActive()
                if isPdf { vm.nextPdfPage(step: step) } else { webController.nextPage() }
            } else {
                vm.expireUndoIfNeeded()
                vm.showHud = true
            }
        }
    }

    private func handleNextKey(pdfStep: Int = 1) {
        #if os(macOS)
        if vm.showHud { vm.showHud = false }
        if macInitialTopBarVisible { macInitialTopBarVisible = false }
        #endif
        pauseAutoFollowIfTtsActive()
        let pdfMode = (vm.book?.format ?? initialBook.format).caseInsensitiveCompare("PDF") == .orderedSame
        if pdfMode { vm.nextPdfPage(step: pdfStep) } else { webController.nextPage() }
    }

    private func handlePrevKey(pdfStep: Int = 1) {
        #if os(macOS)
        if vm.showHud { vm.showHud = false }
        if macInitialTopBarVisible { macInitialTopBarVisible = false }
        #endif
        pauseAutoFollowIfTtsActive()
        let pdfMode = (vm.book?.format ?? initialBook.format).caseInsensitiveCompare("PDF") == .orderedSame
        if pdfMode { vm.prevPdfPage(step: pdfStep) } else { webController.prevPage() }
    }

    #if os(macOS)
    private func teardownMacMonitors() {
        macInitialTopBarWorkItem?.cancel()
        macInitialTopBarWorkItem = nil
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func installKeyMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        let model = vm
        let controller = webController
        let initialIsPdf = initialBook.format.caseInsensitiveCompare("PDF") == .orderedSame
        let tocBinding = $showMacToc
        let annotationsBinding = $showMacAnnotations
        let searchBinding = $showMacSearch
        let showTtsBinding = $showTts
        let initialTopBarBinding = $macInitialTopBarVisible
        let windowHolder = macWindowHolder

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let hostWin = windowHolder.window, event.window === hostWin else {
                return event
            }
            if model.pendingNoteEdit != nil || model.fullscreenImageUrl != nil
                || model.pdfExtractedText != nil || model.exportedMarkdown != nil
            {
                return event
            }

            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

            // macOS standard reader shortcuts with Command modifier
            if mods == .command {
                if chars == "f" {
                    tocBinding.wrappedValue = false
                    annotationsBinding.wrappedValue = false
                    showTtsBinding.wrappedValue = false
                    model.showSettings = false
                    searchBinding.wrappedValue = true
                    return nil
                }
                if chars == "d" {
                    model.toggleBookmark()
                    return nil
                }
                if chars == "\\" {
                    let next = !tocBinding.wrappedValue
                    annotationsBinding.wrappedValue = false
                    searchBinding.wrappedValue = false
                    showTtsBinding.wrappedValue = false
                    model.showSettings = false
                    tocBinding.wrappedValue = next
                    return nil
                }
                return event
            }

            if event.window?.firstResponder is NSTextView {
                if event.keyCode == 53 && searchBinding.wrappedValue {
                    searchBinding.wrappedValue = false
                    return nil
                }
                return event
            }

            if mods.contains(.command) || mods.contains(.control) || mods.contains(.option) {
                return event
            }

            let isPdfBook = (model.book?.format.caseInsensitiveCompare("PDF") == .orderedSame) || initialIsPdf
            let pdfStep = model.isPdfTwoPageSpread ? 2 : 1
            let turnNext = {
                if model.showHud { model.showHud = false }
                if initialTopBarBinding.wrappedValue { initialTopBarBinding.wrappedValue = false }
                if let activeId = model.book?.bookId,
                   AppleTtsPlayer.shared.state.active,
                   AppleTtsPlayer.shared.state.bookId == activeId,
                   AppleTtsPlayer.shared.state.autoFollow
                {
                    AppleTtsPlayer.shared.setAutoFollow(false)
                }
                if isPdfBook { model.nextPdfPage(step: pdfStep) } else { controller.nextPage() }
            }
            let turnPrev = {
                if model.showHud { model.showHud = false }
                if initialTopBarBinding.wrappedValue { initialTopBarBinding.wrappedValue = false }
                if let activeId = model.book?.bookId,
                   AppleTtsPlayer.shared.state.active,
                   AppleTtsPlayer.shared.state.bookId == activeId,
                   AppleTtsPlayer.shared.state.autoFollow
                {
                    AppleTtsPlayer.shared.setAutoFollow(false)
                }
                if isPdfBook { model.prevPdfPage(step: pdfStep) } else { controller.prevPage() }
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
                if model.hasTextSelection {
                    controller.clearSelection()
                    return nil
                }
                if model.footnotePopup != nil {
                    model.footnotePopup = nil
                    return nil
                }
                if model.showSettings {
                    model.showSettings = false
                    return nil
                }
                if showTtsBinding.wrappedValue {
                    showTtsBinding.wrappedValue = false
                    return nil
                }
                if tocBinding.wrappedValue || annotationsBinding.wrappedValue || searchBinding.wrappedValue {
                    tocBinding.wrappedValue = false
                    annotationsBinding.wrappedValue = false
                    searchBinding.wrappedValue = false
                    return nil
                }
                if model.showHud {
                    model.showHud = false
                    return nil
                }
                return event
            default:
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
    let pdfTwoPage: Bool
    let isDarkPalette: Bool
    let isTtsActive: Bool
    let pageBgColor: Color
    let barBgColor: Color
    let barFgColor: Color
    var onBack: () -> Void
    var onOpenTts: () -> Void
    var onJumpFraction: (Double) -> Void
    var onPrevStep: () -> Void
    var onNextStep: () -> Void

    @State private var dragging = false
    @State private var dragFraction: Double = 0.0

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

                    if isPdf {
                        Button { vm.extractCurrentPdfPageText() } label: {
                            Image(systemName: "doc.text.viewfinder")
                                .font(.system(size: 15.5, weight: .medium))
                                .foregroundStyle(barFgColor)
                                .frame(width: 38, height: 38)
                                .contentShape(Circle())
                        }
                        .buttonStyle(ReaderHudPressStyle())
                        .help(L10n.string("reader_hud_extract_text"))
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

            Color.black.opacity(0.001)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { vm.showHud = false }

            // Floating undo pill above dock
            if let snap = vm.undoSnapshot {
                HStack(spacing: 8) {
                    Button {
                        vm.undoLastJump()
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

            // Bottom floating reading dock
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    Button(action: onPrevStep) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(barFgColor)
                            .frame(width: 32, height: 32)
                            .background(
                                Circle()
                                    .fill(barFgColor.opacity(isDarkPalette ? 0.11 : 0.07))
                            )
                    }
                    .buttonStyle(ReaderHudPressStyle())

                    Slider(
                        value: $dragFraction,
                        in: 0.0...1.0,
                        onEditingChanged: { editing in
                            dragging = editing
                            if !editing {
                                onJumpFraction(dragFraction)
                            }
                        }
                    )
                    .tint(barFgColor)

                    Text(
                        isPdf && vm.pdfPageCount > 0
                            ? "\(Int((dragFraction * Double(vm.pdfPageCount - 1)).rounded()) + 1)/\(vm.pdfPageCount)"
                            : "\(Int((dragFraction * 100).rounded()))%"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(barFgColor.opacity(0.88))
                    .monospacedDigit()
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(barFgColor.opacity(isDarkPalette ? 0.10 : 0.07))
                    )

                    Button(action: onNextStep) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(barFgColor)
                            .frame(width: 32, height: 32)
                            .background(
                                Circle()
                                    .fill(barFgColor.opacity(isDarkPalette ? 0.11 : 0.07))
                            )
                    }
                    .buttonStyle(ReaderHudPressStyle())
                }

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
            }
            .foregroundStyle(barFgColor)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .readerHudCardChrome(cornerRadius: 24, isDark: isDarkPalette, bgColor: barBgColor, fgColor: barFgColor)
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
        .onAppear {
            dragFraction = vm.overallFraction
        }
        .onChange(of: vm.overallFraction) { newVal in
            if !dragging { dragFraction = newVal }
        }
    }

    private func dockActionButton(
        icon: String,
        title: String,
        helpKey: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(barFgColor)
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(barFgColor.opacity(isDarkPalette ? 0.09 : 0.055))
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(ReaderHudPressStyle())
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

    #if os(iOS)
    @ViewBuilder
    func readerSettingsSheetChrome() -> some View {
        if #available(iOS 16.4, *) {
            // Keep background at full reading brightness at the half detent and use a consistent
            // opaque grouped surface across both detents so dragging up never causes a brightness jump.
            self
                .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.65)))
                .presentationBackground(Color(uiColor: .systemGroupedBackground))
        } else {
            self
        }
    }
    #endif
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
    func makeUIViewController(context: Context) -> GuardViewController {
        GuardViewController()
    }

    func updateUIViewController(_ uiViewController: GuardViewController, context: Context) {
        uiViewController.applyModalGuard()
    }

    final class GuardViewController: UIViewController {
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            applyModalGuard()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            applyModalGuard()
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
