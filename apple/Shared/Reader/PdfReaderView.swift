import SwiftUI
#if os(macOS)
import AppKit
#endif

final class PdfBitmapCache {
    static let shared = PdfBitmapCache()
    private let cache = NSCache<NSString, CGImage>()

    private init() {
        cache.countLimit = 18
    }

    func get(key: String) -> CGImage? {
        cache.object(forKey: key as NSString)
    }

    func put(key: String, image: CGImage) {
        cache.setObject(image, forKey: key as NSString)
    }
}

struct PdfReaderView: View {
    let bookId: String
    let pageCount: Int
    let currentPage: Int
    let twoPageSpread: Bool
    let keepCoverSingle: Bool
    let isScrolled: Bool
    let fitWidth: Bool
    let isDarkTheme: Bool
    let darkBgHex: String
    let darkFgHex: String
    let highlightQuery: String?
    var cropInsets: PdfCropInsets = .zero

    var onPageSelected: (Int) -> Void
    var onNextPage: () -> Void
    var onPrevPage: () -> Void
    var onTap: (_ normX: Float, _ normY: Float) -> Void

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

    private var darkPaletteKey: String {
        isDarkTheme ? "\(darkBgHex)|\(darkFgHex)" : "light"
    }

    var body: some View {
        let backdropColor = Color(hex: darkBgHex)

        GeometryReader { geo in
            let safeW = max(320, Int(geo.size.width.rounded()))
            let perPageW = (twoPageSpread && !isScrolled) ? max(320, safeW / 2) : safeW
            let cropBoost = 1.0 / max(0.35, cropInsets.visibleWidthFraction)
            let renderBucket = min(2800, max(720, Int((Double(perPageW) * cropBoost).rounded())))

            ZStack {
                backdropColor.ignoresSafeArea()

                if pageCount <= 0 {
                    Text(L10n.string("reader_pdf_no_pages"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if isScrolled {
                    let containerW = max(1, geo.size.width)
                    let containerH = max(1, geo.size.height)
                    let shrunkWidth: CGFloat? = zoomScale < 1.0 ? max(160, (containerW - 16) * zoomScale) : nil
                    let visualScale: CGFloat = zoomScale < 1.0 ? 1.0 : zoomScale
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 10) {
                                ForEach(0..<pageCount, id: \.self) { idx in
                                    PdfSinglePageView(
                                        bookId: bookId,
                                        pageIndex: idx,
                                        renderWidthPx: renderBucket,
                                        fitWidth: fitWidth,
                                        isDarkTheme: isDarkTheme,
                                        darkBgHex: darkBgHex,
                                        darkFgHex: darkFgHex,
                                        highlightQuery: highlightQuery,
                                        cropInsets: cropInsets
                                    )
                                    .frame(width: shrunkWidth)
                                    .id(idx)
                                    .onAppear {
                                        guard hasCompletedInitialScroll else { return }
                                        lastScrollReportedPage = idx
                                        onPageSelected(idx)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 8)
                        }
                        .onChange(of: currentPage) { target in
                            guard target != lastScrollReportedPage else { return }
                            lastScrollReportedPage = target
                            withAnimation(.easeInOut(duration: 0.2)) {
                                proxy.scrollTo(target, anchor: .top)
                            }
                        }
                        .onAppear {
                            hasCompletedInitialScroll = false
                            lastScrollReportedPage = currentPage
                            proxy.scrollTo(currentPage, anchor: .top)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                hasCompletedInitialScroll = true
                            }
                        }
                    }
                    .scaleEffect(visualScale)
                    .offset(x: zoomScale > 1.05 ? macPanOffset.width : 0, y: 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .contentShape(Rectangle())
                    .overlay(
                        pdfViewportEdgeFadeOverlay(backdropColor: backdropColor, showHorizontal: zoomScale > 1.05)
                    )
                    #if os(macOS)
                    .background(
                        MacPdfScrollWheelMonitorView(
                            isZoomed: zoomScale > 1.05,
                            isContinuousScroll: true,
                            onZoomedPanStep: { dx, _ in
                                let res = computeZoomedPanAndOverscroll(
                                    currentOffset: macPanOffset,
                                    delta: CGSize(width: dx, height: 0),
                                    width: containerW,
                                    height: containerH,
                                    scale: zoomScale
                                )
                                macPanOffset = CGSize(width: res.offset.width, height: 0)
                                return res.overflowX
                            },
                            onHorizontalDragChanged: { _, _ in },
                            onHorizontalDragEnded: { _, _, _, _ in },
                            onVerticalPageTurn: { _ in }
                        )
                    )
                    #endif
                    .gesture(
                        MagnificationGesture()
                            .onChanged { val in
                                if !macIsPinching {
                                    macIsPinching = true
                                    macPinchBaseZoom = zoomScale
                                }
                                let nextScale = min(4.0, max(0.45, macPinchBaseZoom * val))
                                zoomScale = nextScale
                                if nextScale <= 1.05 {
                                    macPanOffset = .zero
                                } else {
                                    let clamped = computeZoomedPanAndOverscroll(
                                        currentOffset: macPanOffset,
                                        delta: .zero,
                                        width: containerW,
                                        height: containerH,
                                        scale: nextScale
                                    ).offset
                                    macPanOffset = CGSize(width: clamped.width, height: 0)
                                }
                            }
                            .onEnded { _ in
                                macIsPinching = false
                                if zoomScale >= 0.95 && zoomScale <= 1.05 {
                                    withAnimation(.easeOut(duration: 0.16)) {
                                        zoomScale = 1.0
                                        macPanOffset = .zero
                                    }
                                }
                            }
                    )
                    .simultaneousGesture(
                        SpatialTapGesture(count: 2).onEnded { _ in
                            withAnimation(.easeInOut(duration: 0.18)) {
                                if zoomScale < 0.95 || zoomScale > 1.2 {
                                    zoomScale = 1.0
                                    macPanOffset = .zero
                                } else {
                                    zoomScale = 2.0
                                }
                            }
                        }
                    )
                    .simultaneousGesture(
                        SpatialTapGesture(count: 1).onEnded { value in
                            let nx = Float(value.location.x / max(1, geo.size.width))
                            let ny = Float(value.location.y / max(1, geo.size.height))
                            onTap(zoomScale <= 1.05 ? nx : 0.5, ny)
                        }
                    )
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 8)
                            .onChanged { val in
                                guard zoomScale > 1.05 else { return }
                                let base = macPanDragStart ?? macPanOffset
                                if macPanDragStart == nil {
                                    macPanDragStart = base
                                }
                                let res = computeZoomedPanAndOverscroll(
                                    currentOffset: base,
                                    delta: CGSize(width: val.translation.width, height: 0),
                                    width: containerW,
                                    height: containerH,
                                    scale: zoomScale
                                )
                                macPanOffset = CGSize(width: res.offset.width, height: 0)
                            }
                            .onEnded { _ in
                                macPanDragStart = nil
                            }
                    )
                } else {
                    let spreads = buildPdfSpreads(pageCount: pageCount, twoPage: twoPageSpread, keepCoverSingle: keepCoverSingle)
                    let spreadIdx = spreads.firstIndex { $0.leftPage == currentPage || $0.rightPage == currentPage } ?? 0

                    #if os(iOS)
                    TabView(selection: $selectedSpreadIdx) {
                        ForEach(Array(spreads.enumerated()), id: \.offset) { idx, sp in
                            pdfSpreadContent(spread: sp, renderBucket: renderBucket)
                                .scaleEffect(idx == selectedSpreadIdx ? zoomScale : 1.0)
                                .padding(.horizontal, 6)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                                .gesture(
                                    MagnificationGesture()
                                        .onChanged { val in
                                            zoomScale = min(4.0, max(1.0, val))
                                        }
                                )
                                .simultaneousGesture(
                                    SpatialTapGesture(count: 2).onEnded { _ in
                                        withAnimation(.easeInOut(duration: 0.18)) {
                                            zoomScale = zoomScale > 1.2 ? 1.0 : 2.0
                                        }
                                    }
                                )
                                .simultaneousGesture(
                                    SpatialTapGesture(count: 1).onEnded { value in
                                        let nx = Float(value.location.x / max(1, geo.size.width))
                                        let ny = Float(value.location.y / max(1, geo.size.height))
                                        onTap(zoomScale <= 1.05 ? nx : 0.5, ny)
                                    }
                                )
                                .tag(idx)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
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
                        zoomScale = 1.0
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
                                    widthPx: renderBucket,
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
                            pdfSpreadContent(spread: spreads[outIdx], renderBucket: renderBucket)
                                .id(outIdx)
                                .padding(.horizontal, 6)
                                .offset(x: macDragOffset - CGFloat(outgoingDirection) * containerW)
                        }

                        if let adjIdx = adjacentIdx, adjIdx != outgoingSpreadIdx {
                            let adjBaseX: CGFloat = macDragOffset < 0 ? containerW : -containerW
                            pdfSpreadContent(spread: spreads[adjIdx], renderBucket: renderBucket)
                                .id(adjIdx)
                                .padding(.horizontal, 6)
                                .offset(x: macDragOffset + adjBaseX)
                        }

                        pdfSpreadContent(spread: activeSpread, renderBucket: renderBucket)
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
                            },
                            onVerticalPageTurn: { dir in
                                if dir > 0 {
                                    onNextPage()
                                } else {
                                    onPrevPage()
                                }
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
                        SpatialTapGesture(count: 2).onEnded { _ in
                            withAnimation(.easeInOut(duration: 0.18)) {
                                if zoomScale > 1.2 {
                                    zoomScale = 1.0
                                    macPanOffset = .zero
                                } else {
                                    zoomScale = 2.0
                                }
                            }
                        }
                    )
                    .simultaneousGesture(
                        SpatialTapGesture(count: 1).onEnded { value in
                            let nx = Float(value.location.x / max(1, geo.size.width))
                            let ny = Float(value.location.y / max(1, geo.size.height))
                            onTap(zoomScale <= 1.05 ? nx : 0.5, ny)
                        }
                    )
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 8)
                            .onChanged { val in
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
                    .task(id: "\(curIdx)|\(darkPaletteKey)") {
                        zoomScale = 1.0
                        macPanOffset = .zero
                        macPanDragStart = nil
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
                                    widthPx: renderBucket,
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
        }
    }

    @ViewBuilder
    private func pdfSpreadContent(spread: PdfSpread, renderBucket: Int) -> some View {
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
                cropInsets: cropInsets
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
                    cropInsets: cropInsets
                )
            }
        }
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

    @State private var image: CGImage?
    @State private var showLoadingIndicator = false
    @State private var searchSegments: [PdfTextSegmentDto] = []

    init(
        bookId: String,
        pageIndex: Int,
        renderWidthPx: Int,
        fitWidth: Bool,
        isDarkTheme: Bool,
        darkBgHex: String,
        darkFgHex: String,
        highlightQuery: String?,
        cropInsets: PdfCropInsets = .zero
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
        let key = "\(bookId):\(pageIndex)@\(renderWidthPx):\(isDarkTheme ? "\(darkBgHex)|\(darkFgHex)" : "light")"
        self._image = State(initialValue: PdfBitmapCache.shared.get(key: key))
    }

    private func croppedImage(from source: CGImage, crop: PdfCropInsets) -> CGImage {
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

    var body: some View {
        let displayImage = image.map { croppedImage(from: $0, crop: cropInsets) }
        let aspect: CGFloat = {
            if let displayImage, displayImage.height > 0 {
                return CGFloat(displayImage.width) / CGFloat(displayImage.height)
            }
            return 0.7
        }()
        let renderKey = "\(bookId):\(pageIndex)@\(renderWidthPx):\(isDarkTheme ? "\(darkBgHex)|\(darkFgHex)" : "light")"

        ZStack {
            if let displayImage {
                Image(decorative: displayImage, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)

                if !searchSegments.isEmpty {
                    let c = cropInsets.clamped()
                    let visW = max(0.15, c.visibleWidthFraction)
                    let visH = max(0.15, c.visibleHeightFraction)
                    GeometryReader { geo in
                        ForEach(Array(searchSegments.enumerated()), id: \.offset) { _, seg in
                            let nl = min(1.0, max(0.0, (Double(seg.left) - c.left) / visW))
                            let nt = min(1.0, max(0.0, (Double(seg.top) - c.top) / visH))
                            let nr = min(1.0, max(0.0, (Double(seg.right) - c.left) / visW))
                            let nb = min(1.0, max(0.0, (Double(seg.bottom) - c.top) / visH))
                            if nr > nl && nb > nt {
                                let x = CGFloat(nl) * geo.size.width
                                let y = CGFloat(nt) * geo.size.height
                                let w = max(0, CGFloat(nr) * geo.size.width - x)
                                let h = max(0, CGFloat(nb) * geo.size.height - y)
                                Rectangle()
                                    .fill((isDarkTheme ? Color.white : Color.black).opacity(0.22))
                                    .frame(width: w, height: h)
                                    .position(x: x + w / 2, y: y + h / 2)
                            }
                        }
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
        .frame(maxWidth: fitWidth ? .infinity : nil)
        .task(id: renderKey) {
            if let cached = PdfBitmapCache.shared.get(key: renderKey) {
                image = cached
                showLoadingIndicator = false
                return
            }
            showLoadingIndicator = false
            let delayTask = Task {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if !Task.isCancelled && image == nil {
                    showLoadingIndicator = true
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
            image = rendered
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
    }
}

private func applyPdfNightInvertRgba(_ rgba: Data, bgHex: String, fgHex: String) -> Data {
    let bg = parseRgbHex(bgHex) ?? (Float(0x1D) / 255.0, Float(0x1F) / 255.0, Float(0x21) / 255.0)
    let fg = parseRgbHex(fgHex) ?? (Float(0xD4) / 255.0, Float(0xD7) / 255.0, Float(0xDC) / 255.0)
    let xform = buildPdfNightInvertTransform(
        bgR: bg.r, bgG: bg.g, bgB: bg.b,
        fgR: fg.r, fgG: fg.g, fgB: fg.b
    )
    var out = rgba
    out.withUnsafeMutableBytes { rawBuf in
        guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
        let count = rawBuf.count
        var i = 0
        while i + 3 < count {
            let r = Float(ptr[i]) / 255.0
            let g = Float(ptr[i + 1]) / 255.0
            let b = Float(ptr[i + 2]) / 255.0
            let nr = min(1.0, max(0.0, xform.scaleR * r + xform.biasR))
            let ng = min(1.0, max(0.0, xform.scaleG * g + xform.biasG))
            let nb = min(1.0, max(0.0, xform.scaleB * b + xform.biasB))
            ptr[i] = UInt8((nr * 255.0).rounded())
            ptr[i + 1] = UInt8((ng * 255.0).rounded())
            ptr[i + 2] = UInt8((nb * 255.0).rounded())
            i += 4
        }
    }
    return out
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
    let cacheKey = "\(bookId):\(pageIndex)@\(widthPx):\(isDarkTheme ? "\(darkBgHex)|\(darkFgHex)" : "light")"
    if let cached = PdfBitmapCache.shared.get(key: cacheKey) {
        return cached
    }
    guard let dto = try? await ReaderEngineHolder.shared.engine().renderPdfPage(
        bookId: bookId,
        pageIndex: UInt32(pageIndex),
        targetWidthPx: UInt32(widthPx)
    ) else { return nil }
    let pixels = isDarkTheme ? applyPdfNightInvertRgba(dto.rgbaBytes, bgHex: darkBgHex, fgHex: darkFgHex) : dto.rgbaBytes
    guard let img = makeCGImageFromRgba(width: Int(dto.width), height: Int(dto.height), rgba: pixels) else {
        return nil
    }
    PdfBitmapCache.shared.put(key: cacheKey, image: img)
    return img
}

#if os(macOS)
private struct MacPdfScrollWheelMonitorView: NSViewRepresentable {
    var isZoomed: Bool
    var isContinuousScroll: Bool = false
    var onZoomedPanStep: (_ dx: CGFloat, _ dy: CGFloat) -> CGFloat
    var onHorizontalDragChanged: (_ accumX: CGFloat, _ velocityX: CGFloat) -> Void
    var onHorizontalDragEnded: (_ accumX: CGFloat, _ velocityX: CGFloat, _ durationMs: Double, _ cancelled: Bool) -> Void
    var onVerticalPageTurn: (_ dir: Int) -> Void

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
        view.isContinuousScroll = isContinuousScroll
        view.onZoomedPanStep = onZoomedPanStep
        view.onHorizontalDragChanged = onHorizontalDragChanged
        view.onHorizontalDragEnded = onHorizontalDragEnded
        view.onVerticalPageTurn = onVerticalPageTurn
    }
}

private final class MacPdfScrollWheelNSView: NSView {
    private enum GestureAxis {
        case undecided
        case horizontal
        case vertical
    }

    var isZoomed: Bool = false
    var isContinuousScroll: Bool = false
    var onZoomedPanStep: ((_ dx: CGFloat, _ dy: CGFloat) -> CGFloat)?
    var onHorizontalDragChanged: ((_ accumX: CGFloat, _ velocityX: CGFloat) -> Void)?
    var onHorizontalDragEnded: ((_ accumX: CGFloat, _ velocityX: CGFloat, _ durationMs: Double, _ cancelled: Bool) -> Void)?
    var onVerticalPageTurn: ((_ dir: Int) -> Void)?

    private var monitor: Any?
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
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.handleScrollWheel(event)
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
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

        if isContinuousScroll {
            guard isZoomed else { return event }
            let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 10.0
            let dx = event.scrollingDeltaX * scale
            let dy = event.scrollingDeltaY * scale
            if abs(dx) > abs(dy) * 1.1, dx != 0 {
                _ = onZoomedPanStep?(dx, 0)
                return nil
            }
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
                } else if gestureAxis == .vertical && !verticalCommitted && abs(accumY) >= 48 {
                    verticalCommitted = true
                    onVerticalPageTurn?(accumY < 0 ? 1 : -1)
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
    let isScrolled: Bool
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
        isScrolled: Bool,
        isDarkTheme: Bool,
        darkBgHex: String,
        darkFgHex: String,
        initialCrop: PdfCropInsets,
        onApply: @escaping (PdfCropInsets) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.bookId = bookId
        self.pageIndex = pageIndex
        self.isScrolled = isScrolled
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
                    Text(L10n.string(isScrolled ? "reader_pdf_crop_mode_scrolled" : "reader_pdf_crop_mode_paginated"))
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
                widthPx: 1200,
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
