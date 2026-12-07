import CryptoKit
import Foundation

struct TocRef: Equatable {
    var index: Int
    var href: String
    var page: Int?
}

struct WholeBookPagination: Equatable {
    var pageCurrent: Int
    var pageTotal: Int
    var remainingPages: Int
    var overallFraction: Double
}

struct PdfSpread: Equatable, Identifiable {
    var leftPage: Int
    var rightPage: Int?

    var id: String {
        if let rightPage {
            return "\(leftPage)-\(rightPage)"
        }
        return "\(leftPage)"
    }
}

func epubHrefMatches(_ a: String, _ b: String) -> Bool {
    let cleanA = String(a.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let cleanB = String(b.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    if cleanA.isEmpty || cleanB.isEmpty { return false }
    return cleanA == cleanB || cleanA.hasSuffix("/\(cleanB)") || cleanB.hasSuffix("/\(cleanA)")
}

func findSearchMatchRanges(_ text: String, query: String) -> [Range<String.Index>] {
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !q.isEmpty else { return [] }
    var ranges: [Range<String.Index>] = []
    var searchStart = text.startIndex
    while searchStart < text.endIndex,
          let found = text.range(of: q, options: .caseInsensitive, range: searchStart..<text.endIndex)
    {
        ranges.append(found)
        searchStart = found.upperBound
        if searchStart <= found.lowerBound {
            searchStart = text.index(after: found.lowerBound)
        }
    }
    return ranges
}

func findCurrentTocIndex(
    format: String,
    sectionIndex: Int,
    pdfPageIndex: Int,
    epubSpine: [String],
    toc: [TocRef]
) -> Int {
    guard !toc.isEmpty else { return -1 }
    if format.caseInsensitiveCompare("PDF") == .orderedSame {
        var best = -1
        var bestPage = -1
        for i in toc.indices {
            guard let p = toc[i].page else { continue }
            if p <= pdfPageIndex && p >= bestPage {
                best = i
                bestPage = p
            }
        }
        return best
    }
    if format.caseInsensitiveCompare("EPUB") == .orderedSame {
        let activeHref = sectionIndex >= 0 && sectionIndex < epubSpine.count ? epubSpine[sectionIndex] : ""
        if !activeHref.isEmpty {
            let cleanActive = String(activeHref.split(separator: "#").first ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let exact = toc.firstIndex(where: {
                String($0.href.split(separator: "#").first ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/")) == cleanActive
            }) {
                return exact
            }
            if let suffix = toc.firstIndex(where: { epubHrefMatches($0.href, activeHref) }) {
                return suffix
            }
        }
        var best = -1
        let maxSpine = min(max(0, sectionIndex), max(0, epubSpine.count - 1))
        if !epubSpine.isEmpty {
            for spIdx in 0...maxSpine {
                let spHref = epubSpine[spIdx]
                if let match = toc.lastIndex(where: { epubHrefMatches($0.href, spHref) }) {
                    best = match
                }
            }
        }
        if best >= 0 { return best }
        return toc.lastIndex { ($0.page ?? $0.index) <= sectionIndex } ?? -1
    }
    var best = -1
    for i in toc.indices {
        let sec = toc[i].page ?? toc[i].index
        if sec <= sectionIndex { best = i }
    }
    return best
}

func formatPdfSectionTitle(pageLabel: String, chapterTitle: String?) -> String {
    let trimmed = chapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return trimmed.isEmpty ? pageLabel : "\(pageLabel) · \(trimmed)"
}

func computePdfChapterRemainingPages(
    pdfPageIndex: Int,
    pdfPageCount: Int,
    currentTocIdx: Int,
    toc: [TocRef]
) -> Int? {
    guard pdfPageCount > 0, currentTocIdx >= 0, currentTocIdx < toc.count else {
        return nil
    }
    let curPage = min(max(0, pdfPageIndex), pdfPageCount - 1)
    let nextSectionPage = toc.compactMap(\.page).filter { $0 > curPage }.min() ?? pdfPageCount
    let chapterEndInclusive = min(pdfPageCount, nextSectionPage) - 1
    return max(0, chapterEndInclusive - curPage)
}

func snapPdfRenderWidthBucket(desiredPx: Int, maxWidthPx: Int) -> Int {
    let cap = max(960, maxWidthPx)
    let buckets = [960, 1280, 1600, 1920, 2400, 2880, 3456, 3840]
    for b in buckets where b <= cap {
        if desiredPx <= b {
            return b
        }
    }
    return cap
}

func computePdfRenderWidthBucket(
    viewportWidthPt: Double,
    twoPageSpread: Bool,
    displayScale: Double,
    zoomScale: Double,
    visibleWidthFraction: Double,
    maxWidthPx: Int
) -> Int {
    let safeViewport = max(320.0, viewportWidthPt)
    let perPagePt = twoPageSpread ? max(240.0, (safeViewport - 20.0) / 2.0) : safeViewport
    let effectiveScale = max(1.5, displayScale)
    let effectiveZoom = max(1.0, zoomScale)
    let cropBoost = 1.0 / max(0.35, visibleWidthFraction)
    let desiredPx = Int((perPagePt * effectiveScale * effectiveZoom * cropBoost).rounded(.up))
    return snapPdfRenderWidthBucket(desiredPx: desiredPx, maxWidthPx: maxWidthPx)
}

private let paginationLayoutConfigKeys: [String] = [
    "columnGapDp",
    "customFontFamily",
    "customFontId",
    "effectiveColumns",
    "fontFamily",
    "fontSizeSp",
    "fontWeight",
    "hingeGapDp",
    "hyphenation",
    "isTxt",
    "letterSpacingPx",
    "lineHeight",
    "marginBottomDp",
    "marginLeftDp",
    "marginRightDp",
    "marginTopDp",
    "overrideBookFont",
    "overrideBookLayout",
    "paragraphSpacingEm",
    "readingFlow",
    "textAlignment",
    "textIndentEm",
    "writingMode",
]

func computePaginationLayoutKey(
    bookId: String,
    contentRevision: Int,
    chineseConversion: String,
    viewportWidthPx: Int,
    viewportHeightPx: Int,
    bridgeConfigJson: String
) -> String {
    let cfg: [String: Any] = {
        guard let data = bridgeConfigJson.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return [:] }
        return obj
    }()
    var parts: [String] = [
        "v1",
        "book=\(bookId)",
        "rev=\(contentRevision)",
        "conv=\(chineseConversion)",
        "vw=\(max(300, viewportWidthPx))",
        "vh=\(max(200, viewportHeightPx))",
    ]
    for key in paginationLayoutConfigKeys {
        let valStr: String
        if let raw = cfg[key] {
            if let num = raw as? NSNumber {
                if CFGetTypeID(num) == CFBooleanGetTypeID() {
                    valStr = num.boolValue ? "true" : "false"
                } else {
                    let d = num.doubleValue
                    if d == Double(Int64(d)) {
                        valStr = "\(Int64(d))"
                    } else {
                        valStr = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), d)
                    }
                }
            } else if let str = raw as? String {
                valStr = str
            } else {
                valStr = "\(raw)"
            }
        } else {
            valStr = ""
        }
        parts.append("\(key)=\(valStr)")
    }
    return parts.joined(separator: "|")
}

struct PaginationCacheEntry: Codable, Equatable {
    var k: String
    var p: [Int]
}

enum PaginationCacheCodec {
    static let maxEntriesPerBook = 4

    static func encode(_ entries: [PaginationCacheEntry]) -> Data? {
        let sanitized = entries.suffix(maxEntriesPerBook).map {
            PaginationCacheEntry(k: $0.k, p: $0.p.map { max(1, $0) })
        }
        return try? JSONEncoder().encode(Array(sanitized))
    }

    static func decode(_ data: Data) -> [PaginationCacheEntry] {
        guard let decoded = try? JSONDecoder().decode([PaginationCacheEntry].self, from: data) else {
            return []
        }
        return decoded.compactMap { entry in
            guard !entry.k.isEmpty, !entry.p.isEmpty else { return nil }
            return PaginationCacheEntry(k: entry.k, p: entry.p.map { max(1, $0) })
        }
    }

    static func putLru(
        existing: [PaginationCacheEntry],
        layoutKey: String,
        pages: [Int]
    ) -> [PaginationCacheEntry] {
        var next = existing.filter { $0.k != layoutKey }
        next.append(PaginationCacheEntry(k: layoutKey, p: pages.map { max(1, $0) }))
        if next.count > maxEntriesPerBook {
            next = Array(next.suffix(maxEntriesPerBook))
        }
        return next
    }
}

enum PaginationCacheStore {
    private static let lock = NSLock()

    private static func cacheFileUrl(bookId: String) -> URL? {
        guard let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = cachesDir.appendingPathComponent("pagination_cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let digest = SHA256.hash(data: Data(bookId.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined().prefix(32)
        return dir.appendingPathComponent("\(hex).json")
    }

    static func load(bookId: String, layoutKey: String, expectedSections: Int) -> [Int]? {
        guard !bookId.isEmpty, !layoutKey.isEmpty, expectedSections > 0 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let url = cacheFileUrl(bookId: bookId),
              let data = try? Data(contentsOf: url)
        else { return nil }
        let entries = PaginationCacheCodec.decode(data)
        guard let match = entries.first(where: { $0.k == layoutKey }),
              match.p.count == expectedSections
        else { return nil }
        return match.p
    }

    static func save(bookId: String, layoutKey: String, pages: [Int]) {
        guard !bookId.isEmpty, !layoutKey.isEmpty, !pages.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let url = cacheFileUrl(bookId: bookId) else { return }
        let existing: [PaginationCacheEntry] = {
            guard let data = try? Data(contentsOf: url) else { return [] }
            return PaginationCacheCodec.decode(data)
        }()
        let updated = PaginationCacheCodec.putLru(existing: existing, layoutKey: layoutKey, pages: pages)
        guard let encoded = PaginationCacheCodec.encode(updated) else { return }
        try? encoded.write(to: url, options: .atomic)
    }
}

private func estimateSectionPageCounts(
    sectionWeights: [Int64],
    defaultBytesPerPage: Double
) -> [Int] {
    guard !sectionWeights.isEmpty else { return [] }
    let bytesPerPage = max(200.0, defaultBytesPerPage)
    return sectionWeights.map { weight in
        max(1, Int((Double(max(Int64(1), weight)) / bytesPerPage).rounded()))
    }
}

func estimateWholeBookPagination(
    sectionWeights: [Int64],
    observedSectionPages: [Int: Int],
    currentSection: Int,
    chapterPageCurrent: Int,
    chapterPageTotal: Int,
    defaultBytesPerPage: Double = 1800.0,
    exactSectionPages: [Int]? = nil
) -> WholeBookPagination {
    _ = observedSectionPages
    let curTot = max(1, chapterPageTotal)
    let curPage = min(max(1, chapterPageCurrent), curTot)
    if let exact = exactSectionPages,
       !exact.isEmpty,
       sectionWeights.isEmpty || exact.count == sectionWeights.count
    {
        let sec = min(max(0, currentSection), exact.count - 1)
        let secPages = max(1, exact[sec])
        let clampedCur = min(max(1, chapterPageCurrent), secPages)
        let pagesBefore = (0..<sec).reduce(0) { $0 + max(1, exact[$1]) }
        let bookCurrent = max(1, pagesBefore + clampedCur)
        let bookTotal = max(bookCurrent, exact.reduce(0) { $0 + max(1, $1) })
        let remaining = max(0, bookTotal - bookCurrent)
        let overallFrac = bookTotal <= 1 ? 0.0 : min(1.0, max(0.0, Double(bookCurrent - 1) / Double(bookTotal - 1)))
        return WholeBookPagination(
            pageCurrent: bookCurrent,
            pageTotal: bookTotal,
            remainingPages: remaining,
            overallFraction: overallFrac
        )
    }
    if sectionWeights.count <= 1 {
        let frac = curTot <= 1 ? 0.0 : min(1.0, max(0.0, Double(curPage - 1) / Double(curTot - 1)))
        return WholeBookPagination(
            pageCurrent: curPage,
            pageTotal: curTot,
            remainingPages: max(0, curTot - curPage),
            overallFraction: frac
        )
    }
    let sec = min(max(0, currentSection), sectionWeights.count - 1)
    let estPages = estimateSectionPageCounts(
        sectionWeights: sectionWeights,
        defaultBytesPerPage: defaultBytesPerPage
    )
    let secVirtualPages = max(1, estPages[sec])
    let localVirtualPage: Int
    if secVirtualPages <= 1 || curTot <= 1 {
        localVirtualPage = 1
    } else {
        let ratio = Double(curPage - 1) / Double(curTot - 1)
        let offset = min(secVirtualPages - 1, max(0, Int((ratio * Double(secVirtualPages - 1)).rounded())))
        localVirtualPage = 1 + offset
    }
    let pagesBefore = (0..<sec).reduce(0) { $0 + estPages[$1] }
    let bookCurrent = max(1, pagesBefore + localVirtualPage)
    let bookTotal = max(bookCurrent, estPages.reduce(0, +))
    let remaining = max(0, bookTotal - bookCurrent)
    let overallFrac = bookTotal <= 1 ? 0.0 : min(1.0, max(0.0, Double(bookCurrent - 1) / Double(bookTotal - 1)))
    return WholeBookPagination(
        pageCurrent: bookCurrent,
        pageTotal: bookTotal,
        remainingPages: remaining,
        overallFraction: overallFrac
    )
}

func mapOverallFractionToSection(
    sectionWeights: [Int64],
    observedSectionPages: [Int: Int],
    targetFraction: Double,
    defaultBytesPerPage: Double = 1800.0,
    exactSectionPages: [Int]? = nil
) -> (sectionIndex: Int, localFraction: Double) {
    _ = observedSectionPages
    let clamped = min(1.0, max(0.0, targetFraction))
    let pageCounts: [Int]
    if let exact = exactSectionPages,
       !exact.isEmpty,
       sectionWeights.isEmpty || exact.count == sectionWeights.count
    {
        pageCounts = exact.map { max(1, $0) }
    } else if !sectionWeights.isEmpty {
        pageCounts = estimateSectionPageCounts(
            sectionWeights: sectionWeights,
            defaultBytesPerPage: defaultBytesPerPage
        )
    } else {
        return (0, clamped)
    }
    let totalPages = max(1, pageCounts.reduce(0, +))
    guard totalPages > 1 else { return (0, 0.0) }
    let targetPos = clamped * Double(totalPages - 1)
    var acc = 0
    for idx in pageCounts.indices {
        let count = max(1, pageCounts[idx])
        let end = acc + count
        if targetPos < Double(end) || idx == pageCounts.count - 1 {
            let localOffset = min(Double(max(0, count - 1)), max(0.0, targetPos - Double(acc)))
            let localFrac = count <= 1 ? 0.0 : min(1.0, max(0.0, localOffset / Double(count - 1)))
            return (idx, localFrac)
        }
        acc = end
    }
    return (pageCounts.count - 1, 1.0)
}

func buildPdfSpreads(pageCount: Int, twoPage: Bool, keepCoverSingle: Bool) -> [PdfSpread] {
    guard pageCount > 0 else { return [] }
    if !twoPage || pageCount == 1 {
        return (0..<pageCount).map { PdfSpread(leftPage: $0, rightPage: nil) }
    }
    var spreads: [PdfSpread] = []
    var idx = 0
    if keepCoverSingle {
        spreads.append(PdfSpread(leftPage: 0, rightPage: nil))
        idx = 1
    }
    while idx < pageCount {
        let right = (idx + 1 < pageCount) ? idx + 1 : nil
        spreads.append(PdfSpread(leftPage: idx, rightPage: right))
        idx += 2
    }
    return spreads
}

func shouldCommitHorizontalPageTurn(
    dir: Int,
    totalDxPt: Double,
    velocityPtPerMs: Double,
    widthPt: Double,
    durationMs: Double
) -> Bool {
    guard dir != 0 else { return false }
    let directionalDist = dir > 0 ? -totalDxPt : totalDxPt
    let directionalVel = dir > 0 ? -velocityPtPerMs : velocityPtPerMs
    let notReversing = directionalVel >= -0.25
    guard notReversing else { return false }
    return directionalDist > widthPt * 0.22
        || (directionalVel > 0.35 && directionalDist > 16.0)
        || (durationMs < 300.0 && directionalDist > 28.0 && directionalVel >= 0.0)
}

func computePageTurnDurationSec(
    widthPt: Double,
    remainingFraction: Double,
    isTap: Bool
) -> TimeInterval {
    if isTap {
        return widthPt >= 760.0 ? 0.25 : 0.21
    }
    let baseDur = widthPt >= 760.0 ? 240.0 : 220.0
    let clampedFrac = min(1.0, max(0.0, remainingFraction))
    let ms = min(baseDur + 10.0, max(100.0, (clampedFrac * baseDur).rounded()))
    return ms / 1000.0
}

func patchBridgeConfigChapterFlags(
    baseJson: String,
    hasPrev: Bool,
    hasNext: Bool
) -> String {
    guard let data = baseJson.data(using: .utf8),
          var dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else {
        return baseJson
    }
    dict["hasPrevChapter"] = hasPrev
    dict["hasNextChapter"] = hasNext
    guard let outData = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
          let outStr = String(data: outData, encoding: .utf8)
    else {
        return baseJson
    }
    return outStr
}

func buildAppleChapterUrl(
    bookId: String,
    format: String,
    sectionIndex: Int,
    epubSpine: [String],
    totalSections: Int,
    chineseMode: String,
    contentRevision: Int
) -> String? {
    guard sectionIndex >= 0 && sectionIndex < totalSections else { return nil }
    let baseUrl: String
    if format.caseInsensitiveCompare("EPUB") == .orderedSame {
        guard sectionIndex < epubSpine.count else { return nil }
        let rawHref = epubSpine[sectionIndex]
        let encoded = rawHref.split(separator: "/").map {
            String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
        }.joined(separator: "/")
        baseUrl = "reader://reader.local/book/\(bookId)/epub/\(encoded)?reader_frame=1"
    } else {
        baseUrl = "reader://reader.local/book/\(bookId)/txt/\(sectionIndex).html"
    }
    return "\(baseUrl)\(baseUrl.contains("?") ? "&" : "?")v=\(contentRevision)-\(chineseMode)"
}

struct PdfNightInvertTransform: Equatable {
    var scaleR: Float
    var scaleG: Float
    var scaleB: Float
    var biasR: Float
    var biasG: Float
    var biasB: Float
}

func parseRgbHex(_ hex: String) -> (r: Float, g: Float, b: Float)? {
    let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    guard cleaned.count == 6 || cleaned.count == 8,
          let value = UInt64(cleaned, radix: 16)
    else { return nil }
    let r = Float((value >> 16) & 0xFF) / 255.0
    let g = Float((value >> 8) & 0xFF) / 255.0
    let b = Float(value & 0xFF) / 255.0
    return (r, g, b)
}

/// Maps PDF paper white (1,1,1) to the active dark theme background so PDF pages blend
/// seamlessly with the status bar/chrome, and black ink (0,0,0) to dark foreground text.
func buildPdfNightInvertTransform(
    bgR: Float,
    bgG: Float,
    bgB: Float,
    fgR: Float,
    fgG: Float,
    fgB: Float
) -> PdfNightInvertTransform {
    let br = min(1.0, max(0.0, bgR))
    let bg = min(1.0, max(0.0, bgG))
    let bb = min(1.0, max(0.0, bgB))
    let rawFr = min(1.0, max(0.0, fgR))
    let rawFg = min(1.0, max(0.0, fgG))
    let rawFb = min(1.0, max(0.0, fgB))

    let bgLum = 0.2126 * br + 0.7152 * bg + 0.0722 * bb
    let fgLum = 0.2126 * rawFr + 0.7152 * rawFg + 0.0722 * rawFb
    let useFallback = fgLum <= bgLum + 0.15
    let fr: Float = useFallback ? (Float(0xD4) / 255.0) : rawFr
    let fg: Float = useFallback ? (Float(0xD7) / 255.0) : rawFg
    let fb: Float = useFallback ? (Float(0xDC) / 255.0) : rawFb

    return PdfNightInvertTransform(
        scaleR: br - fr,
        scaleG: bg - fg,
        scaleB: bb - fb,
        biasR: fr,
        biasG: fg,
        biasB: fb
    )
}

struct PdfCropInsets: Codable, Equatable, Hashable {
    var top: Double
    var bottom: Double
    var left: Double
    var right: Double

    static let zero = PdfCropInsets(top: 0, bottom: 0, left: 0, right: 0)
    static let minVisibleFraction: Double = 0.15

    var isEmpty: Bool {
        top <= 0.001 && bottom <= 0.001 && left <= 0.001 && right <= 0.001
    }

    var visibleWidthFraction: Double {
        max(Self.minVisibleFraction, 1.0 - left - right)
    }

    var visibleHeightFraction: Double {
        max(Self.minVisibleFraction, 1.0 - top - bottom)
    }

    func clamped() -> PdfCropInsets {
        let t = min(0.85, max(0.0, top))
        let b = min(max(0.0, 1.0 - Self.minVisibleFraction - t), max(0.0, bottom))
        let l = min(0.85, max(0.0, left))
        let r = min(max(0.0, 1.0 - Self.minVisibleFraction - l), max(0.0, right))
        return PdfCropInsets(top: t, bottom: b, left: l, right: r)
    }
}

enum PdfCropStore {
    private static func key(bookId: String, isScrolled: Bool) -> String {
        "pdf_crop_v1_\(isScrolled ? "scrolled" : "paginated")_\(bookId)"
    }

    /// Local-only per-book PDF crop persistence (intentionally excluded from cloud sync),
    /// stored separately for paginated (horizontal) vs scrolled (vertical) reading flows.
    static func load(bookId: String, isScrolled: Bool, defaults: UserDefaults = .standard) -> PdfCropInsets {
        guard !bookId.isEmpty,
              let data = defaults.data(forKey: key(bookId: bookId, isScrolled: isScrolled)),
              let decoded = try? JSONDecoder().decode(PdfCropInsets.self, from: data)
        else {
            return .zero
        }
        return decoded.clamped()
    }

    static func save(_ crop: PdfCropInsets, bookId: String, isScrolled: Bool, defaults: UserDefaults = .standard) {
        guard !bookId.isEmpty else { return }
        let storageKey = key(bookId: bookId, isScrolled: isScrolled)
        let normalized = crop.clamped()
        if normalized.isEmpty {
            defaults.removeObject(forKey: storageKey)
            return
        }
        if let data = try? JSONEncoder().encode(normalized) {
            defaults.set(data, forKey: storageKey)
        }
    }
}

struct ZoomedPanResult: Equatable {
    var offset: CGSize
    var overflowX: CGFloat
}

func computeZoomedPanAndOverscroll(
    currentOffset: CGSize,
    delta: CGSize,
    width: CGFloat,
    height: CGFloat,
    scale: CGFloat
) -> ZoomedPanResult {
    let maxX = max(0, width * (scale - 1.0) / 2.0)
    let maxY = max(0, height * (scale - 1.0) / 2.0)
    let rawX = currentOffset.width + delta.width
    let rawY = currentOffset.height + delta.height
    let clampedX = min(maxX, max(-maxX, rawX))
    let clampedY = min(maxY, max(-maxY, rawY))
    let overflowX: CGFloat
    if rawX > maxX {
        overflowX = rawX - maxX
    } else if rawX < -maxX {
        overflowX = rawX + maxX
    } else {
        overflowX = 0
    }
    return ZoomedPanResult(
        offset: CGSize(width: clampedX, height: clampedY),
        overflowX: overflowX
    )
}

private let htmlVoidElements: Set<String> = [
    "area", "base", "br", "col", "embed", "hr", "img",
    "input", "link", "meta", "param", "source", "track", "wbr"
]

private let htmlRawTextElements: Set<String> = [
    "script", "style", "title", "textarea"
]

private func isAsciiTagNameByte(_ b: UInt8) -> Bool {
    (b >= 0x41 && b <= 0x5A) // A-Z
        || (b >= 0x61 && b <= 0x7A) // a-z
        || (b >= 0x30 && b <= 0x39) // 0-9
        || b == 0x3A // :
        || b == 0x5F // _
        || b == 0x2D // -
}

/// Expands self-closing XHTML tags (e.g. `<title/>`, `<script .../>`, `<div/>`) into explicit
/// start/end tags before serving XHTML documents as `text/html` to WebKit.
/// Preserves HTML void elements and foreign-content tags inside `<svg>` / `<math>`.
func expandSelfClosingXhtmlTags(_ rawHtml: String) -> String {
    guard rawHtml.contains("/>") else { return rawHtml }
    let bytes = Array(rawHtml.utf8)
    let n = bytes.count
    var out = [UInt8]()
    out.reserveCapacity(n + 64)

    var i = 0
    var svgDepth = 0
    var mathDepth = 0

    while i < n {
        if bytes[i] != 0x3C { // '<'
            out.append(bytes[i])
            i += 1
            continue
        }

        // HTML comment <!-- ... -->
        if i + 3 < n && bytes[i + 1] == 0x21 && bytes[i + 2] == 0x2D && bytes[i + 3] == 0x2D {
            var end = i + 4
            var found = false
            while end + 2 < n {
                if bytes[end] == 0x2D && bytes[end + 1] == 0x2D && bytes[end + 2] == 0x3E {
                    out.append(contentsOf: bytes[i..<(end + 3)])
                    i = end + 3
                    found = true
                    break
                }
                end += 1
            }
            if !found {
                out.append(contentsOf: bytes[i..<n])
                break
            }
            continue
        }

        // Declaration <!...> or processing instruction <?...>
        if i + 1 < n && (bytes[i + 1] == 0x21 || bytes[i + 1] == 0x3F) {
            out.append(bytes[i])
            out.append(bytes[i + 1])
            i += 2
            continue
        }

        // Closing tag </...>
        if i + 1 < n && bytes[i + 1] == 0x2F {
            var nameEnd = i + 2
            while nameEnd < n && isAsciiTagNameByte(bytes[nameEnd]) {
                nameEnd += 1
            }
            let tagLower = String(decoding: bytes[(i + 2)..<nameEnd], as: UTF8.self).lowercased()
            var closeIdx = nameEnd
            while closeIdx < n && bytes[closeIdx] != 0x3E {
                closeIdx += 1
            }
            if closeIdx >= n {
                out.append(contentsOf: bytes[i..<n])
                break
            }
            if tagLower == "svg" && svgDepth > 0 {
                svgDepth -= 1
            } else if tagLower == "math" && mathDepth > 0 {
                mathDepth -= 1
            }
            out.append(contentsOf: bytes[i...closeIdx])
            i = closeIdx + 1
            continue
        }

        // Opening tag <tagName ...>
        var nameEnd = i + 1
        while nameEnd < n && isAsciiTagNameByte(bytes[nameEnd]) {
            nameEnd += 1
        }
        if nameEnd == i + 1 {
            out.append(bytes[i])
            i += 1
            continue
        }

        let tagNameBytes = bytes[(i + 1)..<nameEnd]
        let tagName = String(decoding: tagNameBytes, as: UTF8.self)
        let tagLower = tagName.lowercased()

        var j = nameEnd
        var quote: UInt8 = 0
        var tagEnd = -1
        while j < n {
            let b = bytes[j]
            if quote == 0 {
                if b == 0x22 || b == 0x27 { // " or '
                    quote = b
                } else if b == 0x3E { // '>'
                    tagEnd = j
                    break
                }
            } else if b == quote {
                quote = 0
            }
            j += 1
        }

        if tagEnd < 0 {
            out.append(contentsOf: bytes[i..<n])
            break
        }

        let isSelfClosing = tagEnd > i + 1 && bytes[tagEnd - 1] == 0x2F
        if isSelfClosing {
            if !htmlVoidElements.contains(tagLower) && svgDepth == 0 && mathDepth == 0 {
                out.append(contentsOf: bytes[i..<(tagEnd - 1)])
                out.append(0x3E) // '>'
                out.append(0x3C) // '<'
                out.append(0x2F) // '/'
                out.append(contentsOf: tagNameBytes)
                out.append(0x3E) // '>'
            } else {
                out.append(contentsOf: bytes[i...tagEnd])
            }
            i = tagEnd + 1
            continue
        }

        out.append(contentsOf: bytes[i...tagEnd])
        i = tagEnd + 1

        if tagLower == "svg" {
            svgDepth += 1
        } else if tagLower == "math" {
            mathDepth += 1
        } else if htmlRawTextElements.contains(tagLower) && svgDepth == 0 && mathDepth == 0 {
            // Skip raw text / RCDATA content until matching </tagLower>
            let targetBytes = Array(tagLower.utf8)
            var k = i
            var matched = false
            while k + 2 + targetBytes.count < n {
                if bytes[k] == 0x3C && bytes[k + 1] == 0x2F {
                    var m = 0
                    while m < targetBytes.count {
                        let b = bytes[k + 2 + m]
                        let lowerB = (b >= 0x41 && b <= 0x5A) ? (b + 32) : b
                        if lowerB != targetBytes[m] { break }
                        m += 1
                    }
                    if m == targetBytes.count {
                        var closeEnd = k + 2 + m
                        while closeEnd < n && (bytes[closeEnd] == 0x20 || bytes[closeEnd] == 0x09 || bytes[closeEnd] == 0x0A || bytes[closeEnd] == 0x0D) {
                            closeEnd += 1
                        }
                        if closeEnd < n && bytes[closeEnd] == 0x3E {
                            out.append(contentsOf: bytes[i...closeEnd])
                            i = closeEnd + 1
                            matched = true
                            break
                        }
                    }
                }
                k += 1
            }
            if !matched {
                out.append(contentsOf: bytes[i..<n])
                break
            }
        }
    }

    return String(decoding: out, as: UTF8.self)
}

struct PdfNormRect: Equatable {
    let left: Float
    let top: Float
    let right: Float
    let bottom: Float
}

struct PdfActiveSelection: Equatable {
    let pageIndex: Int
    let startChar: Int
    let endChar: Int
    let text: String
    let rects: [PdfNormRect]
    let anchorNormX: Float
    let topNormY: Float
    let bottomNormY: Float
    var showMenu: Bool = false

    func toSelectionPayload() -> SelectionPayload {
        SelectionPayload(
            quote: text,
            startChar: startChar,
            endChar: endChar,
            readSnippet: text,
            sectionIndex: pageIndex
        )
    }
}

struct PdfRenderedHighlight: Equatable {
    let noteId: String
    let color: String
    let style: String
    let rects: [PdfNormRect]
}

func parseNoteCharRange(_ locator: String) -> (start: Int, end: Int)? {
    guard locator.hasPrefix("range:") else { return nil }
    let parts = locator.dropFirst(6).split(separator: ":")
    guard parts.count >= 2,
          let s = Int(parts[0]),
          let e = Int(parts[1]),
          s >= 0,
          e > s
    else {
        return nil
    }
    return (s, e)
}

func mapCroppedViewPointToPdfNorm(
    viewX: CGFloat,
    viewY: CGFloat,
    viewW: CGFloat,
    viewH: CGFloat,
    crop: PdfCropInsets
) -> (normX: Float, normY: Float) {
    let c = crop.clamped()
    let vx = min(1.0, max(0.0, Double(viewX / max(1.0, viewW))))
    let vy = min(1.0, max(0.0, Double(viewY / max(1.0, viewH))))
    let visW = max(PdfCropInsets.minVisibleFraction, c.visibleWidthFraction)
    let visH = max(PdfCropInsets.minVisibleFraction, c.visibleHeightFraction)
    let nx = Float(min(1.0, max(0.0, c.left + vx * visW)))
    let ny = Float(min(1.0, max(0.0, c.top + vy * visH)))
    return (nx, ny)
}

func mapPdfRectToCroppedView(_ rect: PdfNormRect, crop: PdfCropInsets) -> PdfNormRect? {
    let c = crop.clamped()
    let visW = max(PdfCropInsets.minVisibleFraction, c.visibleWidthFraction)
    let visH = max(PdfCropInsets.minVisibleFraction, c.visibleHeightFraction)
    let nl = Float(min(1.0, max(0.0, (Double(rect.left) - c.left) / visW)))
    let nt = Float(min(1.0, max(0.0, (Double(rect.top) - c.top) / visH)))
    let nr = Float(min(1.0, max(0.0, (Double(rect.right) - c.left) / visW)))
    let nb = Float(min(1.0, max(0.0, (Double(rect.bottom) - c.top) / visH)))
    guard nr > nl && nb > nt else { return nil }
    return PdfNormRect(left: nl, top: nt, right: nr, bottom: nb)
}

func computePdfSelectionViewportAnchor(
    rects: [PdfNormRect],
    crop: PdfCropInsets,
    pageFrame: CGRect,
    viewportSize: CGSize
) -> (anchorX: Float, topY: Float, bottomY: Float) {
    let mapped = rects.compactMap { mapPdfRectToCroppedView($0, crop: crop) }
    guard let first = mapped.first else {
        return (0.5, 0.4, 0.5)
    }
    var minL = first.left
    var minT = first.top
    var maxR = first.right
    var maxB = first.bottom
    for r in mapped.dropFirst() {
        minL = min(minL, r.left)
        minT = min(minT, r.top)
        maxR = max(maxR, r.right)
        maxB = max(maxB, r.bottom)
    }
    let vw = max(1.0, viewportSize.width)
    let vh = max(1.0, viewportSize.height)
    let pw = max(1.0, pageFrame.width)
    let ph = max(1.0, pageFrame.height)
    let midX = pageFrame.minX + CGFloat((minL + maxR) * 0.5) * pw
    let topPx = pageFrame.minY + CGFloat(minT) * ph
    let botPx = pageFrame.minY + CGFloat(maxB) * ph
    return (
        Float(min(1.0, max(0.0, midX / vw))),
        Float(min(1.0, max(0.0, topPx / vh))),
        Float(min(1.0, max(0.0, botPx / vh)))
    )
}

func pdfHighlightHitTest(
    pointInPage: CGPoint,
    pageSize: CGSize,
    crop: PdfCropInsets,
    highlights: [PdfRenderedHighlight],
    verticalPadNorm: Float = 0.008
) -> String? {
    let pw = max(1.0, pageSize.width)
    let ph = max(1.0, pageSize.height)
    let vx = Float(pointInPage.x / pw)
    let vy = Float(pointInPage.y / ph)
    guard vx >= -0.01 && vx <= 1.01 && vy >= -0.01 && vy <= 1.01 else { return nil }
    let hPad: Float = 0.008
    for hl in highlights.reversed() {
        for r in hl.rects {
            guard let mapped = mapPdfRectToCroppedView(r, crop: crop) else { continue }
            if vx >= mapped.left - hPad && vx <= mapped.right + hPad
                && vy >= mapped.top - verticalPadNorm && vy <= mapped.bottom + verticalPadNorm
            {
                return hl.noteId
            }
        }
    }
    return nil
}

enum TapZoneAction: Equatable {
    case prev
    case next
    case center
}

func computeTapEdgeFraction(viewportWidth: Double) -> Double {
    let w = max(320.0, viewportWidth)
    let edgePt = min(96.0, max(48.0, w * 0.16))
    return min(0.20, max(0.06, edgePt / w))
}

func resolveTapZoneAction(
    tapZoneMode: String,
    normX: Double,
    normY: Double,
    viewportWidth: Double
) -> TapZoneAction {
    let x = min(1.0, max(0.0, normX))
    let y = min(1.0, max(0.0, normY))
    switch tapZoneMode {
    case "fullscreennext":
        return (x >= 0.30 && x <= 0.70 && y >= 0.30 && y <= 0.70) ? .center : .next
    case "swapped":
        let edge = computeTapEdgeFraction(viewportWidth: viewportWidth)
        if x < edge { return .next }
        if x > 1.0 - edge { return .prev }
        return .center
    default:
        let edge = computeTapEdgeFraction(viewportWidth: viewportWidth)
        if x < edge { return .prev }
        if x > 1.0 - edge { return .next }
        return .center
    }
}

func pdfActiveSelectionHitTest(
    pointInPage: CGPoint,
    pageSize: CGSize,
    crop: PdfCropInsets,
    rects: [PdfNormRect],
    padNorm: Float = 0.015
) -> Bool {
    guard !rects.isEmpty else { return false }
    let pw = max(1.0, pageSize.width)
    let ph = max(1.0, pageSize.height)
    let vx = Float(pointInPage.x / pw)
    let vy = Float(pointInPage.y / ph)
    guard vx >= -padNorm && vx <= 1.0 + padNorm && vy >= -padNorm && vy <= 1.0 + padNorm else {
        return false
    }
    for r in rects {
        guard let mapped = mapPdfRectToCroppedView(r, crop: crop) else { continue }
        if vx >= mapped.left - padNorm && vx <= mapped.right + padNorm
            && vy >= mapped.top - padNorm && vy <= mapped.bottom + padNorm
        {
            return true
        }
    }
    return false
}

func computeSelectionPopoverPosition(
    viewportSize: CGSize,
    popoverSize: CGSize,
    anchorNormX: Float,
    selTopNormY: Float,
    selBottomNormY: Float,
    gap: CGFloat = 12,
    handleClearance: CGFloat = 34,
    margin: CGFloat = 12
) -> CGPoint {
    let vw = max(1, viewportSize.width)
    let vh = max(1, viewportSize.height)
    let pw = max(44, min(popoverSize.width > 0 ? popoverSize.width : 240, max(44, vw - margin * 2)))
    let ph = max(36, min(popoverSize.height > 0 ? popoverSize.height : 48, max(36, vh - margin * 2)))

    let halfW = pw * 0.5
    let halfH = ph * 0.5
    let rawCenterX = CGFloat(min(1, max(0, anchorNormX))) * vw
    let minCenterX = margin + halfW
    let maxCenterX = max(minCenterX, vw - margin - halfW)
    let clampedCenterX = min(max(rawCenterX, minCenterX), maxCenterX)

    let topPx = CGFloat(min(1, max(0, selTopNormY))) * vh
    let botPx = CGFloat(min(1, max(0, selBottomNormY))) * vh
    let minCenterY = margin + halfH
    let maxCenterY = max(minCenterY, vh - margin - halfH)

    let preferredAboveCenterY = topPx - gap - halfH
    let preferredBelowCenterY = botPx + handleClearance + halfH
    let rawCenterY: CGFloat
    if preferredAboveCenterY >= minCenterY {
        rawCenterY = preferredAboveCenterY
    } else if preferredBelowCenterY <= maxCenterY {
        rawCenterY = preferredBelowCenterY
    } else {
        rawCenterY = (vh - botPx) >= topPx ? maxCenterY : minCenterY
    }
    let clampedCenterY = min(max(rawCenterY, minCenterY), maxCenterY)
    return CGPoint(x: clampedCenterX, y: clampedCenterY)
}
