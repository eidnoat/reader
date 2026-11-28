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
        for i in toc.indices {
            guard let p = toc[i].page else { continue }
            if p <= pdfPageIndex { best = i }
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
    defaultBytesPerPage: Double = 1800.0
) -> WholeBookPagination {
    _ = observedSectionPages
    let curTot = max(1, chapterPageTotal)
    let curPage = min(max(1, chapterPageCurrent), curTot)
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
    defaultBytesPerPage: Double = 1800.0
) -> (sectionIndex: Int, localFraction: Double) {
    _ = observedSectionPages
    let clamped = min(1.0, max(0.0, targetFraction))
    guard !sectionWeights.isEmpty else { return (0, clamped) }
    let estPages = estimateSectionPageCounts(
        sectionWeights: sectionWeights,
        defaultBytesPerPage: defaultBytesPerPage
    )
    let totalPages = max(1, estPages.reduce(0, +))
    guard totalPages > 1 else { return (0, 0.0) }
    let targetPos = clamped * Double(totalPages - 1)
    var acc = 0
    for idx in estPages.indices {
        let count = max(1, estPages[idx])
        let end = acc + count
        if targetPos < Double(end) || idx == estPages.count - 1 {
            let localOffset = min(Double(max(0, count - 1)), max(0.0, targetPos - Double(acc)))
            let localFrac = count <= 1 ? 0.0 : min(1.0, max(0.0, localOffset / Double(count - 1)))
            return (idx, localFrac)
        }
        acc = end
    }
    return (sectionWeights.count - 1, 1.0)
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
