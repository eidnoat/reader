import SwiftUI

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

    var onPageSelected: (Int) -> Void
    var onNextPage: () -> Void
    var onPrevPage: () -> Void
    var onTap: (_ normX: Float, _ normY: Float) -> Void

    @State private var zoomScale: CGFloat = 1.0
    @State private var lastScrollReportedPage: Int = -1
    @State private var selectedSpreadIdx: Int = 0
    @State private var macDragOffset: CGFloat = 0

    private var darkPaletteKey: String {
        isDarkTheme ? "\(darkBgHex)|\(darkFgHex)" : "light"
    }

    var body: some View {
        let backdropColor = Color(hex: darkBgHex)

        GeometryReader { geo in
            let safeW = max(320, Int(geo.size.width.rounded()))
            let perPageW = (twoPageSpread && !isScrolled) ? max(320, safeW / 2) : safeW
            let renderBucket = min(2200, max(720, perPageW))

            ZStack {
                backdropColor.ignoresSafeArea()

                if pageCount <= 0 {
                    Text(L10n.string("reader_pdf_no_pages"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if isScrolled {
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
                                        highlightQuery: highlightQuery
                                    )
                                    .id(idx)
                                    .onAppear {
                                        lastScrollReportedPage = idx
                                        onPageSelected(idx)
                                    }
                                }
                            }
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
                            lastScrollReportedPage = currentPage
                            proxy.scrollTo(currentPage, anchor: .top)
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        SpatialTapGesture().onEnded { value in
                            let nx = Float(value.location.x / max(1, geo.size.width))
                            let ny = Float(value.location.y / max(1, geo.size.height))
                            onTap(nx, ny)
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
                    let activeSpread = spreadIdx < spreads.count ? spreads[spreadIdx] : spreads[0]
                    ZStack {
                        pdfSpreadContent(spread: activeSpread, renderBucket: renderBucket)
                            .id(spreadIdx)
                            .scaleEffect(zoomScale)
                            .offset(x: macDragOffset)
                            .padding(.horizontal, 6)
                            .transition(.asymmetric(
                                insertion: .move(edge: .trailing),
                                removal: .move(edge: .leading)
                            ))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .animation(.easeInOut(duration: 0.22), value: spreadIdx)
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
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 24)
                            .onChanged { val in
                                guard zoomScale <= 1.05,
                                      abs(val.translation.width) > abs(val.translation.height) * 1.1
                                else { return }
                                macDragOffset = val.translation.width
                            }
                            .onEnded { val in
                                defer {
                                    withAnimation(.easeOut(duration: 0.18)) {
                                        macDragOffset = 0
                                    }
                                }
                                guard zoomScale <= 1.05,
                                      abs(val.translation.width) > abs(val.translation.height) * 1.2,
                                      abs(val.translation.width) > 48
                                else { return }
                                if val.translation.width < 0 {
                                    onNextPage()
                                } else {
                                    onPrevPage()
                                }
                            }
                    )
                    .task(id: "\(spreadIdx)|\(darkPaletteKey)") {
                        zoomScale = 1.0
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
                highlightQuery: highlightQuery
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
                    highlightQuery: highlightQuery
                )
            }
        }
    }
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
        highlightQuery: String?
    ) {
        self.bookId = bookId
        self.pageIndex = pageIndex
        self.renderWidthPx = renderWidthPx
        self.fitWidth = fitWidth
        self.isDarkTheme = isDarkTheme
        self.darkBgHex = darkBgHex
        self.darkFgHex = darkFgHex
        self.highlightQuery = highlightQuery
        let key = "\(bookId):\(pageIndex)@\(renderWidthPx):\(isDarkTheme ? "\(darkBgHex)|\(darkFgHex)" : "light")"
        self._image = State(initialValue: PdfBitmapCache.shared.get(key: key))
    }

    var body: some View {
        let aspect: CGFloat = {
            if let image, image.height > 0 {
                return CGFloat(image.width) / CGFloat(image.height)
            }
            return 0.7
        }()
        let renderKey = "\(bookId):\(pageIndex)@\(renderWidthPx):\(isDarkTheme ? "\(darkBgHex)|\(darkFgHex)" : "light")"

        ZStack {
            if let image {
                Image(decorative: image, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)

                if !searchSegments.isEmpty {
                    GeometryReader { geo in
                        ForEach(Array(searchSegments.enumerated()), id: \.offset) { _, seg in
                            let x = CGFloat(min(1, max(0, seg.left))) * geo.size.width
                            let y = CGFloat(min(1, max(0, seg.top))) * geo.size.height
                            let w = max(0, CGFloat(min(1, max(0, seg.right))) * geo.size.width - x)
                            let h = max(0, CGFloat(min(1, max(0, seg.bottom))) * geo.size.height - y)
                            Rectangle()
                                .fill((isDarkTheme ? Color.white : Color.black).opacity(0.22))
                                .frame(width: w, height: h)
                                .position(x: x + w / 2, y: y + h / 2)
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
