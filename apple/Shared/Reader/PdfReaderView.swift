import SwiftUI
#if os(macOS)
import AppKit
#endif
#if os(iOS)
import UIKit
#endif

final class PdfBitmapCache {
    static let shared = PdfBitmapCache()
    private let cache = NSCache<NSString, CGImage>()
    private let lock = NSLock()
    private var keysByBook: [String: Set<String>] = [:]
    private var activeBookRefCounts: [String: Int] = [:]
    #if os(iOS)
    private var memoryWarningObserver: NSObjectProtocol?
    #endif

    private init() {
        #if os(macOS)
        cache.countLimit = 18
        cache.totalCostLimit = 128 * 1024 * 1024
        #else
        cache.countLimit = 12
        cache.totalCostLimit = 72 * 1024 * 1024
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.removeAll()
        }
        #endif
    }

    private static func extractBookId(from key: String) -> String? {
        guard let colonIdx = key.firstIndex(of: ":") else { return nil }
        let bookId = String(key[..<colonIdx])
        return bookId.isEmpty ? nil : bookId
    }

    func get(key: String) -> CGImage? {
        cache.object(forKey: key as NSString)
    }

    func put(key: String, image: CGImage) {
        let cost = max(1, image.bytesPerRow * image.height)
        cache.setObject(image, forKey: key as NSString, cost: cost)
        if let bookId = Self.extractBookId(from: key) {
            lock.lock()
            keysByBook[bookId, default: []].insert(key)
            lock.unlock()
        }
    }

    func retainBook(_ bookId: String) {
        guard !bookId.isEmpty else { return }
        lock.lock()
        activeBookRefCounts[bookId, default: 0] += 1
        lock.unlock()
    }

    func releaseBook(_ bookId: String) {
        guard !bookId.isEmpty else { return }
        var keysToRemove: Set<String> = []
        lock.lock()
        let nextCount = (activeBookRefCounts[bookId] ?? 0) - 1
        if nextCount > 0 {
            activeBookRefCounts[bookId] = nextCount
        } else {
            activeBookRefCounts.removeValue(forKey: bookId)
            keysToRemove = keysByBook.removeValue(forKey: bookId) ?? []
        }
        lock.unlock()
        for key in keysToRemove {
            cache.removeObject(forKey: key as NSString)
        }
    }

    func removeAll(forBookId bookId: String) {
        guard !bookId.isEmpty else { return }
        lock.lock()
        let keysToRemove = keysByBook.removeValue(forKey: bookId) ?? []
        lock.unlock()
        for key in keysToRemove {
            cache.removeObject(forKey: key as NSString)
        }
    }

    func removeOtherThemes(forBookId bookId: String, keepingThemeKey: String) {
        guard !bookId.isEmpty else { return }
        let suffix = ":\(keepingThemeKey)"
        var keysToRemove: [String] = []
        lock.lock()
        if var existing = keysByBook[bookId] {
            for key in existing where !key.hasSuffix(suffix) {
                keysToRemove.append(key)
                existing.remove(key)
            }
            if existing.isEmpty {
                keysByBook.removeValue(forKey: bookId)
            } else {
                keysByBook[bookId] = existing
            }
        }
        lock.unlock()
        for key in keysToRemove {
            cache.removeObject(forKey: key as NSString)
        }
    }

    func removeAll() {
        lock.lock()
        keysByBook.removeAll()
        lock.unlock()
        cache.removeAllObjects()
    }
}

struct PdfReaderView: View {
    let bookId: String
    let pageCount: Int
    let currentPage: Int
    let twoPageSpread: Bool
    let keepCoverSingle: Bool
    let fitWidth: Bool
    let isDarkTheme: Bool
    let darkBgHex: String
    let darkFgHex: String
    let highlightQuery: String?
    var cropInsets: PdfCropInsets = .zero
    var notes: [BookNoteDto] = []
    var activeSelection: Binding<PdfActiveSelection?>? = nil
    var macZoomScale: Binding<CGFloat>? = nil

    var onPageSelected: (Int) -> Void
    var onNextPage: () -> Void
    var onPrevPage: () -> Void
    var onTap: (_ normX: Float, _ normY: Float) -> Void
    var onHighlightTap: ((String) -> Void)? = nil
    /// Vocabulary markers keyed by page index, resolved by the core.
    var vocabMarksByPage: [Int: [PdfVocabMarkDto]] = [:]
    var onVocabTap: ((String) -> Void)? = nil
    var onSelectionMenuRequested: ((_ normX: Float, _ topY: Float, _ bottomY: Float) -> Void)? = nil
    var onSelectionMenuDismissed: (() -> Void)? = nil
    var onSelectionContextMenu: ((_ normX: Float, _ normY: Float) -> Void)? = nil

    @Environment(\.displayScale) private var displayScale
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastScrollReportedPage: Int = -1
    @State private var hasCompletedInitialScroll: Bool = false
    @State private var selectedSpreadIdx: Int = 0
    @State private var displayedSpreadIdx: Int = 0
    @State private var outgoingSpreadIdx: Int? = nil
    @State private var outgoingDirection: Int = 1
    @State private var macDragOffset: CGFloat = 0
    @State private var macIsDragging: Bool = false
    @State private var macTransitionGen: Int = 0
    @State private var macMouseDragStartTime: TimeInterval = 0
    @State private var macPanOffset: CGSize = .zero
    @State private var macPanDragStart: CGSize? = nil
    @State private var macZoomedOverscrollX: CGFloat = 0
    @State private var macZoomedTurnActive: Bool = false
    @State private var macPinchBaseZoom: CGFloat = 1.0
    @State private var macIsPinching: Bool = false
    @State private var iosPanOffset: CGSize = .zero
    @State private var iosPanDragStart: CGSize? = nil
    @State private var iosPinchBaseZoom: CGFloat = 1.0
    @State private var isPdfSelecting: Bool = false
    @State private var lastSelectionEndUptime: TimeInterval = 0
    @State private var pageFrames: [Int: CGRect] = [:]
    @State private var pageRenderedHighlights: [Int: [PdfRenderedHighlight]] = [:]
    @State private var retainedCacheBookId: String? = nil

    private var darkPaletteKey: String {
        isDarkTheme ? "\(darkBgHex)|\(darkFgHex)" : "light"
    }

    private func syncRetainedCacheBook(to targetBookId: String?) {
        if retainedCacheBookId == targetBookId {
            return
        }
        if let oldId = retainedCacheBookId {
            PdfBitmapCache.shared.releaseBook(oldId)
        }
        if let newId = targetBookId, !newId.isEmpty {
            PdfBitmapCache.shared.retainBook(newId)
            retainedCacheBookId = newId
        } else {
            retainedCacheBookId = nil
        }
    }

    var body: some View {
        let backdropColor = Color(hex: darkBgHex)

        GeometryReader { geo in
            #if os(macOS)
            let baseMaxRenderPx = 2400
            let zoomedMaxRenderPx = 3456
            #else
            let baseMaxRenderPx = 2400
            let zoomedMaxRenderPx = 3072
            #endif
            let baseRenderBucket = computePdfRenderWidthBucket(
                viewportWidthPt: Double(geo.size.width),
                twoPageSpread: twoPageSpread,
                displayScale: Double(displayScale),
                zoomScale: 1.0,
                visibleWidthFraction: cropInsets.visibleWidthFraction,
                maxWidthPx: baseMaxRenderPx
            )
            let activeRenderBucket = computePdfRenderWidthBucket(
                viewportWidthPt: Double(geo.size.width),
                twoPageSpread: twoPageSpread,
                displayScale: Double(displayScale),
                zoomScale: Double(zoomScale),
                visibleWidthFraction: cropInsets.visibleWidthFraction,
                maxWidthPx: zoomScale > 1.05 ? zoomedMaxRenderPx : baseMaxRenderPx
            )

            ZStack {
                backdropColor.ignoresSafeArea()

                if pageCount <= 0 {
                    Text(L10n.string("reader_pdf_no_pages"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let spreads = buildPdfSpreads(pageCount: pageCount, twoPage: twoPageSpread, keepCoverSingle: keepCoverSingle)
                    let spreadIdx = spreads.firstIndex { $0.leftPage == currentPage || $0.rightPage == currentPage } ?? 0

                    #if os(iOS)
                    TabView(selection: $selectedSpreadIdx) {
                        ForEach(Array(spreads.enumerated()), id: \.offset) { idx, sp in
                            pdfSpreadContent(
                                spread: sp,
                                renderBucket: idx == selectedSpreadIdx ? activeRenderBucket : baseRenderBucket,
                                viewportSize: geo.size,
                                isInteractive: idx == selectedSpreadIdx
                            )
                                .scaleEffect(idx == selectedSpreadIdx ? zoomScale : 1.0)
                                .offset(idx == selectedSpreadIdx ? iosPanOffset : .zero)
                                .padding(.horizontal, 6)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                                .background(
                                    IosTabViewScrollLockBridge(
                                        isActive: idx == selectedSpreadIdx,
                                        isLocked: activeSelection?.wrappedValue != nil || isPdfSelecting
                                    )
                                    .allowsHitTesting(false)
                                )
                                .gesture(
                                    MagnificationGesture()
                                        .onChanged { val in
                                            if activeSelection?.wrappedValue != nil {
                                                activeSelection?.wrappedValue = nil
                                            }
                                            let nextZoom = min(4.0, max(1.0, iosPinchBaseZoom * val))
                                            zoomScale = nextZoom
                                            if nextZoom <= 1.05 {
                                                iosPanOffset = .zero
                                            }
                                        }
                                        .onEnded { _ in
                                            iosPinchBaseZoom = zoomScale
                                            if zoomScale <= 1.05 {
                                                withAnimation(.easeOut(duration: 0.16)) {
                                                    zoomScale = 1.0
                                                    iosPinchBaseZoom = 1.0
                                                    iosPanOffset = .zero
                                                }
                                            }
                                        }
                                )
                                .simultaneousGesture(
                                    DragGesture(minimumDistance: 6)
                                        .onChanged { value in
                                            guard zoomScale > 1.05 && !isPdfSelecting else { return }
                                            let base = iosPanDragStart ?? iosPanOffset
                                            if iosPanDragStart == nil { iosPanDragStart = base }
                                            let maxX = max(0, (zoomScale - 1) * geo.size.width * 0.5)
                                            let maxY = max(0, (zoomScale - 1) * geo.size.height * 0.5)
                                            iosPanOffset = CGSize(
                                                width: min(maxX, max(-maxX, base.width + value.translation.width)),
                                                height: min(maxY, max(-maxY, base.height + value.translation.height))
                                            )
                                        }
                                        .onEnded { _ in
                                            iosPanDragStart = nil
                                        },
                                    including: (zoomScale > 1.05 && !isPdfSelecting) ? .all : .subviews
                                )
                                .simultaneousGesture(
                                    SpatialTapGesture(count: 2).onEnded { _ in
                                        guard !isPdfSelecting else { return }
                                        activeSelection?.wrappedValue = nil
                                        withAnimation(.easeInOut(duration: 0.18)) {
                                            if zoomScale > 1.2 {
                                                zoomScale = 1.0
                                                iosPinchBaseZoom = 1.0
                                                iosPanOffset = .zero
                                            } else {
                                                zoomScale = 2.0
                                                iosPinchBaseZoom = 2.0
                                            }
                                        }
                                    }
                                )
                                .simultaneousGesture(
                                    SpatialTapGesture(count: 1).onEnded { value in
                                        let now = ProcessInfo.processInfo.systemUptime
                                        if isPdfSelecting || (now - lastSelectionEndUptime < 0.18) {
                                            return
                                        }
                                        if let sel = activeSelection?.wrappedValue,
                                           hitTestActiveSelection(viewportPoint: value.location, selection: sel)
                                        {
                                            onSelectionMenuRequested?(sel.anchorNormX, sel.topNormY, sel.bottomNormY)
                                            return
                                        }
                                        if activeSelection?.wrappedValue == nil,
                                           let hitNoteId = hitTestSavedHighlight(viewportPoint: value.location, spread: sp)
                                        {
                                            onHighlightTap?(hitNoteId)
                                            return
                                        }
                                        let nx = Float(value.location.x / max(1, geo.size.width))
                                        let ny = Float(value.location.y / max(1, geo.size.height))
                                        onTap(zoomScale <= 1.05 ? nx : 0.5, ny)
                                    }
                                )
                                .tag(idx)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                    .clipped()
                    .overlay(
                        pdfViewportEdgeFadeOverlay(backdropColor: backdropColor, showHorizontal: zoomScale > 1.05)
                    )
                    .onAppear {
                        selectedSpreadIdx = spreadIdx
                    }
                    .onChange(of: spreadIdx) { target in
                        if selectedSpreadIdx != target {
                            let isAdjacent = abs(target - selectedSpreadIdx) == 1
                            if isAdjacent {
                                withAnimation(.easeInOut(duration: 0.24)) {
                                    selectedSpreadIdx = target
                                }
                            } else {
                                selectedSpreadIdx = target
                            }
                        }
                    }
                    .onChange(of: selectedSpreadIdx) { newIdx in
                        activeSelection?.wrappedValue = nil
                        isPdfSelecting = false
                        zoomScale = 1.0
                        iosPinchBaseZoom = 1.0
                        iosPanOffset = .zero
                        iosPanDragStart = nil
                        guard newIdx >= 0 && newIdx < spreads.count else { return }
                        let sp = spreads[newIdx]
                        if sp.leftPage != currentPage && sp.rightPage != currentPage {
                            onPageSelected(sp.leftPage)
                        }
                    }
                    .task(id: "\(selectedSpreadIdx)|\(darkPaletteKey)") {
                        let clamped = min(max(0, selectedSpreadIdx), max(0, spreads.count - 1))
                        guard clamped < spreads.count else { return }
                        let activeSpread = spreads[clamped]
                        let next = (activeSpread.rightPage ?? activeSpread.leftPage) + 1
                        let prev = activeSpread.leftPage - 1
                        let dark = isDarkTheme
                        let bg = darkBgHex
                        let fg = darkFgHex
                        for prefetch in [next, prev] where prefetch >= 0 && prefetch < pageCount {
                            Task.detached(priority: .utility) {
                                await loadOrRenderPdfPage(
                                    bookId: bookId,
                                    pageIndex: prefetch,
                                    widthPx: baseRenderBucket,
                                    isDarkTheme: dark,
                                    darkBgHex: bg,
                                    darkFgHex: fg
                                )
                            }
                        }
                    }
                    #else
                    let containerW = max(1, geo.size.width)
                    let containerH = max(1, geo.size.height)
                    let curIdx = min(max(0, displayedSpreadIdx), max(0, spreads.count - 1))
                    let activeSpread = spreads[curIdx]
                    let adjacentIdx: Int? = {
                        guard macIsDragging, macDragOffset != 0 else { return nil }
                        if macDragOffset < 0, curIdx + 1 < spreads.count {
                            return curIdx + 1
                        }
                        if macDragOffset > 0, curIdx - 1 >= 0 {
                            return curIdx - 1
                        }
                        return nil
                    }()

                    ZStack {
                        if let outIdx = outgoingSpreadIdx,
                           outIdx >= 0,
                           outIdx < spreads.count,
                           outIdx != curIdx {
                            pdfSpreadContent(
                                spread: spreads[outIdx],
                                renderBucket: baseRenderBucket,
                                viewportSize: geo.size,
                                isInteractive: false
                            )
                                .id(outIdx)
                                .padding(.horizontal, 6)
                                .offset(x: macDragOffset - CGFloat(outgoingDirection) * containerW)
                        }

                        if let adjIdx = adjacentIdx, adjIdx != outgoingSpreadIdx {
                            let adjBaseX: CGFloat = macDragOffset < 0 ? containerW : -containerW
                            pdfSpreadContent(
                                spread: spreads[adjIdx],
                                renderBucket: baseRenderBucket,
                                viewportSize: geo.size,
                                isInteractive: false
                            )
                                .id(adjIdx)
                                .padding(.horizontal, 6)
                                .offset(x: macDragOffset + adjBaseX)
                        }

                        pdfSpreadContent(
                            spread: activeSpread,
                            renderBucket: activeRenderBucket,
                            viewportSize: geo.size,
                            isInteractive: true,
                            isZoomed: zoomScale > 1.05
                        )
                            .id(curIdx)
                            .padding(.horizontal, 6)
                            .scaleEffect(zoomScale)
                            .offset(
                                x: macDragOffset + (zoomScale > 1.05 ? macPanOffset.width : 0),
                                y: zoomScale > 1.05 ? macPanOffset.height : 0
                            )
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .overlay(
                        pdfViewportEdgeFadeOverlay(backdropColor: backdropColor, showHorizontal: zoomScale > 1.05)
                    )
                    .contentShape(Rectangle())
                    .background(
                        MacPdfScrollWheelMonitorView(
                            isZoomed: zoomScale > 1.05,
                            hasActiveSelection: activeSelection?.wrappedValue != nil,
                            onRightClick: { nx, ny in
                                onSelectionContextMenu?(nx, ny)
                            },
                            onZoomedPanStep: { dx, dy in
                                let res = computeZoomedPanAndOverscroll(
                                    currentOffset: macPanOffset,
                                    delta: CGSize(width: dx, height: dy),
                                    width: containerW,
                                    height: containerH,
                                    scale: zoomScale
                                )
                                macPanOffset = res.offset
                                return res.overflowX
                            },
                            onHorizontalDragChanged: { accumX, _ in
                                handleMacHorizontalDragChanged(
                                    rawDx: accumX,
                                    width: containerW,
                                    spreadsCount: spreads.count,
                                    curIdx: curIdx,
                                    allowWhileZoomed: zoomScale > 1.05
                                )
                            },
                            onHorizontalDragEnded: { accumX, velocityX, durationMs, cancelled in
                                handleMacHorizontalDragEnded(
                                    rawDx: accumX,
                                    velocityPtPerMs: velocityX,
                                    durationMs: durationMs,
                                    cancelled: cancelled,
                                    width: containerW,
                                    spreads: spreads,
                                    curIdx: curIdx
                                )
                            }
                        )
                    )
                    .onAppear {
                        displayedSpreadIdx = spreadIdx
                        outgoingSpreadIdx = nil
                        macDragOffset = 0
                        macIsDragging = false
                        macPanOffset = .zero
                        macPanDragStart = nil
                    }
                    .onChange(of: spreadIdx) { target in
                        let clampedTarget = min(max(0, target), max(0, spreads.count - 1))
                        guard clampedTarget != displayedSpreadIdx else { return }
                        activeSelection?.wrappedValue = nil
                        isPdfSelecting = false
                        let dir = clampedTarget > displayedSpreadIdx ? 1 : -1
                        let prevIdx = displayedSpreadIdx
                        macIsDragging = false
                        macPanOffset = .zero
                        macPanDragStart = nil
                        outgoingSpreadIdx = prevIdx
                        outgoingDirection = dir
                        displayedSpreadIdx = clampedTarget
                        macDragOffset = CGFloat(dir) * containerW
                        macTransitionGen += 1
                        let gen = macTransitionGen
                        let dur = computePageTurnDurationSec(widthPt: Double(containerW), remainingFraction: 1.0, isTap: true)
                        withAnimation(.easeInOut(duration: dur)) {
                            macDragOffset = 0
                        } completion: {
                            if macTransitionGen == gen {
                                outgoingSpreadIdx = nil
                            }
                        }
                    }
                    .gesture(
                        MagnificationGesture()
                            .onChanged { val in
                                if activeSelection?.wrappedValue != nil {
                                    activeSelection?.wrappedValue = nil
                                }
                                if !macIsPinching {
                                    macIsPinching = true
                                    macPinchBaseZoom = zoomScale
                                }
                                let nextScale = min(4.0, max(1.0, macPinchBaseZoom * val))
                                zoomScale = nextScale
                                macPanOffset = clampedPanOffset(
                                    macPanOffset,
                                    width: containerW,
                                    height: containerH,
                                    scale: nextScale
                                )
                            }
                            .onEnded { _ in
                                macIsPinching = false
                                if zoomScale <= 1.05 {
                                    withAnimation(.easeOut(duration: 0.16)) {
                                        zoomScale = 1.0
                                        macPanOffset = .zero
                                    }
                                }
                            }
                    )
                    .simultaneousGesture(
                        SpatialTapGesture(count: 3).onEnded { value in
                            guard !isPdfSelecting else { return }
                            Task {
                                _ = await selectPdfTextAtTap(
                                    viewportPoint: value.location,
                                    spread: activeSpread,
                                    pageSize: geo.size,
                                    paragraph: true
                                )
                            }
                        }
                    )
                    .simultaneousGesture(
                        SpatialTapGesture(count: 2).onEnded { value in
                            guard !isPdfSelecting else { return }
                            Task {
                                let selectedText = await selectPdfTextAtTap(
                                    viewportPoint: value.location,
                                    spread: activeSpread,
                                    pageSize: geo.size,
                                    paragraph: false
                                )
                                if !selectedText {
                                    activeSelection?.wrappedValue = nil
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        if zoomScale > 1.2 {
                                            zoomScale = 1.0
                                            macPanOffset = .zero
                                        } else {
                                            zoomScale = 2.0
                                        }
                                    }
                                }
                            }
                        }
                    )
                    .simultaneousGesture(
                        SpatialTapGesture(count: 1).onEnded { value in
                            if (NSApp.currentEvent?.clickCount ?? 1) >= 2 {
                                return
                            }
                            let now = ProcessInfo.processInfo.systemUptime
                            if isPdfSelecting || (now - lastSelectionEndUptime < 0.18) {
                                return
                            }
                            // Vocabulary underlines are smaller than highlight
                            // blocks, so they win the hit test.
                            if let vocabLemma = hitTestVocabMark(
                                viewportPoint: value.location,
                                spread: activeSpread,
                                pageSize: geo.size
                            ) {
                                onVocabTap?(vocabLemma)
                                return
                            }
                            if activeSelection?.wrappedValue == nil,
                               let hitNoteId = hitTestSavedHighlight(viewportPoint: value.location, spread: activeSpread)
                            {
                                onHighlightTap?(hitNoteId)
                                return
                            }
                            let nx = Float(value.location.x / max(1, geo.size.width))
                            let ny = Float(value.location.y / max(1, geo.size.height))
                            onTap(zoomScale <= 1.05 ? nx : 0.5, ny)
                        }
                    )
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 8)
                            .onChanged { val in
                                guard !isPdfSelecting && !NSEvent.modifierFlags.contains(.option) else { return }
                                if zoomScale > 1.05 {
                                    let base = macPanDragStart ?? macPanOffset
                                    if macPanDragStart == nil {
                                        macPanDragStart = base
                                        macZoomedOverscrollX = 0
                                        macZoomedTurnActive = false
                                        macMouseDragStartTime = val.time.timeIntervalSinceReferenceDate
                                    }
                                    let res = computeZoomedPanAndOverscroll(
                                        currentOffset: base,
                                        delta: val.translation,
                                        width: containerW,
                                        height: containerH,
                                        scale: zoomScale
                                    )
                                    if !macZoomedTurnActive {
                                        macPanOffset = res.offset
                                        let isMostlyHorizontal = abs(val.translation.width) > abs(val.translation.height) * 1.1
                                        if abs(res.overflowX) >= 16 && isMostlyHorizontal {
                                            macZoomedTurnActive = true
                                        }
                                    }
                                    if macZoomedTurnActive {
                                        macZoomedOverscrollX = res.overflowX
                                        handleMacHorizontalDragChanged(
                                            rawDx: res.overflowX,
                                            width: containerW,
                                            spreadsCount: spreads.count,
                                            curIdx: curIdx,
                                            allowWhileZoomed: true
                                        )
                                    }
                                    return
                                }
                                guard abs(val.translation.width) >= 16,
                                      abs(val.translation.width) > abs(val.translation.height) * 1.1
                                else { return }
                                if macMouseDragStartTime == 0 {
                                    macMouseDragStartTime = val.time.timeIntervalSinceReferenceDate
                                }
                                handleMacHorizontalDragChanged(
                                    rawDx: val.translation.width,
                                    width: containerW,
                                    spreadsCount: spreads.count,
                                    curIdx: curIdx
                                )
                            }
                            .onEnded { val in
                                guard !isPdfSelecting else {
                                    macPanDragStart = nil
                                    macMouseDragStartTime = 0
                                    return
                                }
                                if zoomScale > 1.05 {
                                    macPanDragStart = nil
                                    let durationMs = macMouseDragStartTime > 0
                                        ? max(1.0, (val.time.timeIntervalSinceReferenceDate - macMouseDragStartTime) * 1000.0)
                                        : 200.0
                                    macMouseDragStartTime = 0
                                    let wasTurnActive = macZoomedTurnActive
                                    let overscroll = macZoomedOverscrollX
                                    macZoomedTurnActive = false
                                    macZoomedOverscrollX = 0
                                    if wasTurnActive && macIsDragging {
                                        let velocityPtPerMs = (val.predictedEndTranslation.width - val.translation.width) / 150.0
                                        handleMacHorizontalDragEnded(
                                            rawDx: overscroll,
                                            velocityPtPerMs: velocityPtPerMs,
                                            durationMs: durationMs,
                                            cancelled: false,
                                            width: containerW,
                                            spreads: spreads,
                                            curIdx: curIdx
                                        )
                                    }
                                    return
                                }
                                let durationMs = macMouseDragStartTime > 0
                                    ? max(1.0, (val.time.timeIntervalSinceReferenceDate - macMouseDragStartTime) * 1000.0)
                                    : 200.0
                                macMouseDragStartTime = 0
                                guard macIsDragging else { return }
                                let velocityPtPerMs = (val.predictedEndTranslation.width - val.translation.width) / 150.0
                                handleMacHorizontalDragEnded(
                                    rawDx: val.translation.width,
                                    velocityPtPerMs: velocityPtPerMs,
                                    durationMs: durationMs,
                                    cancelled: false,
                                    width: containerW,
                                    spreads: spreads,
                                    curIdx: curIdx
                                )
                            }
                    )
                    .onChange(of: curIdx) { _, _ in
                        zoomScale = 1.0
                        macPanOffset = .zero
                        macPanDragStart = nil
                    }
                    .task(id: "\(curIdx)|\(darkPaletteKey)") {
                        let next = (activeSpread.rightPage ?? activeSpread.leftPage) + 1
                        let prev = activeSpread.leftPage - 1
                        let dark = isDarkTheme
                        let bg = darkBgHex
                        let fg = darkFgHex
                        for prefetch in [next, prev] where prefetch >= 0 && prefetch < pageCount {
                            Task.detached(priority: .utility) {
                                await loadOrRenderPdfPage(
                                    bookId: bookId,
                                    pageIndex: prefetch,
                                    widthPx: baseRenderBucket,
                                    isDarkTheme: dark,
                                    darkBgHex: bg,
                                    darkFgHex: fg
                                )
                            }
                        }
                    }
                    #endif
                }
            }
            .coordinateSpace(name: "pdfReaderViewport")
        }
        .onAppear {
            syncRetainedCacheBook(to: bookId)
        }
        .onDisappear {
            syncRetainedCacheBook(to: nil)
        }
        .onChange(of: bookId) { nextBookId in
            syncRetainedCacheBook(to: nextBookId)
            activeSelection?.wrappedValue = nil
            isPdfSelecting = false
            pageFrames = [:]
            pageRenderedHighlights = [:]
            #if os(macOS)
            zoomScale = 1.0
            macPanOffset = .zero
            macZoomScale?.wrappedValue = 1.0
            #endif
        }
        .onChange(of: darkPaletteKey) { nextKey in
            PdfBitmapCache.shared.removeOtherThemes(forBookId: bookId, keepingThemeKey: nextKey)
        }
        #if os(macOS)
        .onChange(of: zoomScale) { next in
            if abs((macZoomScale?.wrappedValue ?? next) - next) > 0.001 {
                macZoomScale?.wrappedValue = next
            }
        }
        .onChange(of: macZoomScale?.wrappedValue ?? zoomScale) { next in
            let clamped = min(4.0, max(1.0, next))
            if abs(zoomScale - clamped) > 0.001 {
                withAnimation(.easeInOut(duration: 0.16)) {
                    zoomScale = clamped
                    if clamped <= 1.05 {
                        macPanOffset = .zero
                    }
                }
            }
        }
        #endif
    }

    /// Returns the lemma whose underline contains `viewportPoint`, if any.
    ///
    /// `vocabMarks` holds only the visible page, so no page bookkeeping is
    /// needed; a few points of vertical slack keep the thin line tappable.
    private func hitTestVocabMark(viewportPoint: CGPoint, spread: PdfSpread, pageSize: CGSize) -> String? {
        guard !vocabMarksByPage.isEmpty, pageSize.width > 1, pageSize.height > 1 else { return nil }
        let candidatePages = Array(Set([spread.leftPage, spread.rightPage, currentPage].compactMap { $0 }))
        for pIdx in candidatePages {
            let marks = vocabMarksByPage[pIdx] ?? []
            guard !marks.isEmpty else { continue }
            let frame = pageFrames[pIdx]
            let box = (frame != nil && frame!.width > 1 && frame!.height > 1)
                ? frame!
                : CGRect(origin: .zero, size: pageSize)
            guard box.contains(viewportPoint) else { continue }
            let nx = Float((viewportPoint.x - box.minX) / box.width)
            let ny = Float((viewportPoint.y - box.minY) / box.height)
            let slackY: Float = 10 / Float(max(1, box.height))
            for mark in marks {
                for rawRect in mark.rects {
                    let norm = PdfNormRect(
                        left: rawRect.left,
                        top: rawRect.top,
                        right: rawRect.right,
                        bottom: rawRect.bottom
                    )
                    guard let mapped = mapPdfRectToCroppedView(norm, crop: cropInsets) else { continue }
                    if nx >= mapped.left, nx <= mapped.right,
                       ny >= mapped.top, ny <= mapped.bottom + slackY
                    {
                        return encodePdfVocabTapPayload(mark: mark, pageIndex: pIdx)
                    }
                }
            }
        }
        return nil
    }

    @MainActor
    private func selectPdfTextAtTap(
        viewportPoint: CGPoint,
        spread: PdfSpread,
        pageSize: CGSize,
        paragraph: Bool
    ) async -> Bool {
        guard pageSize.width > 1, pageSize.height > 1,
              let engine = try? ReaderEngineHolder.shared.engine()
        else { return false }

        let candidatePages = Array(Set([spread.leftPage, spread.rightPage, currentPage].compactMap { $0 }))
        for pIdx in candidatePages {
            let frame = pageFrames[pIdx]
            let box = (frame != nil && frame!.width > 1 && frame!.height > 1)
                ? frame!
                : CGRect(origin: .zero, size: pageSize)
            guard box.contains(viewportPoint) else { continue }
            let mapped = mapCroppedViewPointToPdfNorm(
                viewX: viewportPoint.x - box.minX,
                viewY: viewportPoint.y - box.minY,
                viewW: box.width,
                viewH: box.height,
                crop: cropInsets
            )
            let dto: PdfTextSelectionDto?
            if paragraph {
                dto = try? await engine.pdfParagraphRangeAt(
                    bookId: bookId,
                    pageIndex: UInt32(pIdx),
                    normX: mapped.normX,
                    normY: mapped.normY
                )
            } else {
                dto = try? await engine.pdfWordRangeAt(
                    bookId: bookId,
                    pageIndex: UInt32(pIdx),
                    normX: mapped.normX,
                    normY: mapped.normY
                )
            }
            guard let dto, !dto.rects.isEmpty else { continue }
            let rects = dto.rects.map {
                PdfNormRect(left: $0.left, top: $0.top, right: $0.right, bottom: $0.bottom)
            }
            let anchor = computePdfSelectionViewportAnchor(
                rects: rects,
                crop: cropInsets,
                pageFrame: box,
                viewportSize: pageSize
            )
            let sel = PdfActiveSelection(
                pageIndex: pIdx,
                startChar: Int(dto.startChar),
                endChar: Int(dto.endChar),
                text: dto.text,
                rects: rects,
                anchorNormX: anchor.anchorX,
                topNormY: anchor.topY,
                bottomNormY: anchor.bottomY
            )
            activeSelection?.wrappedValue = sel
            lastSelectionEndUptime = ProcessInfo.processInfo.systemUptime
            onSelectionMenuRequested?(sel.anchorNormX, sel.topNormY, sel.bottomNormY)
            return true
        }
        return false
    }

    @ViewBuilder
    private func pdfSpreadContent(
        spread: PdfSpread,
        renderBucket: Int,
        viewportSize: CGSize,
        isInteractive: Bool,
        isZoomed: Bool = false
    ) -> some View {
        HStack(spacing: 8) {
            PdfSinglePageView(
                bookId: bookId,
                pageIndex: spread.leftPage,
                renderWidthPx: renderBucket,
                fitWidth: fitWidth,
                isDarkTheme: isDarkTheme,
                darkBgHex: darkBgHex,
                darkFgHex: darkFgHex,
                highlightQuery: highlightQuery,
                cropInsets: cropInsets,
                notes: notes,
                vocabMarks: vocabMarksByPage[spread.leftPage] ?? [],
                viewportSize: viewportSize,
                isInteractive: isInteractive,
                isZoomed: isZoomed,
                activeSelection: activeSelection,
                isPdfSelecting: $isPdfSelecting,
                lastSelectionEndUptime: $lastSelectionEndUptime,
                onPageFrameChanged: { pIdx, frame in
                    pageFrames[pIdx] = frame
                },
                onHighlightsLoaded: { pIdx, items in
                    pageRenderedHighlights[pIdx] = items
                },
                onSelectionMenuRequested: onSelectionMenuRequested,
                onSelectionMenuDismissed: onSelectionMenuDismissed
            )
            if let right = spread.rightPage {
                PdfSinglePageView(
                    bookId: bookId,
                    pageIndex: right,
                    renderWidthPx: renderBucket,
                    fitWidth: fitWidth,
                    isDarkTheme: isDarkTheme,
                    darkBgHex: darkBgHex,
                    darkFgHex: darkFgHex,
                    highlightQuery: highlightQuery,
                    cropInsets: cropInsets,
                    notes: notes,
                    vocabMarks: vocabMarksByPage[right] ?? [],
                    viewportSize: viewportSize,
                    isInteractive: isInteractive,
                    isZoomed: isZoomed,
                    activeSelection: activeSelection,
                    isPdfSelecting: $isPdfSelecting,
                    lastSelectionEndUptime: $lastSelectionEndUptime,
                    onPageFrameChanged: { pIdx, frame in
                        pageFrames[pIdx] = frame
                    },
                    onHighlightsLoaded: { pIdx, items in
                        pageRenderedHighlights[pIdx] = items
                    },
                    onSelectionMenuRequested: onSelectionMenuRequested,
                    onSelectionMenuDismissed: onSelectionMenuDismissed
                )
            }
        }
    }

    private func hitTestActiveSelection(viewportPoint: CGPoint, selection: PdfActiveSelection) -> Bool {
        guard let frame = pageFrames[selection.pageIndex],
              frame.width > 1, frame.height > 1
        else { return false }
        let localPt = CGPoint(x: viewportPoint.x - frame.minX, y: viewportPoint.y - frame.minY)
        let pad: CGFloat = 14
        for rawRect in selection.rects {
            guard let mapped = mapPdfRectToCroppedView(rawRect, crop: cropInsets) else { continue }
            let r = CGRect(
                x: CGFloat(mapped.left) * frame.width - pad,
                y: CGFloat(mapped.top) * frame.height - pad,
                width: CGFloat(mapped.right - mapped.left) * frame.width + pad * 2,
                height: CGFloat(mapped.bottom - mapped.top) * frame.height + pad * 2
            )
            if r.contains(localPt) {
                return true
            }
        }
        return false
    }

    private func hitTestSavedHighlight(viewportPoint: CGPoint, spread: PdfSpread) -> String? {
        let visiblePages = [spread.leftPage, spread.rightPage].compactMap { $0 }
        for pageIdx in visiblePages {
            guard let frame = pageFrames[pageIdx],
                  frame.contains(viewportPoint),
                  let highlights = pageRenderedHighlights[pageIdx],
                  !highlights.isEmpty
            else { continue }
            let localPt = CGPoint(x: viewportPoint.x - frame.minX, y: viewportPoint.y - frame.minY)
            if let noteId = pdfHighlightHitTest(
                pointInPage: localPt,
                pageSize: frame.size,
                crop: cropInsets,
                highlights: highlights
            ) {
                return noteId
            }
        }
        return nil
    }

    @ViewBuilder
    private func pdfViewportEdgeFadeOverlay(backdropColor: Color, showHorizontal: Bool) -> some View {
        ZStack {
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [backdropColor, backdropColor.opacity(0)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 18)
                Spacer(minLength: 0)
                LinearGradient(
                    colors: [backdropColor.opacity(0), backdropColor],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 18)
            }
            if showHorizontal {
                HStack(spacing: 0) {
                    LinearGradient(
                        colors: [backdropColor, backdropColor.opacity(0)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 14)
                    Spacer(minLength: 0)
                    LinearGradient(
                        colors: [backdropColor.opacity(0), backdropColor],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 14)
                }
            }
        }
        .allowsHitTesting(false)
    }

    #if os(macOS)
    private func clampedPanOffset(
        _ raw: CGSize,
        width: CGFloat,
        height: CGFloat,
        scale: CGFloat
    ) -> CGSize {
        let maxX = max(0, width * (scale - 1.0) / 2.0)
        let maxY = max(0, height * (scale - 1.0) / 2.0)
        return CGSize(
            width: min(maxX, max(-maxX, raw.width)),
            height: min(maxY, max(-maxY, raw.height))
        )
    }

    private func handleMacHorizontalDragChanged(
        rawDx: CGFloat,
        width: CGFloat,
        spreadsCount: Int,
        curIdx: Int,
        allowWhileZoomed: Bool = false
    ) {
        guard zoomScale <= 1.05 || allowWhileZoomed else { return }
        if !macIsDragging {
            outgoingSpreadIdx = nil
            macTransitionGen += 1
            macIsDragging = true
        }
        if rawDx < 0 {
            let canNext = curIdx + 1 < spreadsCount
            macDragOffset = canNext
                ? max(-width, min(0, rawDx))
                : CGFloat(tanh(Double(rawDx) / 140.0) * 64.0)
        } else if rawDx > 0 {
            let canPrev = curIdx - 1 >= 0
            macDragOffset = canPrev
                ? max(0, min(width, rawDx))
                : CGFloat(tanh(Double(rawDx) / 140.0) * 64.0)
        } else {
            macDragOffset = 0
        }
    }

    private func handleMacHorizontalDragEnded(
        rawDx: CGFloat,
        velocityPtPerMs: CGFloat,
        durationMs: Double,
        cancelled: Bool,
        width: CGFloat,
        spreads: [PdfSpread],
        curIdx: Int
    ) {
        guard macIsDragging else { return }
        macIsDragging = false
        let currentOffset = macDragOffset
        let dir = rawDx < 0 ? 1 : (rawDx > 0 ? -1 : 0)
        let hasAdjacent = (dir > 0 && curIdx + 1 < spreads.count) || (dir < 0 && curIdx - 1 >= 0)
        let validDirection = (dir > 0 && currentOffset < 0) || (dir < 0 && currentOffset > 0)
        let committed = !cancelled
            && hasAdjacent
            && validDirection
            && shouldCommitHorizontalPageTurn(
                dir: dir,
                totalDxPt: Double(rawDx),
                velocityPtPerMs: Double(velocityPtPerMs),
                widthPt: Double(width),
                durationMs: durationMs
            )

        if committed {
            let targetIdx = curIdx + dir
            let remainingFrac = max(0.0, min(1.0, 1.0 - Double(abs(currentOffset)) / Double(max(1.0, width))))
            let dur = computePageTurnDurationSec(widthPt: Double(width), remainingFraction: remainingFrac, isTap: false)
            outgoingSpreadIdx = curIdx
            outgoingDirection = dir
            displayedSpreadIdx = targetIdx
            macDragOffset = currentOffset + CGFloat(dir) * width
            macTransitionGen += 1
            let gen = macTransitionGen
            withAnimation(.easeOut(duration: dur)) {
                macDragOffset = 0
            } completion: {
                if macTransitionGen == gen {
                    outgoingSpreadIdx = nil
                }
            }
            onPageSelected(spreads[targetIdx].leftPage)
        } else {
            let frac = min(1.0, Double(abs(currentOffset)) / Double(max(1.0, width)))
            let dur = computePageTurnDurationSec(widthPt: Double(width), remainingFraction: frac, isTap: false)
            withAnimation(.easeOut(duration: dur)) {
                macDragOffset = 0
            }
        }
    }
    #endif
}

@MainActor
private final class PdfSelectionCoalescer: ObservableObject {
    private(set) var generation: Int = 0
    private var inFlightTask: Task<Void, Never>?
    private var pendingWork: (@MainActor (Int) async -> Void)?

    func reset() {
        generation += 1
        pendingWork = nil
        inFlightTask?.cancel()
        inFlightTask = nil
    }

    func submit(_ work: @escaping @MainActor (Int) async -> Void) {
        let gen = generation
        if inFlightTask != nil {
            pendingWork = work
            return
        }
        inFlightTask = Task { [weak self] in
            var nextWork: (@MainActor (Int) async -> Void)? = work
            while let current = nextWork {
                guard let self, gen == self.generation, !Task.isCancelled else { break }
                await current(gen)
                guard !Task.isCancelled else { break }
                nextWork = self.pendingWork
                self.pendingWork = nil
            }
            if let self, gen == self.generation {
                self.inFlightTask = nil
            }
        }
    }
}

private func pdfHighlightColor(for id: String) -> Color {
    HIGHLIGHT_COLORS.first { $0.id == id }?.color ?? Color(hex: "#FFD54F")
}

private struct PdfSinglePageView: View {
    let bookId: String
    let pageIndex: Int
    let renderWidthPx: Int
    let fitWidth: Bool
    let isDarkTheme: Bool
    let darkBgHex: String
    let darkFgHex: String
    let highlightQuery: String?
    var cropInsets: PdfCropInsets = .zero
    var notes: [BookNoteDto] = []
    /// Vocabulary underlines for this page only.
    var vocabMarks: [PdfVocabMarkDto] = []
    var viewportSize: CGSize = .zero
    var isInteractive: Bool = true
    var isZoomed: Bool = false
    var activeSelection: Binding<PdfActiveSelection?>? = nil
    @Binding var isPdfSelecting: Bool
    @Binding var lastSelectionEndUptime: TimeInterval
    var onPageFrameChanged: (Int, CGRect) -> Void = { _, _ in }
    var onHighlightsLoaded: (Int, [PdfRenderedHighlight]) -> Void = { _, _ in }
    var onSelectionMenuRequested: ((_ normX: Float, _ topY: Float, _ bottomY: Float) -> Void)? = nil
    var onSelectionMenuDismissed: (() -> Void)? = nil

    @State private var image: CGImage?
    @State private var loadedPageKey: String
    @State private var loadedThemeKey: String
    @State private var showLoadingIndicator = false
    @State private var searchSegments: [PdfTextSegmentDto] = []
    @State private var renderedHighlights: [PdfRenderedHighlight] = []
    @State private var currentPageFrame: CGRect = .zero
    @State private var currentPageLocalSize: CGSize = .zero
    @State private var dragAnchorRange: (start: Int, end: Int)? = nil
    @State private var hasTriggeredWordForGesture = false
    @State private var handleDragFixedChar: Int? = nil
    @State private var isDraggingHandle = false
    @State private var handleDragYOffset: CGFloat = 0
    #if os(macOS)
    @State private var macHoverLocation: CGPoint? = nil
    @State private var macHoverCharIndex: Int? = nil
    @State private var macHoverCharPoint: CGPoint? = nil
    @State private var macLastHoverQueryPt: CGPoint = .zero
    @State private var macIsShowingIBeam = false
    @State private var isMacDirectDragging = false
    @State private var isMacLongPressSelecting = false
    @State private var macRejectedDirectDrag = false
    @StateObject private var hoverCoalescer = PdfSelectionCoalescer()
    #endif
    @StateObject private var selectionCoalescer = PdfSelectionCoalescer()

    init(
        bookId: String,
        pageIndex: Int,
        renderWidthPx: Int,
        fitWidth: Bool,
        isDarkTheme: Bool,
        darkBgHex: String,
        darkFgHex: String,
        highlightQuery: String?,
        cropInsets: PdfCropInsets = .zero,
        notes: [BookNoteDto] = [],
        vocabMarks: [PdfVocabMarkDto] = [],
        viewportSize: CGSize = .zero,
        isInteractive: Bool = true,
        isZoomed: Bool = false,
        activeSelection: Binding<PdfActiveSelection?>? = nil,
        isPdfSelecting: Binding<Bool> = .constant(false),
        lastSelectionEndUptime: Binding<TimeInterval> = .constant(0),
        onPageFrameChanged: @escaping (Int, CGRect) -> Void = { _, _ in },
        onHighlightsLoaded: @escaping (Int, [PdfRenderedHighlight]) -> Void = { _, _ in },
        onSelectionMenuRequested: ((_ normX: Float, _ topY: Float, _ bottomY: Float) -> Void)? = nil,
        onSelectionMenuDismissed: (() -> Void)? = nil
    ) {
        self.bookId = bookId
        self.pageIndex = pageIndex
        self.renderWidthPx = renderWidthPx
        self.fitWidth = fitWidth
        self.isDarkTheme = isDarkTheme
        self.darkBgHex = darkBgHex
        self.darkFgHex = darkFgHex
        self.highlightQuery = highlightQuery
        self.cropInsets = cropInsets
        self.notes = notes
        self.vocabMarks = vocabMarks
        self.viewportSize = viewportSize
        self.isInteractive = isInteractive
        self.isZoomed = isZoomed
        self.activeSelection = activeSelection
        self._isPdfSelecting = isPdfSelecting
        self._lastSelectionEndUptime = lastSelectionEndUptime
        self.onPageFrameChanged = onPageFrameChanged
        self.onHighlightsLoaded = onHighlightsLoaded
        self.onSelectionMenuRequested = onSelectionMenuRequested
        self.onSelectionMenuDismissed = onSelectionMenuDismissed
        let themeKey = isDarkTheme ? "\(darkBgHex)|\(darkFgHex)" : "light"
        let key = "\(bookId):\(pageIndex)@\(renderWidthPx):\(themeKey)"
        let initialImg = PdfBitmapCache.shared.get(key: key)
        self._image = State(initialValue: initialImg)
        self._loadedPageKey = State(initialValue: initialImg != nil ? "\(bookId):\(pageIndex)" : "")
        self._loadedThemeKey = State(initialValue: initialImg != nil ? themeKey : "")
    }

    @ViewBuilder
    private func normalizedRectOverlay(
        rects: [PdfNormRect],
        fill: Color
    ) -> some View {
        GeometryReader { geo in
            ForEach(Array(rects.enumerated()), id: \.offset) { _, seg in
                if let mapped = mapPdfRectToCroppedView(seg, crop: cropInsets) {
                    let x = CGFloat(mapped.left) * geo.size.width
                    let y = CGFloat(mapped.top) * geo.size.height
                    let w = max(0, CGFloat(mapped.right - mapped.left) * geo.size.width)
                    let h = max(0, CGFloat(mapped.bottom - mapped.top) * geo.size.height)
                    Rectangle()
                        .fill(fill)
                        .frame(width: w, height: h)
                        .position(x: x + w / 2, y: y + h / 2)
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// Returns the lemma whose underline contains `viewportPoint`, if any.
    ///
    /// `vocabMarks` holds only the visible page, so no page bookkeeping is
    /// needed; a few points of vertical slack keep the thin line tappable.
    private func hitTestVocabMark(viewportPoint: CGPoint, pageSize: CGSize) -> String? {
        guard !vocabMarks.isEmpty, pageSize.width > 1, pageSize.height > 1 else { return nil }
        let nx = Float(viewportPoint.x / pageSize.width)
        let ny = Float(viewportPoint.y / pageSize.height)
        let slackY: Float = 10 / Float(max(1, pageSize.height))
        for mark in vocabMarks {
            for rawRect in mark.rects {
                let norm = PdfNormRect(
                    left: rawRect.left,
                    top: rawRect.top,
                    right: rawRect.right,
                    bottom: rawRect.bottom
                )
                guard let mapped = mapPdfRectToCroppedView(norm, crop: cropInsets) else { continue }
                if nx >= mapped.left, nx <= mapped.right,
                   ny >= mapped.top, ny <= mapped.bottom + slackY
                {
                    return encodePdfVocabTapPayload(mark: mark, pageIndex: pageIndex)
                }
            }
        }
        return nil
    }

    @ViewBuilder
    private func savedHighlightsOverlay() -> some View {
        GeometryReader { geo in
            ForEach(Array(renderedHighlights.enumerated()), id: \.offset) { _, hl in
                let baseColor = pdfHighlightColor(for: hl.color)
                ForEach(Array(hl.rects.enumerated()), id: \.offset) { _, rawRect in
                    if let mapped = mapPdfRectToCroppedView(rawRect, crop: cropInsets) {
                        let x = CGFloat(mapped.left) * geo.size.width
                        let y = CGFloat(mapped.top) * geo.size.height
                        let w = max(0, CGFloat(mapped.right - mapped.left) * geo.size.width)
                        let h = max(0, CGFloat(mapped.bottom - mapped.top) * geo.size.height)
                        if hl.style == "underline" {
                            ZStack(alignment: .bottom) {
                                Rectangle()
                                    .fill(baseColor.opacity(0.08))
                                Rectangle()
                                    .fill(baseColor.opacity(0.88))
                                    .frame(height: 2.5)
                            }
                            .frame(width: w, height: h)
                            .position(x: x + w / 2, y: y + h / 2)
                        } else {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(baseColor.opacity(isDarkTheme ? 0.36 : 0.30))
                                .frame(width: w, height: h)
                                .position(x: x + w / 2, y: y + h / 2)
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// 1..3 rounded horizontal pill bars underneath the word so high-frequency
    /// words stand out without colliding with body text or superscript footnotes.
    @ViewBuilder
    private func vocabMarksOverlay() -> some View {
        if !vocabMarks.isEmpty {
            GeometryReader { geo in
                let barHeight: CGFloat = 2.4
                let barGap: CGFloat = 2.6
                let maxBarWidth: CGFloat = 8.0
                let minBarWidth: CGFloat = 2.0
                ForEach(Array(vocabMarks.enumerated()), id: \.offset) { _, mark in
                    let barCount = min(3, max(1, Int(mark.depth)))
                    let color = vocabColor(depth: mark.depth)
                    ForEach(Array(mark.rects.enumerated()), id: \.offset) { _, rawRect in
                        let norm = PdfNormRect(
                            left: rawRect.left,
                            top: rawRect.top,
                            right: rawRect.right,
                            bottom: rawRect.bottom
                        )
                        if let mapped = mapPdfRectToCroppedView(norm, crop: cropInsets) {
                            let x = CGFloat(mapped.left) * geo.size.width
                            let y = CGFloat(mapped.top) * geo.size.height
                            let w = max(0, CGFloat(mapped.right - mapped.left) * geo.size.width)
                            let h = max(0, CGFloat(mapped.bottom - mapped.top) * geo.size.height)
                            if w > 0, h > 0 {
                                let available = max(CGFloat(barCount) * minBarWidth, w - CGFloat(barCount - 1) * barGap)
                                let barW = min(maxBarWidth, available / CGFloat(barCount))
                                let totalSpan = CGFloat(barCount) * barW + CGFloat(barCount - 1) * barGap
                                let startX = x + (w - totalSpan) / 2
                                let barY = min(geo.size.height - barHeight / 2, y + h + barHeight * 0.4)
                                ForEach(0..<barCount, id: \.self) { idx in
                                    Capsule()
                                        .fill(color)
                                        .frame(width: barW, height: barHeight)
                                        .position(
                                            x: startX + barW / 2 + CGFloat(idx) * (barW + barGap),
                                            y: barY
                                        )
                                }
                            }
                        }
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }

    private func vocabColor(depth: UInt8) -> Color {
        let base = isDarkTheme
            ? Color(red: 0.97, green: 0.44, blue: 0.44)
            : Color(red: 0.86, green: 0.15, blue: 0.15)
        return depth >= 3 ? base : base.opacity(isDarkTheme ? 0.92 : 0.88)
    }

    @ViewBuilder
    private func activeSelectionHandlesOverlay(selection: PdfActiveSelection) -> some View {
        let mapped = selection.rects.compactMap { mapPdfRectToCroppedView($0, crop: cropInsets) }
        if let first = mapped.first, let last = mapped.last {
            #if os(iOS)
            let handleHitWidth: CGFloat = 44
            let handleVerticalPad: CGFloat = 24
            #else
            let handleHitWidth: CGFloat = 22
            let handleVerticalPad: CGFloat = 16
            #endif
            GeometryReader { geo in
                let startLineH = max(12, CGFloat(first.bottom - first.top) * geo.size.height)
                let startX = CGFloat(first.left) * geo.size.width
                let startTopY = CGFloat(first.top) * geo.size.height

                let endLineH = max(12, CGFloat(last.bottom - last.top) * geo.size.height)
                let endX = CGFloat(last.right) * geo.size.width
                let endTopY = CGFloat(last.top) * geo.size.height

                // Start teardrop handle (above top-left of first rect)
                ZStack {
                    VStack(spacing: 0) {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 11, height: 11)
                        Rectangle()
                            .fill(Color.accentColor)
                            .frame(width: 2, height: startLineH)
                    }
                    .frame(width: handleHitWidth, height: startLineH + handleVerticalPad, alignment: .center)
                    .contentShape(Rectangle())
                }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .named("pdfPageLocal_\(pageIndex)"))
                        .onChanged { val in
                            isDraggingHandle = true
                            isPdfSelecting = true
                            if handleDragFixedChar == nil {
                                #if os(iOS)
                                onSelectionMenuDismissed?()
                                #endif
                                selectionCoalescer.reset()
                                handleDragFixedChar = selection.endChar
                                let lineCenterY = startTopY + startLineH * 0.5
                                handleDragYOffset = min(18, max(-18, lineCenterY - val.startLocation.y))
                            }
                            guard let fixedEnd = handleDragFixedChar else { return }
                            let pt = CGPoint(x: val.location.x, y: val.location.y + handleDragYOffset)
                            let pageSize = geo.size
                            selectionCoalescer.submit { gen in
                                await updateStartHandle(
                                    pointInPage: pt,
                                    pageSize: pageSize,
                                    fixedEndChar: fixedEnd,
                                    generation: gen
                                )
                            }
                        }
                        .onEnded { _ in
                            handleDragFixedChar = nil
                            handleDragYOffset = 0
                            isDraggingHandle = false
                            isPdfSelecting = false
                            lastSelectionEndUptime = ProcessInfo.processInfo.systemUptime
                            #if os(iOS)
                            if let sel = activeSelection?.wrappedValue {
                                onSelectionMenuRequested?(sel.anchorNormX, sel.topNormY, sel.bottomNormY)
                            }
                            #endif
                        }
                )
                .position(x: startX, y: startTopY + (startLineH - 11) / 2)

                // End teardrop handle (below bottom-right of last rect)
                ZStack {
                    VStack(spacing: 0) {
                        Rectangle()
                            .fill(Color.accentColor)
                            .frame(width: 2, height: endLineH)
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 11, height: 11)
                    }
                    .frame(width: handleHitWidth, height: endLineH + handleVerticalPad, alignment: .center)
                    .contentShape(Rectangle())
                }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .named("pdfPageLocal_\(pageIndex)"))
                        .onChanged { val in
                            isDraggingHandle = true
                            isPdfSelecting = true
                            if handleDragFixedChar == nil {
                                #if os(iOS)
                                onSelectionMenuDismissed?()
                                #endif
                                selectionCoalescer.reset()
                                handleDragFixedChar = selection.startChar
                                let lineCenterY = endTopY + endLineH * 0.5
                                handleDragYOffset = min(18, max(-18, lineCenterY - val.startLocation.y))
                            }
                            guard let fixedStart = handleDragFixedChar else { return }
                            let pt = CGPoint(x: val.location.x, y: val.location.y + handleDragYOffset)
                            let pageSize = geo.size
                            selectionCoalescer.submit { gen in
                                await updateEndHandle(
                                    pointInPage: pt,
                                    pageSize: pageSize,
                                    fixedStartChar: fixedStart,
                                    generation: gen
                                )
                            }
                        }
                        .onEnded { _ in
                            handleDragFixedChar = nil
                            handleDragYOffset = 0
                            isDraggingHandle = false
                            isPdfSelecting = false
                            lastSelectionEndUptime = ProcessInfo.processInfo.systemUptime
                            #if os(iOS)
                            if let sel = activeSelection?.wrappedValue {
                                onSelectionMenuRequested?(sel.anchorNormX, sel.topNormY, sel.bottomNormY)
                            }
                            #endif
                        }
                )
                .position(x: endX, y: endTopY + (endLineH + 11) / 2)
            }
            .zIndex(10)
        }
    }

    @MainActor
    private func publishSelection(_ dto: PdfTextSelectionDto, pageSize: CGSize) {
        let rects = dto.rects.map {
            PdfNormRect(left: $0.left, top: $0.top, right: $0.right, bottom: $0.bottom)
        }
        guard !rects.isEmpty else { return }
        let frame = currentPageFrame.width > 1 ? currentPageFrame : CGRect(origin: .zero, size: pageSize)
        let vp = viewportSize.width > 1 ? viewportSize : frame.size
        let anchor = computePdfSelectionViewportAnchor(
            rects: rects,
            crop: cropInsets,
            pageFrame: frame,
            viewportSize: vp
        )
        activeSelection?.wrappedValue = PdfActiveSelection(
            pageIndex: pageIndex,
            startChar: Int(dto.startChar),
            endChar: Int(dto.endChar),
            text: dto.text,
            rects: rects,
            anchorNormX: anchor.anchorX,
            topNormY: anchor.topY,
            bottomNormY: anchor.bottomY
        )
    }

    @MainActor
    private func startWordSelection(at pointInPage: CGPoint, pageSize: CGSize, generation: Int) async {
        guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
        let mapped = mapCroppedViewPointToPdfNorm(
            viewX: pointInPage.x,
            viewY: pointInPage.y,
            viewW: pageSize.width,
            viewH: pageSize.height,
            crop: cropInsets
        )
        guard let dto = try? await engine.pdfWordRangeAt(
            bookId: bookId,
            pageIndex: UInt32(pageIndex),
            normX: mapped.normX,
            normY: mapped.normY
        ) else { return }
        guard generation == selectionCoalescer.generation, !Task.isCancelled else { return }
        dragAnchorRange = (Int(dto.startChar), Int(dto.endChar))
        publishSelection(dto, pageSize: pageSize)
    }

    @MainActor
    private func extendInitialDragSelection(to pointInPage: CGPoint, pageSize: CGSize, generation: Int) async {
        guard let anchor = dragAnchorRange else {
            await startWordSelection(at: pointInPage, pageSize: pageSize, generation: generation)
            return
        }
        guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
        let mapped = mapCroppedViewPointToPdfNorm(
            viewX: pointInPage.x,
            viewY: pointInPage.y,
            viewW: pageSize.width,
            viewH: pageSize.height,
            crop: cropInsets
        )
        guard let dto = try? await engine.pdfDragSelection(
            bookId: bookId,
            pageIndex: UInt32(pageIndex),
            anchorStart: UInt32(anchor.start),
            anchorEnd: UInt32(anchor.end),
            normX: mapped.normX,
            normY: mapped.normY
        ) else { return }
        guard generation == selectionCoalescer.generation, !Task.isCancelled else { return }
        publishSelection(dto, pageSize: pageSize)
    }

    #if os(macOS)
    @MainActor
    private func setMacIBeam(_ active: Bool) {
        if active && !macIsShowingIBeam {
            macIsShowingIBeam = true
            NSCursor.iBeam.push()
        } else if !active && macIsShowingIBeam {
            macIsShowingIBeam = false
            NSCursor.pop()
        }
    }

    @MainActor
    private func refreshMacHover(at loc: CGPoint, force: Bool = false) {
        guard isInteractive, image != nil, !isZoomed else {
            macHoverCharIndex = nil
            macHoverCharPoint = nil
            setMacIBeam(false)
            return
        }
        guard !isPdfSelecting else { return }
        if !force {
            guard hypot(loc.x - macLastHoverQueryPt.x, loc.y - macLastHoverQueryPt.y) >= 3.0 || macHoverCharIndex == nil else {
                return
            }
        }
        macLastHoverQueryPt = loc
        let pageSize = currentPageLocalSize.width > 1 ? currentPageLocalSize : currentPageFrame.size
        guard pageSize.width > 1 && pageSize.height > 1 else { return }
        let mapped = mapCroppedViewPointToPdfNorm(
            viewX: loc.x,
            viewY: loc.y,
            viewW: pageSize.width,
            viewH: pageSize.height,
            crop: cropInsets
        )
        hoverCoalescer.submit { gen in
            guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
            let hitIdx = try? await engine.pdfHitTestChar(
                bookId: bookId,
                pageIndex: UInt32(pageIndex),
                normX: mapped.normX,
                normY: mapped.normY
            )
            guard gen == hoverCoalescer.generation, !Task.isCancelled, isInteractive, !isZoomed else { return }
            macHoverCharIndex = hitIdx.map { Int($0) }
            macHoverCharPoint = hitIdx != nil ? loc : nil
            setMacIBeam(hitIdx != nil)
        }
    }

    @MainActor
    private func startDirectMacDragSelection(
        startPt: CGPoint,
        currentPt: CGPoint,
        pageSize: CGSize,
        fallbackAnchorChar: Int?,
        fallbackAnchorPoint: CGPoint?,
        generation: Int
    ) async {
        guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
        let startMapped = mapCroppedViewPointToPdfNorm(
            viewX: startPt.x,
            viewY: startPt.y,
            viewW: pageSize.width,
            viewH: pageSize.height,
            crop: cropInsets
        )
        let probed = (try? await engine.pdfHitTestChar(
            bookId: bookId,
            pageIndex: UInt32(pageIndex),
            normX: startMapped.normX,
            normY: startMapped.normY
        )).map { Int($0) }
        guard generation == selectionCoalescer.generation, !Task.isCancelled else { return }

        let freshFallbackAnchor: Int? = {
            guard let fb = fallbackAnchorChar, let fp = fallbackAnchorPoint else { return nil }
            return hypot(startPt.x - fp.x, startPt.y - fp.y) <= 16.0 ? fb : nil
        }()

        guard let anchorIdx = probed ?? freshFallbackAnchor else {
            await startWordSelection(at: startPt, pageSize: pageSize, generation: generation)
            await extendInitialDragSelection(to: currentPt, pageSize: pageSize, generation: generation)
            return
        }

        let startU32 = UInt32(max(0, anchorIdx))
        let endU32 = UInt32(max(0, anchorIdx) + 1)
        dragAnchorRange = (anchorIdx, anchorIdx + 1)

        let curMapped = mapCroppedViewPointToPdfNorm(
            viewX: currentPt.x,
            viewY: currentPt.y,
            viewW: pageSize.width,
            viewH: pageSize.height,
            crop: cropInsets
        )
        guard let dto = try? await engine.pdfDragSelection(
            bookId: bookId,
            pageIndex: UInt32(pageIndex),
            anchorStart: startU32,
            anchorEnd: endU32,
            normX: curMapped.normX,
            normY: curMapped.normY
        ) else { return }
        guard generation == selectionCoalescer.generation, !Task.isCancelled else { return }
        publishSelection(dto, pageSize: pageSize)
    }
    #endif

    @MainActor
    private func updateStartHandle(
        pointInPage: CGPoint,
        pageSize: CGSize,
        fixedEndChar: Int,
        generation: Int
    ) async {
        guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
        let mapped = mapCroppedViewPointToPdfNorm(
            viewX: pointInPage.x,
            viewY: pointInPage.y,
            viewW: pageSize.width,
            viewH: pageSize.height,
            crop: cropInsets
        )
        let fixed = UInt32(max(0, fixedEndChar))
        guard let dto = try? await engine.pdfDragSelection(
            bookId: bookId,
            pageIndex: UInt32(pageIndex),
            anchorStart: fixed,
            anchorEnd: fixed,
            normX: mapped.normX,
            normY: mapped.normY
        ) else { return }
        guard generation == selectionCoalescer.generation, !Task.isCancelled else { return }
        publishSelection(dto, pageSize: pageSize)
    }

    @MainActor
    private func updateEndHandle(
        pointInPage: CGPoint,
        pageSize: CGSize,
        fixedStartChar: Int,
        generation: Int
    ) async {
        guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
        let mapped = mapCroppedViewPointToPdfNorm(
            viewX: pointInPage.x,
            viewY: pointInPage.y,
            viewW: pageSize.width,
            viewH: pageSize.height,
            crop: cropInsets
        )
        let fixed = UInt32(max(0, fixedStartChar))
        guard let dto = try? await engine.pdfDragSelection(
            bookId: bookId,
            pageIndex: UInt32(pageIndex),
            anchorStart: fixed,
            anchorEnd: fixed,
            normX: mapped.normX,
            normY: mapped.normY
        ) else { return }
        guard generation == selectionCoalescer.generation, !Task.isCancelled else { return }
        publishSelection(dto, pageSize: pageSize)
    }

    private var pageNotes: [BookNoteDto] {
        let pIdx = UInt32(max(0, pageIndex))
        return notes.filter { $0.sectionIndex == pIdx && parseNoteCharRange($0.locator) != nil }
    }

    private var pageNotesSignature: String {
        pageNotes.map { "\($0.noteId):\($0.locator):\($0.color):\($0.style)" }.joined(separator: "|")
    }

    var body: some View {
        let pageKey = "\(bookId):\(pageIndex)"
        let themeKey = isDarkTheme ? "\(darkBgHex)|\(darkFgHex)" : "light"
        let renderKey = "\(bookId):\(pageIndex)@\(renderWidthPx):\(themeKey)"
        let exactCached = PdfBitmapCache.shared.get(key: renderKey)
        let activeSourceImage: CGImage? = exactCached
            ?? ((loadedPageKey == pageKey && loadedThemeKey == themeKey) ? image : nil)
        let displayImage = activeSourceImage.map { cropPdfCGImage(from: $0, crop: cropInsets) }
        let aspectImage = displayImage
            ?? (loadedPageKey == pageKey ? image.map { cropPdfCGImage(from: $0, crop: cropInsets) } : nil)
        let aspect: CGFloat = {
            if let aspectImage, aspectImage.height > 0 {
                return CGFloat(aspectImage.width) / CGFloat(aspectImage.height)
            }
            return 0.7
        }()
        let pageSel = (activeSelection?.wrappedValue?.pageIndex == pageIndex) ? activeSelection?.wrappedValue : nil

        ZStack {
            if let displayImage {
                Image(decorative: displayImage, scale: 1.0)
                    .interpolation(.high)
                    .resizable()
                    .aspectRatio(contentMode: .fit)

                if !renderedHighlights.isEmpty {
                    savedHighlightsOverlay()
                }

                if !vocabMarks.isEmpty {
                    vocabMarksOverlay()
                }

                if !searchSegments.isEmpty {
                    normalizedRectOverlay(
                        rects: searchSegments.map {
                            PdfNormRect(left: $0.left, top: $0.top, right: $0.right, bottom: $0.bottom)
                        },
                        fill: (isDarkTheme ? Color.white : Color.black).opacity(0.22)
                    )
                }

                if let pageSel {
                    normalizedRectOverlay(
                        rects: pageSel.rects,
                        fill: Color.accentColor.opacity(0.28)
                    )
                    if isInteractive {
                        activeSelectionHandlesOverlay(selection: pageSel)
                    }
                }
            } else if showLoadingIndicator {
                VStack(spacing: 8) {
                    ProgressView()
                    Text(L10n.format("reader_pdf_rendering_page_fmt", pageIndex + 1))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }
        .aspectRatio(aspect, contentMode: fitWidth ? .fit : .fit)
        .background(
            GeometryReader { pageGeo in
                let frame = pageGeo.frame(in: .named("pdfReaderViewport"))
                Color.clear
                    .onAppear {
                        currentPageLocalSize = pageGeo.size
                        currentPageFrame = frame
                        onPageFrameChanged(pageIndex, frame)
                    }
                    .onChange(of: pageGeo.size) { nextSize in
                        currentPageLocalSize = nextSize
                    }
                    .onChange(of: frame) { nextFrame in
                        currentPageFrame = nextFrame
                        onPageFrameChanged(pageIndex, nextFrame)
                        if let active = activeSelection?.wrappedValue, active.pageIndex == pageIndex {
                            let vp = viewportSize.width > 1 ? viewportSize : nextFrame.size
                            let anchor = computePdfSelectionViewportAnchor(
                                rects: active.rects,
                                crop: cropInsets,
                                pageFrame: nextFrame,
                                viewportSize: vp
                            )
                            activeSelection?.wrappedValue = PdfActiveSelection(
                                pageIndex: active.pageIndex,
                                startChar: active.startChar,
                                endChar: active.endChar,
                                text: active.text,
                                rects: active.rects,
                                anchorNormX: anchor.anchorX,
                                topNormY: anchor.topY,
                                bottomNormY: anchor.bottomY
                            )
                        }
                    }
            }
        )
        #if os(iOS)
        .overlay(
            IosPdfLongPressBridge(
                isEnabled: isInteractive && displayImage != nil && !isDraggingHandle,
                avoidNormalizedSegments: {
                    guard let pageSel else { return [] }
                    let mapped = pageSel.rects.compactMap { mapPdfRectToCroppedView($0, crop: cropInsets) }
                    guard let first = mapped.first, let last = mapped.last else { return [] }
                    return [
                        IosHandleAvoidSegment(
                            x: CGFloat(first.left),
                            topY: CGFloat(first.top),
                            bottomY: CGFloat(first.bottom)
                        ),
                        IosHandleAvoidSegment(
                            x: CGFloat(last.right),
                            topY: CGFloat(last.top),
                            bottomY: CGFloat(last.bottom)
                        )
                    ]
                }(),
                onBegan: { pt, sz in
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    isPdfSelecting = true
                    hasTriggeredWordForGesture = true
                    dragAnchorRange = nil
                    selectionCoalescer.reset()
                    let effectiveSize = sz.width > 1 ? sz : (currentPageLocalSize.width > 1 ? currentPageLocalSize : currentPageFrame.size)
                    selectionCoalescer.submit { gen in
                        await startWordSelection(at: pt, pageSize: effectiveSize, generation: gen)
                    }
                },
                onChanged: { pt, sz in
                    let effectiveSize = sz.width > 1 ? sz : (currentPageLocalSize.width > 1 ? currentPageLocalSize : currentPageFrame.size)
                    selectionCoalescer.submit { gen in
                        await extendInitialDragSelection(to: pt, pageSize: effectiveSize, generation: gen)
                    }
                },
                onEnded: {
                    isPdfSelecting = false
                    hasTriggeredWordForGesture = false
                    dragAnchorRange = nil
                    lastSelectionEndUptime = ProcessInfo.processInfo.systemUptime
                }
            )
            .allowsHitTesting(false)
        )
        #endif
        #if os(macOS)
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let loc):
                macHoverLocation = loc
                refreshMacHover(at: loc)
            case .ended:
                hoverCoalescer.reset()
                macHoverLocation = nil
                macHoverCharIndex = nil
                macHoverCharPoint = nil
                setMacIBeam(false)
            }
        }
        .onDisappear {
            hoverCoalescer.reset()
            macHoverCharIndex = nil
            macHoverCharPoint = nil
            setMacIBeam(false)
        }
        .onChange(of: isZoomed) { zoomed in
            if zoomed {
                hoverCoalescer.reset()
                macHoverCharIndex = nil
                macHoverCharPoint = nil
                setMacIBeam(false)
            } else if let loc = macHoverLocation {
                refreshMacHover(at: loc, force: true)
            }
        }
        .onChange(of: isInteractive) { active in
            if !active {
                hoverCoalescer.reset()
                macHoverCharIndex = nil
                macHoverCharPoint = nil
                setMacIBeam(false)
            } else if let loc = macHoverLocation {
                refreshMacHover(at: loc, force: true)
            }
        }
        .onChange(of: image != nil) { hasImg in
            if hasImg, let loc = macHoverLocation {
                refreshMacHover(at: loc, force: true)
            }
        }
        .gesture(
            LongPressGesture(minimumDuration: 0.35, maximumDistance: 12)
                .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
                .onChanged { value in
                    guard isInteractive, displayImage != nil, !isMacDirectDragging, !isDraggingHandle else { return }
                    switch value {
                    case .first(true):
                        break
                    case .second(true, let drag):
                        if !isMacLongPressSelecting {
                            isMacLongPressSelecting = true
                            isPdfSelecting = true
                            hasTriggeredWordForGesture = false
                            dragAnchorRange = nil
                            selectionCoalescer.reset()
                        }
                        let pageSize = currentPageLocalSize.width > 1 ? currentPageLocalSize : currentPageFrame.size
                        if let drag {
                            if !hasTriggeredWordForGesture {
                                hasTriggeredWordForGesture = true
                                let startPt = drag.startLocation
                                selectionCoalescer.submit { gen in
                                    await startWordSelection(at: startPt, pageSize: pageSize, generation: gen)
                                }
                            } else {
                                let curPt = drag.location
                                selectionCoalescer.submit { gen in
                                    await extendInitialDragSelection(to: curPt, pageSize: pageSize, generation: gen)
                                }
                            }
                        } else if !hasTriggeredWordForGesture, let hoverPt = macHoverLocation {
                            hasTriggeredWordForGesture = true
                            selectionCoalescer.submit { gen in
                                await startWordSelection(at: hoverPt, pageSize: pageSize, generation: gen)
                            }
                        }
                    default:
                        break
                    }
                }
                .onEnded { value in
                    guard isMacLongPressSelecting else { return }
                    isMacLongPressSelecting = false
                    if case .second(true, _) = value {
                        isPdfSelecting = false
                        hasTriggeredWordForGesture = false
                        dragAnchorRange = nil
                        lastSelectionEndUptime = ProcessInfo.processInfo.systemUptime
                    }
                }
        )
        .simultaneousGesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .local)
                .onChanged { drag in
                    guard isInteractive, displayImage != nil else { return }
                    if !isMacDirectDragging {
                        guard !macRejectedDirectDrag, !isPdfSelecting, !isDraggingHandle, !isMacLongPressSelecting else { return }
                        let isOption = NSEvent.modifierFlags.contains(.option)
                        let allowDirect = !isZoomed && macHoverCharIndex != nil
                        guard isOption || allowDirect else {
                            macRejectedDirectDrag = true
                            return
                        }
                        isMacDirectDragging = true
                        isPdfSelecting = true
                        hasTriggeredWordForGesture = true
                        dragAnchorRange = nil
                        selectionCoalescer.reset()
                        setMacIBeam(true)
                        let pageSize = currentPageLocalSize.width > 1 ? currentPageLocalSize : currentPageFrame.size
                        let startPt = drag.startLocation
                        let curPt = drag.location
                        let fallbackAnchor = macHoverCharIndex
                        let fallbackPt = macHoverCharPoint
                        selectionCoalescer.submit { gen in
                            await startDirectMacDragSelection(
                                startPt: startPt,
                                currentPt: curPt,
                                pageSize: pageSize,
                                fallbackAnchorChar: fallbackAnchor,
                                fallbackAnchorPoint: fallbackPt,
                                generation: gen
                            )
                        }
                    } else {
                        let pageSize = currentPageLocalSize.width > 1 ? currentPageLocalSize : currentPageFrame.size
                        let curPt = drag.location
                        selectionCoalescer.submit { gen in
                            await extendInitialDragSelection(to: curPt, pageSize: pageSize, generation: gen)
                        }
                    }
                }
                .onEnded { _ in
                    macRejectedDirectDrag = false
                    guard isMacDirectDragging else { return }
                    isMacDirectDragging = false
                    isPdfSelecting = false
                    hasTriggeredWordForGesture = false
                    dragAnchorRange = nil
                    lastSelectionEndUptime = ProcessInfo.processInfo.systemUptime
                    if macHoverLocation == nil || isZoomed {
                        setMacIBeam(false)
                    }
                }
        )
        #endif
        .coordinateSpace(name: "pdfPageLocal_\(pageIndex)")
        .frame(maxWidth: fitWidth ? .infinity : nil)
        .onChange(of: pageIndex) { newIdx in
            selectionCoalescer.reset()
            dragAnchorRange = nil
            hasTriggeredWordForGesture = false
            handleDragFixedChar = nil
            handleDragYOffset = 0
            isDraggingHandle = false
            isPdfSelecting = false
            #if os(macOS)
            hoverCoalescer.reset()
            macHoverCharIndex = nil
            macHoverCharPoint = nil
            isMacDirectDragging = false
            isMacLongPressSelecting = false
            macRejectedDirectDrag = false
            if let loc = macHoverLocation {
                refreshMacHover(at: loc, force: true)
            } else {
                setMacIBeam(false)
            }
            #endif
            if currentPageFrame.width > 1 {
                onPageFrameChanged(newIdx, currentPageFrame)
            }
        }
        .task(id: renderKey) {
            let pageKey = "\(bookId):\(pageIndex)"
            let themeKey = isDarkTheme ? "\(darkBgHex)|\(darkFgHex)" : "light"
            if let cached = PdfBitmapCache.shared.get(key: renderKey) {
                image = cached
                loadedPageKey = pageKey
                loadedThemeKey = themeKey
                showLoadingIndicator = false
                return
            }
            let isUpgradingSamePageAndTheme = (image != nil && loadedPageKey == pageKey && loadedThemeKey == themeKey)
            if !isUpgradingSamePageAndTheme && loadedPageKey != pageKey {
                image = nil
            }
            showLoadingIndicator = false
            let delayTask = Task {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if !Task.isCancelled && (image == nil || loadedThemeKey != themeKey) {
                    showLoadingIndicator = true
                }
            }
            if isUpgradingSamePageAndTheme {
                try? await Task.sleep(nanoseconds: 120_000_000)
                if Task.isCancelled {
                    delayTask.cancel()
                    return
                }
            }
            let rendered = await loadOrRenderPdfPage(
                bookId: bookId,
                pageIndex: pageIndex,
                widthPx: renderWidthPx,
                isDarkTheme: isDarkTheme,
                darkBgHex: darkBgHex,
                darkFgHex: darkFgHex
            )
            delayTask.cancel()
            if !Task.isCancelled, let rendered {
                image = rendered
                loadedPageKey = pageKey
                loadedThemeKey = themeKey
            }
            showLoadingIndicator = false
        }
        .task(id: "\(bookId):\(pageIndex):\(highlightQuery ?? "")") {
            let q = highlightQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !q.isEmpty else {
                searchSegments = []
                return
            }
            if let pageText = try? await ReaderEngineHolder.shared.engine().extractPdfPageText(bookId: bookId, pageIndex: UInt32(pageIndex)) {
                searchSegments = pageText.segments.filter { $0.text.localizedCaseInsensitiveContains(q) }
            }
        }
        .task(id: "\(bookId):\(pageIndex):\(pageNotesSignature)") {
            let currentNotes = pageNotes
            let ranges: [PdfCharRangeDto] = currentNotes.compactMap { note in
                guard let parsed = parseNoteCharRange(note.locator) else { return nil }
                return PdfCharRangeDto(startChar: UInt32(parsed.start), endChar: UInt32(parsed.end))
            }
            guard !ranges.isEmpty else {
                renderedHighlights = []
                onHighlightsLoaded(pageIndex, [])
                return
            }
            guard let engine = try? ReaderEngineHolder.shared.engine(),
                  let rectResults = try? await engine.pdfHighlightRects(
                      bookId: bookId,
                      pageIndex: UInt32(pageIndex),
                      ranges: ranges
                  ),
                  !Task.isCancelled
            else { return }
            let built: [PdfRenderedHighlight] = zip(currentNotes, rectResults).map { note, res in
                let rects = res.rects.map {
                    PdfNormRect(left: $0.left, top: $0.top, right: $0.right, bottom: $0.bottom)
                }
                return PdfRenderedHighlight(
                    noteId: note.noteId,
                    color: note.color,
                    style: note.style,
                    rects: rects
                )
            }
            renderedHighlights = built
            onHighlightsLoaded(pageIndex, built)
        }
    }
}

func cropPdfCGImage(from source: CGImage, crop: PdfCropInsets) -> CGImage {
    let c = crop.clamped()
    guard !c.isEmpty, source.width > 16, source.height > 16 else { return source }
    let w = Double(source.width)
    let h = Double(source.height)
    let x = max(0, min(source.width - 1, Int((c.left * w).rounded())))
    let y = max(0, min(source.height - 1, Int((c.top * h).rounded())))
    let cw = max(1, min(source.width - x, Int((c.visibleWidthFraction * w).rounded())))
    let ch = max(1, min(source.height - y, Int((c.visibleHeightFraction * h).rounded())))
    return source.cropping(to: CGRect(x: x, y: y, width: cw, height: ch)) ?? source
}

private func makePdfNightInvertLuts(bgHex: String, fgHex: String) -> (r: [UInt8], g: [UInt8], b: [UInt8]) {
    let bg = parseRgbHex(bgHex) ?? (Float(0x1D) / 255.0, Float(0x1F) / 255.0, Float(0x21) / 255.0)
    let fg = parseRgbHex(fgHex) ?? (Float(0xD4) / 255.0, Float(0xD7) / 255.0, Float(0xDC) / 255.0)
    let xform = buildPdfNightInvertTransform(
        bgR: bg.r, bgG: bg.g, bgB: bg.b,
        fgR: fg.r, fgG: fg.g, fgB: fg.b
    )
    var lutR = [UInt8](repeating: 0, count: 256)
    var lutG = [UInt8](repeating: 0, count: 256)
    var lutB = [UInt8](repeating: 0, count: 256)
    for v in 0..<256 {
        let f = Float(v) / 255.0
        let nr = min(1.0, max(0.0, xform.scaleR * f + xform.biasR))
        let ng = min(1.0, max(0.0, xform.scaleG * f + xform.biasG))
        let nb = min(1.0, max(0.0, xform.scaleB * f + xform.biasB))
        lutR[v] = UInt8((nr * 255.0).rounded())
        lutG[v] = UInt8((ng * 255.0).rounded())
        lutB[v] = UInt8((nb * 255.0).rounded())
    }
    return (lutR, lutG, lutB)
}

func applyPdfNightInvertRgbaInPlace(_ rgba: inout Data, bgHex: String, fgHex: String) {
    let luts = makePdfNightInvertLuts(bgHex: bgHex, fgHex: fgHex)
    let count = rgba.count
    rgba.withUnsafeMutableBytes { dstRaw in
        guard let dst = dstRaw.bindMemory(to: UInt8.self).baseAddress else { return }
        var i = 0
        while i + 3 < count {
            dst[i] = luts.r[Int(dst[i])]
            dst[i + 1] = luts.g[Int(dst[i + 1])]
            dst[i + 2] = luts.b[Int(dst[i + 2])]
            i += 4
        }
    }
}

func applyPdfNightInvertRgba(_ rgba: Data, bgHex: String, fgHex: String) -> Data {
    var copy = rgba
    applyPdfNightInvertRgbaInPlace(&copy, bgHex: bgHex, fgHex: fgHex)
    return copy
}

func applyPdfNightInvertCGImage(_ source: CGImage, bgHex: String, fgHex: String) -> CGImage? {
    let width = source.width
    let height = source.height
    guard width > 0, height > 0,
          source.bitsPerComponent == 8,
          source.bitsPerPixel == 32,
          source.bytesPerRow == width * 4,
          let cfData = source.dataProvider?.data
    else {
        return nil
    }
    let raw = cfData as Data
    guard raw.count >= width * height * 4 else { return nil }
    let inverted = applyPdfNightInvertRgba(raw, bgHex: bgHex, fgHex: fgHex)
    return makeCGImageFromRgba(width: width, height: height, rgba: inverted)
}

@discardableResult
private func loadOrRenderPdfPage(
    bookId: String,
    pageIndex: Int,
    widthPx: Int,
    isDarkTheme: Bool,
    darkBgHex: String,
    darkFgHex: String
) async -> CGImage? {
    let themeKey = isDarkTheme ? "\(darkBgHex)|\(darkFgHex)" : "light"
    let cacheKey = "\(bookId):\(pageIndex)@\(widthPx):\(themeKey)"
    if let cached = PdfBitmapCache.shared.get(key: cacheKey) {
        return cached
    }
    guard var dto = try? await ReaderEngineHolder.shared.engine().renderPdfPage(
        bookId: bookId,
        pageIndex: UInt32(pageIndex),
        targetWidthPx: UInt32(widthPx)
    ) else { return nil }
    let width = Int(dto.width)
    let height = Int(dto.height)
    if isDarkTheme {
        applyPdfNightInvertRgbaInPlace(&dto.rgbaBytes, bgHex: darkBgHex, fgHex: darkFgHex)
    }
    guard let img = makeCGImageFromRgba(width: width, height: height, rgba: dto.rgbaBytes) else {
        return nil
    }
    PdfBitmapCache.shared.put(key: cacheKey, image: img)
    return img
}

#if os(iOS)
struct IosHandleAvoidSegment: Equatable {
    let x: CGFloat
    let topY: CGFloat
    let bottomY: CGFloat
}

func isPointNearIosHandle(
    point: CGPoint,
    boundsSize: CGSize,
    segments: [IosHandleAvoidSegment],
    tolerance: CGFloat = 32
) -> Bool {
    guard boundsSize.width > 1, boundsSize.height > 1 else { return false }
    for seg in segments {
        let hx = seg.x * boundsSize.width
        let topY = seg.topY * boundsSize.height
        let botY = seg.bottomY * boundsSize.height
        if abs(point.x - hx) <= tolerance && point.y >= topY - tolerance && point.y <= botY + tolerance {
            return true
        }
    }
    return false
}

private struct IosPdfLongPressBridge: UIViewRepresentable {
    var isEnabled: Bool
    var avoidNormalizedSegments: [IosHandleAvoidSegment]
    var onBegan: (CGPoint, CGSize) -> Void
    var onChanged: (CGPoint, CGSize) -> Void
    var onEnded: () -> Void

    func makeUIView(context: Context) -> IosPdfLongPressView {
        let view = IosPdfLongPressView()
        updateState(on: view)
        return view
    }

    func updateUIView(_ uiView: IosPdfLongPressView, context: Context) {
        updateState(on: uiView)
    }

    static func dismantleUIView(_ uiView: IosPdfLongPressView, coordinator: ()) {
        uiView.detachRecognizer()
    }

    private func updateState(on view: IosPdfLongPressView) {
        view.isGestureEnabled = isEnabled
        view.avoidNormalizedSegments = avoidNormalizedSegments
        view.onBegan = onBegan
        view.onChanged = onChanged
        view.onEnded = onEnded
        view.ensureAttachedIfNeeded()
    }
}

private final class IosPdfLongPressView: UIView {
    private final class RecognizerDelegate: NSObject, UIGestureRecognizerDelegate {
        weak var owner: IosPdfLongPressView?

        init(owner: IosPdfLongPressView) {
            self.owner = owner
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let owner, gestureRecognizer === owner.longPressRecognizer else { return true }
            guard owner.isGestureEnabled, owner.window != nil, !owner.isHidden,
                  owner.bounds.width > 1, owner.bounds.height > 1
            else {
                return false
            }
            let loc = touch.location(in: owner)
            guard owner.bounds.contains(loc) else { return false }
            return !isPointNearIosHandle(point: loc, boundsSize: owner.bounds.size, segments: owner.avoidNormalizedSegments)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let owner, gestureRecognizer === owner.longPressRecognizer else { return true }
            guard owner.isGestureEnabled, owner.window != nil, !owner.isHidden,
                  gestureRecognizer.numberOfTouches <= 1,
                  owner.bounds.width > 1, owner.bounds.height > 1
            else {
                return false
            }
            let loc = gestureRecognizer.location(in: owner)
            guard owner.bounds.contains(loc) else { return false }
            return !isPointNearIosHandle(point: loc, boundsSize: owner.bounds.size, segments: owner.avoidNormalizedSegments)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            !(otherGestureRecognizer is UILongPressGestureRecognizer)
        }
    }

    var isGestureEnabled: Bool = true
    var avoidNormalizedSegments: [IosHandleAvoidSegment] = []
    var onBegan: ((CGPoint, CGSize) -> Void)?
    var onChanged: ((CGPoint, CGSize) -> Void)?
    var onEnded: (() -> Void)?

    private weak var attachedHostView: UIView?
    private var didBeginSelection = false
    private lazy var recognizerDelegate = RecognizerDelegate(owner: self)
    private lazy var longPressRecognizer: UILongPressGestureRecognizer = {
        let gr = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        gr.minimumPressDuration = 0.35
        gr.allowableMovement = 12
        gr.cancelsTouchesInView = true
        gr.delaysTouchesBegan = false
        gr.delaysTouchesEnded = false
        gr.delegate = recognizerDelegate
        return gr
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        detachRecognizer()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            detachRecognizer()
        } else {
            attachRecognizerIfNeeded()
        }
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        if window != nil {
            attachRecognizerIfNeeded()
        }
    }

    func ensureAttachedIfNeeded() {
        if window != nil {
            attachRecognizerIfNeeded()
        }
    }

    private func findBestHostView() -> UIView? {
        // Skip superview (SwiftUI's UIViewRepresentable wrapper) because .allowsHitTesting(false)
        // excludes it from hit-testing even though its isUserInteractionEnabled remains true.
        var cur = superview?.superview
        var fallbackHost: UIView? = nil
        while let v = cur {
            if let sv = v as? UIScrollView, sv.isUserInteractionEnabled {
                return sv
            }
            if fallbackHost == nil && v.isUserInteractionEnabled && !(v.gestureRecognizers ?? []).isEmpty {
                fallbackHost = v
            }
            cur = v.superview
        }
        return fallbackHost ?? window
    }

    private func attachRecognizerIfNeeded() {
        guard let host = findBestHostView() else {
            detachRecognizer()
            return
        }
        if attachedHostView === host {
            return
        }
        detachRecognizer()
        host.addGestureRecognizer(longPressRecognizer)
        attachedHostView = host
    }

    func detachRecognizer() {
        if let host = attachedHostView {
            host.removeGestureRecognizer(longPressRecognizer)
            attachedHostView = nil
        }
    }

    @objc private func handleLongPress(_ gr: UILongPressGestureRecognizer) {
        let pt = gr.location(in: self)
        let sz = bounds.size
        switch gr.state {
        case .began:
            didBeginSelection = true
            if let sv = attachedHostView as? UIScrollView {
                let pan = sv.panGestureRecognizer
                if pan.isEnabled {
                    pan.isEnabled = false
                    pan.isEnabled = true
                }
            }
            onBegan?(pt, sz)
        case .changed:
            guard didBeginSelection else { return }
            onChanged?(pt, sz)
        case .ended, .cancelled, .failed:
            guard didBeginSelection else { return }
            didBeginSelection = false
            onEnded?()
        default:
            break
        }
    }
}

private struct IosTabViewScrollLockBridge: UIViewRepresentable {
    var isActive: Bool
    var isLocked: Bool

    func makeUIView(context: Context) -> IosTabViewScrollLockView {
        let view = IosTabViewScrollLockView()
        view.update(isActive: isActive, isLocked: isLocked)
        return view
    }

    func updateUIView(_ uiView: IosTabViewScrollLockView, context: Context) {
        uiView.update(isActive: isActive, isLocked: isLocked)
    }

    static func dismantleUIView(_ uiView: IosTabViewScrollLockView, coordinator: ()) {
        uiView.restoreIfNeeded()
    }
}

private final class IosTabViewScrollLockView: UIView {
    private var isActivePage = false
    private var shouldLockScroll = false
    private weak var lockedScrollView: UIScrollView?
    private var didDisableScroll = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        restoreIfNeeded()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            restoreIfNeeded()
        } else {
            applyLockState()
        }
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        if window != nil {
            applyLockState()
        }
    }

    func update(isActive: Bool, isLocked: Bool) {
        isActivePage = isActive
        shouldLockScroll = isLocked
        applyLockState()
    }

    func restoreIfNeeded() {
        if didDisableScroll {
            lockedScrollView?.isScrollEnabled = true
            didDisableScroll = false
            lockedScrollView = nil
        }
    }

    private func findParentScrollView() -> UIScrollView? {
        var cur = superview
        while let v = cur {
            if let sv = v as? UIScrollView {
                return sv
            }
            cur = v.superview
        }
        return nil
    }

    private func applyLockState() {
        if isActivePage && shouldLockScroll {
            if let sv = lockedScrollView ?? findParentScrollView() {
                if sv.isScrollEnabled {
                    sv.isScrollEnabled = false
                    lockedScrollView = sv
                    didDisableScroll = true
                }
            }
        } else {
            restoreIfNeeded()
        }
    }
}
#endif

#if os(macOS)
private struct MacPdfScrollWheelMonitorView: NSViewRepresentable {
    var isZoomed: Bool
    var hasActiveSelection: Bool = false
    var onRightClick: ((_ normX: Float, _ normY: Float) -> Void)? = nil
    var onZoomedPanStep: (_ dx: CGFloat, _ dy: CGFloat) -> CGFloat
    var onHorizontalDragChanged: (_ accumX: CGFloat, _ velocityX: CGFloat) -> Void
    var onHorizontalDragEnded: (_ accumX: CGFloat, _ velocityX: CGFloat, _ durationMs: Double, _ cancelled: Bool) -> Void

    func makeNSView(context: Context) -> MacPdfScrollWheelNSView {
        let view = MacPdfScrollWheelNSView()
        updateCallbacks(on: view)
        return view
    }

    func updateNSView(_ nsView: MacPdfScrollWheelNSView, context: Context) {
        updateCallbacks(on: nsView)
    }

    private func updateCallbacks(on view: MacPdfScrollWheelNSView) {
        view.isZoomed = isZoomed
        view.hasActiveSelection = hasActiveSelection
        view.onRightClick = onRightClick
        view.onZoomedPanStep = onZoomedPanStep
        view.onHorizontalDragChanged = onHorizontalDragChanged
        view.onHorizontalDragEnded = onHorizontalDragEnded
    }
}

private final class MacPdfScrollWheelNSView: NSView {
    private enum GestureAxis {
        case undecided
        case horizontal
        case vertical
    }

    var isZoomed: Bool = false
    var hasActiveSelection: Bool = false
    var onRightClick: ((_ normX: Float, _ normY: Float) -> Void)?
    var onZoomedPanStep: ((_ dx: CGFloat, _ dy: CGFloat) -> CGFloat)?
    var onHorizontalDragChanged: ((_ accumX: CGFloat, _ velocityX: CGFloat) -> Void)?
    var onHorizontalDragEnded: ((_ accumX: CGFloat, _ velocityX: CGFloat, _ durationMs: Double, _ cancelled: Bool) -> Void)?

    private var monitor: Any?
    private var rightClickMonitor: Any?
    private var gestureAxis: GestureAxis = .undecided
    private var accumX: CGFloat = 0
    private var accumY: CGFloat = 0
    private var velocityX: CGFloat = 0
    private var lastDeltaTime: TimeInterval = 0
    private var dragStartTime: TimeInterval = 0
    private var verticalCommitted = false
    private var hasActiveGesture = false
    private var zoomedOverscrollX: CGFloat = 0
    private var zoomedTurnActive = false
    private var zoomedTurnSuppressMomentum = false

    deinit {
        removeMonitor()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitorIfNeeded()
        } else {
            removeMonitor()
        }
    }

    private func installMonitorIfNeeded() {
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                return self.handleScrollWheel(event)
            }
        }
        if rightClickMonitor == nil {
            rightClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
                guard let self else { return event }
                return self.handleRightClick(event)
            }
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if let rightClickMonitor {
            NSEvent.removeMonitor(rightClickMonitor)
            self.rightClickMonitor = nil
        }
    }

    private func handleRightClick(_ event: NSEvent) -> NSEvent? {
        let isContextClick = event.type == .rightMouseDown
            || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        guard isContextClick,
              hasActiveSelection,
              let window = self.window,
              event.window === window,
              window.attachedSheet == nil,
              !self.isHiddenOrHasHiddenAncestor
        else {
            return event
        }
        let localPt = convert(event.locationInWindow, from: nil)
        guard bounds.contains(localPt) else {
            return event
        }
        let w = max(1.0, bounds.width)
        let h = max(1.0, bounds.height)
        let nx = Float(min(1.0, max(0.0, localPt.x / w)))
        let rawY = isFlipped ? localPt.y : (h - localPt.y)
        let ny = Float(min(1.0, max(0.0, rawY / h)))
        onRightClick?(nx, ny)
        return nil
    }

    private func handleScrollWheel(_ event: NSEvent) -> NSEvent? {
        guard let window = self.window,
              event.window === window,
              window.attachedSheet == nil,
              !self.isHiddenOrHasHiddenAncestor
        else {
            return event
        }

        let localPt = convert(event.locationInWindow, from: nil)
        guard bounds.contains(localPt) else {
            return event
        }

        if isZoomed {
            guard event.hasPreciseScrollingDeltas && (!event.phase.isEmpty || !event.momentumPhase.isEmpty) else {
                let dx = event.scrollingDeltaX * 10.0
                let dy = event.scrollingDeltaY * 10.0
                if dx != 0 || dy != 0 {
                    _ = onZoomedPanStep?(dx, dy)
                }
                return nil
            }

            if !event.momentumPhase.isEmpty {
                if !zoomedTurnSuppressMomentum {
                    let dx = event.scrollingDeltaX
                    let dy = event.scrollingDeltaY
                    if dx != 0 || dy != 0 {
                        _ = onZoomedPanStep?(dx, dy)
                    }
                }
                if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                    zoomedTurnSuppressMomentum = false
                }
                return nil
            }

            if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
                accumX = 0
                accumY = 0
                velocityX = 0
                zoomedOverscrollX = 0
                zoomedTurnActive = false
                zoomedTurnSuppressMomentum = false
                hasActiveGesture = true
                lastDeltaTime = event.timestamp
                dragStartTime = event.timestamp
            }

            let isEnded = event.phase.contains(.ended) || event.phase.contains(.cancelled)
            if !isEnded && (event.phase.contains(.changed) || event.phase.contains(.began)) {
                if !hasActiveGesture {
                    hasActiveGesture = true
                    lastDeltaTime = event.timestamp
                    dragStartTime = event.timestamp
                }
                let dx = event.scrollingDeltaX
                let dy = event.scrollingDeltaY
                if dx != 0 || dy != 0 {
                    accumX += dx
                    accumY += dy
                    let dt = event.timestamp - lastDeltaTime
                    if dt > 0.002 && dt < 0.12 {
                        velocityX = dx / CGFloat(dt * 1000.0)
                    }
                    lastDeltaTime = event.timestamp

                    if !zoomedTurnActive {
                        let overflowX = onZoomedPanStep?(dx, dy) ?? 0
                        if overflowX != 0 {
                            zoomedOverscrollX += overflowX
                            if abs(zoomedOverscrollX) >= 8 && abs(accumX) >= abs(accumY) * 0.9 {
                                zoomedTurnActive = true
                                zoomedTurnSuppressMomentum = true
                            }
                        } else {
                            zoomedOverscrollX = 0
                        }
                    } else {
                        zoomedOverscrollX += dx
                    }

                    if zoomedTurnActive {
                        onHorizontalDragChanged?(zoomedOverscrollX, velocityX)
                    }
                }
                return nil
            }

            if isEnded {
                if zoomedTurnActive {
                    let durationMs = max(1.0, (event.timestamp - dragStartTime) * 1000.0)
                    onHorizontalDragEnded?(zoomedOverscrollX, velocityX, durationMs, event.phase.contains(.cancelled))
                }
                accumX = 0
                accumY = 0
                velocityX = 0
                zoomedOverscrollX = 0
                zoomedTurnActive = false
                hasActiveGesture = false
                return nil
            }

            return nil
        }

        guard event.hasPreciseScrollingDeltas && (!event.phase.isEmpty || !event.momentumPhase.isEmpty) else {
            return event
        }

        // Ignore OS momentum tail so a single swipe turns at most one page.
        if !event.momentumPhase.isEmpty {
            return nil
        }

        if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
            gestureAxis = .undecided
            accumX = 0
            accumY = 0
            velocityX = 0
            verticalCommitted = false
            hasActiveGesture = true
            lastDeltaTime = event.timestamp
            dragStartTime = event.timestamp
        }

        let isEnded = event.phase.contains(.ended) || event.phase.contains(.cancelled)
        if !isEnded && (event.phase.contains(.changed) || event.phase.contains(.began)) {
            if !hasActiveGesture {
                hasActiveGesture = true
                lastDeltaTime = event.timestamp
                dragStartTime = event.timestamp
            }
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            if dx != 0 || dy != 0 {
                accumX += dx
                accumY += dy
                let dt = event.timestamp - lastDeltaTime
                if dt > 0.002 && dt < 0.12 {
                    velocityX = dx / CGFloat(dt * 1000.0)
                }
                lastDeltaTime = event.timestamp

                if gestureAxis == .undecided && (abs(accumX) >= 6 || abs(accumY) >= 6) {
                    gestureAxis = abs(accumX) >= abs(accumY) * 0.9 ? .horizontal : .vertical
                }

                if gestureAxis == .horizontal {
                    onHorizontalDragChanged?(accumX, velocityX)
                    return nil
                }
            }
        }

        if isEnded {
            let wasHorizontal = gestureAxis == .horizontal
            if wasHorizontal {
                let durationMs = max(1.0, (event.timestamp - dragStartTime) * 1000.0)
                onHorizontalDragEnded?(accumX, velocityX, durationMs, event.phase.contains(.cancelled))
            }
            gestureAxis = .undecided
            accumX = 0
            accumY = 0
            velocityX = 0
            verticalCommitted = false
            hasActiveGesture = false
            if wasHorizontal {
                return nil
            }
        }

        return event
    }
}
#endif

struct PdfCropEditorSheet: View {
    let bookId: String
    let pageIndex: Int
    let isDarkTheme: Bool
    let darkBgHex: String
    let darkFgHex: String
    let initialCrop: PdfCropInsets
    var onApply: (PdfCropInsets) -> Void
    var onDismiss: () -> Void

    private enum CropHandle {
        case top, bottom, left, right
        case topLeft, topRight, bottomLeft, bottomRight
    }

    @State private var draftCrop: PdfCropInsets
    @State private var dragStartCrop: PdfCropInsets? = nil
    @State private var previewImage: CGImage? = nil

    init(
        bookId: String,
        pageIndex: Int,
        isDarkTheme: Bool,
        darkBgHex: String,
        darkFgHex: String,
        initialCrop: PdfCropInsets,
        onApply: @escaping (PdfCropInsets) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.bookId = bookId
        self.pageIndex = pageIndex
        self.isDarkTheme = isDarkTheme
        self.darkBgHex = darkBgHex
        self.darkFgHex = darkFgHex
        self.initialCrop = initialCrop
        self.onApply = onApply
        self.onDismiss = onDismiss
        self._draftCrop = State(initialValue: initialCrop.clamped())
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.string("reader_pdf_crop_title"))
                        .font(.headline)
                    Text(L10n.string("reader_pdf_crop_mode_paginated"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.string("reader_pdf_crop_reset")) {
                    withAnimation(.easeOut(duration: 0.14)) {
                        draftCrop = .zero
                    }
                }
                .disabled(draftCrop.isEmpty)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()

            GeometryReader { outer in
                let maxW = max(120, outer.size.width - 40)
                let maxH = max(120, outer.size.height - 32)
                let imgAspect: CGFloat = {
                    if let previewImage, previewImage.height > 0 {
                        return CGFloat(previewImage.width) / CGFloat(previewImage.height)
                    }
                    return 0.72
                }()
                let fitW = min(maxW, maxH * imgAspect)
                let fitH = fitW / max(0.1, imgAspect)

                ZStack {
                    Color(hex: darkBgHex).opacity(0.35)

                    ZStack {
                        if let previewImage {
                            Image(decorative: previewImage, scale: 1.0)
                                .interpolation(.high)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                        } else {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.secondary.opacity(0.12))
                                .overlay(ProgressView())
                        }

                        cropOverlay(width: fitW, height: fitH)
                    }
                    .frame(width: fitW, height: fitH)
                    .shadow(color: Color.black.opacity(0.22), radius: 8, y: 2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()

            HStack(spacing: 12) {
                Text(
                    L10n.format(
                        "reader_pdf_crop_summary_fmt",
                        Int((draftCrop.top * 100).rounded()),
                        Int((draftCrop.bottom * 100).rounded()),
                        Int((draftCrop.left * 100).rounded()),
                        Int((draftCrop.right * 100).rounded())
                    )
                )
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

                Spacer()

                Button(L10n.string("action_cancel")) {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(L10n.string("reader_pdf_crop_apply")) {
                    onApply(draftCrop.clamped())
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        #if os(macOS)
        .frame(width: 620, height: 680)
        #endif
        .task(id: "\(bookId):\(pageIndex):\(isDarkTheme):\(darkBgHex):\(darkFgHex)") {
            previewImage = await loadOrRenderPdfPage(
                bookId: bookId,
                pageIndex: pageIndex,
                widthPx: 1600,
                isDarkTheme: isDarkTheme,
                darkBgHex: darkBgHex,
                darkFgHex: darkFgHex
            )
        }
    }

    @ViewBuilder
    private func cropOverlay(width: CGFloat, height: CGFloat) -> some View {
        let leftX = CGFloat(draftCrop.left) * width
        let rightX = CGFloat(1.0 - draftCrop.right) * width
        let topY = CGFloat(draftCrop.top) * height
        let bottomY = CGFloat(1.0 - draftCrop.bottom) * height
        let cropW = max(1, rightX - leftX)
        let cropH = max(1, bottomY - topY)

        ZStack(alignment: .topLeading) {
            // Dimmed bands outside the crop rectangle
            Rectangle()
                .fill(Color.black.opacity(0.48))
                .frame(width: width, height: max(0, topY))
            Rectangle()
                .fill(Color.black.opacity(0.48))
                .frame(width: width, height: max(0, height - bottomY))
                .offset(y: bottomY)
            Rectangle()
                .fill(Color.black.opacity(0.48))
                .frame(width: max(0, leftX), height: cropH)
                .offset(y: topY)
            Rectangle()
                .fill(Color.black.opacity(0.48))
                .frame(width: max(0, width - rightX), height: cropH)
                .offset(x: rightX, y: topY)

            // Active crop border
            Rectangle()
                .stroke(Color.accentColor, lineWidth: 2)
                .frame(width: cropW, height: cropH)
                .offset(x: leftX, y: topY)
                .allowsHitTesting(false)

            // Edge midpoint handles
            edgeHandle(width: 34, height: 6)
                .position(x: leftX + cropW / 2, y: topY)
                .gesture(handleDrag(.top, width: width, height: height))

            edgeHandle(width: 34, height: 6)
                .position(x: leftX + cropW / 2, y: bottomY)
                .gesture(handleDrag(.bottom, width: width, height: height))

            edgeHandle(width: 6, height: 34)
                .position(x: leftX, y: topY + cropH / 2)
                .gesture(handleDrag(.left, width: width, height: height))

            edgeHandle(width: 6, height: 34)
                .position(x: rightX, y: topY + cropH / 2)
                .gesture(handleDrag(.right, width: width, height: height))

            // Corner handles
            cornerHandle()
                .position(x: leftX, y: topY)
                .gesture(handleDrag(.topLeft, width: width, height: height))

            cornerHandle()
                .position(x: rightX, y: topY)
                .gesture(handleDrag(.topRight, width: width, height: height))

            cornerHandle()
                .position(x: leftX, y: bottomY)
                .gesture(handleDrag(.bottomLeft, width: width, height: height))

            cornerHandle()
                .position(x: rightX, y: bottomY)
                .gesture(handleDrag(.bottomRight, width: width, height: height))
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }

    @ViewBuilder
    private func edgeHandle(width: CGFloat, height: CGFloat) -> some View {
        Capsule()
            .fill(Color.white)
            .overlay(Capsule().stroke(Color.accentColor, lineWidth: 1.5))
            .frame(width: width, height: height)
            .padding(10)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private func cornerHandle() -> some View {
        Circle()
            .fill(Color.white)
            .overlay(Circle().stroke(Color.accentColor, lineWidth: 2))
            .frame(width: 14, height: 14)
            .padding(8)
            .contentShape(Rectangle())
    }

    private func handleDrag(_ handle: CropHandle, width: CGFloat, height: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { val in
                if dragStartCrop == nil {
                    dragStartCrop = draftCrop
                }
                let start = dragStartCrop ?? draftCrop
                let dx = Double(val.translation.width / max(1, width))
                let dy = Double(val.translation.height / max(1, height))
                let minVis = PdfCropInsets.minVisibleFraction
                var next = start
                switch handle {
                case .top:
                    next.top = min(1.0 - minVis - start.bottom, max(0.0, start.top + dy))
                case .bottom:
                    next.bottom = min(1.0 - minVis - start.top, max(0.0, start.bottom - dy))
                case .left:
                    next.left = min(1.0 - minVis - start.right, max(0.0, start.left + dx))
                case .right:
                    next.right = min(1.0 - minVis - start.left, max(0.0, start.right - dx))
                case .topLeft:
                    next.top = min(1.0 - minVis - start.bottom, max(0.0, start.top + dy))
                    next.left = min(1.0 - minVis - start.right, max(0.0, start.left + dx))
                case .topRight:
                    next.top = min(1.0 - minVis - start.bottom, max(0.0, start.top + dy))
                    next.right = min(1.0 - minVis - start.left, max(0.0, start.right - dx))
                case .bottomLeft:
                    next.bottom = min(1.0 - minVis - start.top, max(0.0, start.bottom - dy))
                    next.left = min(1.0 - minVis - start.right, max(0.0, start.left + dx))
                case .bottomRight:
                    next.bottom = min(1.0 - minVis - start.top, max(0.0, start.bottom - dy))
                    next.right = min(1.0 - minVis - start.left, max(0.0, start.right - dx))
                }
                draftCrop = next.clamped()
            }
            .onEnded { _ in
                dragStartCrop = nil
            }
    }
}

private func encodePdfVocabTapPayload(mark: PdfVocabMarkDto, pageIndex: Int) -> String {
    let payload: [String: Any] = [
        "lemma": mark.lemma,
        "sectionIndex": pageIndex,
        "startChar": Int(mark.startChar),
        "endChar": Int(mark.endChar),
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: payload),
          let json = String(data: data, encoding: .utf8)
    else {
        return mark.lemma
    }
    return json
}
