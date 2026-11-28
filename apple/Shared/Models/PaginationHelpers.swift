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
    observedSectionPages: [Int: Int],
    defaultBytesPerPage: Double
) -> [Int] {
    guard !sectionWeights.isEmpty else { return [] }
    let validObserved = observedSectionPages.filter { idx, pages in
        idx >= 0 && idx < sectionWeights.count && pages > 0
    }
    let multiPage = validObserved.filter { $0.value >= 2 }
    let nonTiny = validObserved.filter { Double(sectionWeights[$0.key]) >= defaultBytesPerPage }
    let calibrationSource = !multiPage.isEmpty ? multiPage : nonTiny

    let bytesPerPage: Double
    if !calibrationSource.isEmpty {
        let totalW = calibrationSource.reduce(0.0) { $0 + Double(max(Int64(1), sectionWeights[$1.key])) }
        let totalP = max(1.0, calibrationSource.reduce(0.0) { $0 + Double($1.value) })
        bytesPerPage = max(200.0, totalW / totalP)
    } else {
        bytesPerPage = max(200.0, defaultBytesPerPage)
    }

    return sectionWeights.indices.map { idx in
        if let observed = observedSectionPages[idx] {
            return max(1, observed)
        }
        return max(1, Int((Double(max(Int64(1), sectionWeights[idx])) / bytesPerPage).rounded()))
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
    let curTot = max(1, chapterPageTotal)
    let curPage = min(max(1, chapterPageCurrent), curTot)
    if sectionWeights.isEmpty {
        let frac = curTot <= 1 ? 0.0 : min(1.0, max(0.0, Double(curPage - 1) / Double(curTot - 1)))
        return WholeBookPagination(
            pageCurrent: curPage,
            pageTotal: curTot,
            remainingPages: max(0, curTot - curPage),
            overallFraction: frac
        )
    }
    let sec = min(max(0, currentSection), sectionWeights.count - 1)
    var merged = observedSectionPages
    merged[sec] = curTot
    let estPages = estimateSectionPageCounts(
        sectionWeights: sectionWeights,
        observedSectionPages: merged,
        defaultBytesPerPage: defaultBytesPerPage
    )
    let pagesBefore = (0..<sec).reduce(0) { $0 + estPages[$1] }
    let bookCurrent = max(1, pagesBefore + curPage)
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
    let clamped = min(1.0, max(0.0, targetFraction))
    guard !sectionWeights.isEmpty else { return (0, clamped) }
    let estPages = estimateSectionPageCounts(
        sectionWeights: sectionWeights,
        observedSectionPages: observedSectionPages,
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
