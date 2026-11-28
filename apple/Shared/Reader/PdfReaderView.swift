import SwiftUI

final class PdfBitmapCache {
    static let shared = PdfBitmapCache()
    private let cache = NSCache<NSString, CGImage>()

    private init() {
        cache.countLimit = 18
    }

    func get(bookId: String, pageIndex: Int, widthPx: Int) -> CGImage? {
        cache.object(forKey: "\(bookId):\(pageIndex)@\(widthPx)" as NSString)
    }

    func put(bookId: String, pageIndex: Int, widthPx: Int, image: CGImage) {
        cache.setObject(image, forKey: "\(bookId):\(pageIndex)@\(widthPx)" as NSString)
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
    let highlightQuery: String?

    var onPageSelected: (Int) -> Void
    var onNextPage: () -> Void
    var onPrevPage: () -> Void
    var onTap: (_ normX: Float, _ normY: Float) -> Void

    @State private var zoomScale: CGFloat = 1.0

    var body: some View {
        GeometryReader { geo in
            let safeW = max(320, Int(geo.size.width.rounded()))
            let renderBucket = min(2200, max(720, safeW))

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
                                    highlightQuery: highlightQuery
                                )
                                .id(idx)
                                .onAppear {
                                    onPageSelected(idx)
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                    }
                    .onChange(of: currentPage) { target in
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(target, anchor: .top)
                        }
                    }
                    .onAppear {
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
                let activeSpread = spreadIdx < spreads.count ? spreads[spreadIdx] : spreads[0]

                ZStack {
                    HStack(spacing: 8) {
                        PdfSinglePageView(
                            bookId: bookId,
                            pageIndex: activeSpread.leftPage,
                            renderWidthPx: renderBucket,
                            fitWidth: fitWidth,
                            isDarkTheme: isDarkTheme,
                            highlightQuery: highlightQuery
                        )
                        if let right = activeSpread.rightPage {
                            PdfSinglePageView(
                                bookId: bookId,
                                pageIndex: right,
                                renderWidthPx: renderBucket,
                                fitWidth: fitWidth,
                                isDarkTheme: isDarkTheme,
                                highlightQuery: highlightQuery
                            )
                        }
                    }
                    .scaleEffect(zoomScale)
                    .padding(.horizontal, 6)
                }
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
                .simultaneousGesture(
                    DragGesture(minimumDistance: 36).onEnded { val in
                        guard zoomScale <= 1.05,
                              abs(val.translation.width) > abs(val.translation.height) * 1.2
                        else { return }
                        if val.translation.width < 0 {
                            onNextPage()
                        } else {
                            onPrevPage()
                        }
                    }
                )
                .task(id: spreadIdx) {
                    zoomScale = 1.0
                    let next = (activeSpread.rightPage ?? activeSpread.leftPage) + 1
                    let prev = activeSpread.leftPage - 1
                    for prefetch in [next, prev] where prefetch >= 0 && prefetch < pageCount {
                        Task.detached(priority: .utility) {
                            await loadOrRenderPdfPage(bookId: bookId, pageIndex: prefetch, widthPx: renderBucket)
                        }
                    }
                }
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
    let highlightQuery: String?

    @State private var image: CGImage?
    @State private var searchSegments: [PdfTextSegmentDto] = []

    var body: some View {
        let aspect: CGFloat = {
            if let image, image.height > 0 {
                return CGFloat(image.width) / CGFloat(image.height)
            }
            return 0.7
        }()

        ZStack {
            if let image {
                Image(decorative: image, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: fitWidth ? .fill : .fit)
                    .colorInvert(if: isDarkTheme)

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
            } else {
                VStack(spacing: 8) {
                    ProgressView()
                    Text(L10n.format("reader_pdf_rendering_page_fmt", pageIndex + 1))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }
        .aspectRatio(aspect, contentMode: .fit)
        .task(id: "\(bookId):\(pageIndex)@\(renderWidthPx)") {
            image = await loadOrRenderPdfPage(bookId: bookId, pageIndex: pageIndex, widthPx: renderWidthPx)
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

private extension View {
    @ViewBuilder
    func colorInvert(if apply: Bool) -> some View {
        if apply {
            self.colorInvert().opacity(0.92)
        } else {
            self
        }
    }
}

@discardableResult
private func loadOrRenderPdfPage(bookId: String, pageIndex: Int, widthPx: Int) async -> CGImage? {
    if let cached = PdfBitmapCache.shared.get(bookId: bookId, pageIndex: pageIndex, widthPx: widthPx) {
        return cached
    }
    guard let dto = try? await ReaderEngineHolder.shared.engine().renderPdfPage(
        bookId: bookId,
        pageIndex: UInt32(pageIndex),
        targetWidthPx: UInt32(widthPx)
    ) else { return nil }
    guard let img = makeCGImageFromRgba(width: Int(dto.width), height: Int(dto.height), rgba: dto.rgbaBytes) else {
        return nil
    }
    PdfBitmapCache.shared.put(bookId: bookId, pageIndex: pageIndex, widthPx: widthPx, image: img)
    return img
}
