import Foundation
import QuartzCore
import SwiftUI
import WebKit

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct SelectionPayload: Equatable {
    let quote: String
    let startChar: Int
    let endChar: Int
    let readSnippet: String
    var sectionIndex: Int? = nil
    /// Renderer text around the selection, used to slice the full sentence in Rust.
    var contextText: String? = nil
    /// The selection's offset inside `contextText`.
    var contextStart: Int? = nil
    var contextEnd: Int? = nil
    /// Book the selection came from, so a cross-book source can be saved.
    var bookId: String? = nil
}

@MainActor
final class ReflowWebController: ObservableObject {
    weak var webView: WKWebView?
    weak var pager: ReflowWebPagerCoordinator?
    var bridgeReady: Bool = false
    @Published var bridgeReadyTick: Int = 0
    @Published var hasPaintedActiveSlot: Bool = false

    func attach(_ webView: WKWebView) {
        self.webView = webView
    }

    func attachPager(_ pager: ReflowWebPagerCoordinator) {
        self.pager = pager
    }

    func detach(_ webView: WKWebView) {
        if self.webView === webView {
            self.webView = nil
            self.bridgeReady = false
        }
    }

    func detachAll() {
        self.webView = nil
        self.pager = nil
        self.bridgeReady = false
    }

    func commitPendingTransitionIfNeeded() {
        pager?.commitPendingTransitionIfNeeded()
    }

    func nextPage() {
        if let pager, pager.requestPageTurn(1) { return }
        eval("window.ReaderBridge && window.ReaderBridge.nextPage()")
    }

    func prevPage() {
        if let pager, pager.requestPageTurn(-1) { return }
        eval("window.ReaderBridge && window.ReaderBridge.prevPage()")
    }

    func goToLastPage() {
        eval("window.ReaderBridge && window.ReaderBridge.goToLastPage()")
    }

    func goToFraction(_ fraction: Double) {
        eval("window.ReaderBridge && window.ReaderBridge.goToFraction(\(fraction))")
    }

    func goToAnchor(_ locator: String) {
        let q = jsQuote(locator)
        eval("window.ReaderBridge && window.ReaderBridge.goToAnchor(\(q))")
    }

    func initChapter(
        configJson: String,
        notes: [BookNoteDto],
        vocabLexiconJson: String = "[]",
        anchor: String?,
        searchQuery: String?,
        ttsSnippet: String? = nil,
        ttsAutoFollow: Bool = true
    ) {
        guard let webView else { return }
        initChapterOn(
            webView,
            configJson: configJson,
            notes: notes,
            vocabLexiconJson: vocabLexiconJson,
            anchor: anchor,
            searchQuery: searchQuery,
            ttsSnippet: ttsSnippet,
            ttsAutoFollow: ttsAutoFollow
        )
    }

    func initChapterOn(
        _ webView: WKWebView,
        configJson: String,
        notes: [BookNoteDto],
        vocabLexiconJson: String = "[]",
        anchor: String?,
        searchQuery: String?,
        ttsSnippet: String? = nil,
        ttsAutoFollow: Bool = true
    ) {
        let qCfg = jsQuote(configJson)
        let qNotes = jsQuote(encodeNotesJson(notes))
        let qAnchor = jsQuote(anchor ?? "")
        let qSearch = jsQuote(searchQuery ?? "")
        let qTts = jsQuote(ttsSnippet ?? "")
        let follow = ttsAutoFollow ? "true" : "false"
        evalOn(webView, "window.ReaderBridge && window.ReaderBridge.initChapter(\(qCfg), \(qNotes), \(qAnchor), \(qSearch), \(qTts), \(follow))")
        // Highlights are drawn inside initChapter, so vocab marks go after it.
        if vocabLexiconJson != "[]", !vocabLexiconJson.isEmpty {
            applyVocabMarksOn(webView, lexiconJson: vocabLexiconJson)
        }
    }

    func applySettingsJson(_ configJson: String) {
        guard let webView else { return }
        applySettingsJsonOn(webView, configJson: configJson)
    }

    func applySettingsJsonOn(_ webView: WKWebView, configJson: String) {
        let q = jsQuote(configJson)
        evalOn(webView, "window.ReaderBridge && window.ReaderBridge.applySettings(\(q))")
    }

    func renderHighlights(_ notes: [BookNoteDto]) {
        guard let webView else { return }
        renderHighlightsOn(webView, notes: notes)
    }

    func renderHighlightsOn(_ webView: WKWebView, notes: [BookNoteDto]) {
        let q = jsQuote(encodeNotesJson(notes))
        evalOn(webView, "window.ReaderBridge && window.ReaderBridge.renderHighlights(\(q))")
    }

    /// Applies vocabulary underlines. `lexiconJson` is the JSON array of
    /// `{lemma, depth, forms}` produced by the core lexicon call.
    func applyVocabMarks(_ lexiconJson: String) {
        guard let webView else { return }
        applyVocabMarksOn(webView, lexiconJson: lexiconJson)
    }

    func applyVocabMarksOn(_ webView: WKWebView, lexiconJson: String) {
        let q = jsQuote(lexiconJson)
        evalOn(webView, "window.ReaderBridge && window.ReaderBridge.applyVocabMarks(\(q))")
    }

    func clearVocabMarks() {
        eval("window.ReaderBridge && window.ReaderBridge.clearVocabMarks()")
    }

    func scrollToSearchQuery(_ query: String, nearOffset: Int = -1) {
        let q = jsQuote(query)
        eval("window.ReaderBridge && window.ReaderBridge.scrollToSearchQuery(\(q), \(nearOffset))")
    }

    func clearSelection() {
        eval("window.ReaderBridge && window.ReaderBridge.clearSelection()")
    }

    func clearSearchHighlight() {
        eval("window.ReaderBridge && window.ReaderBridge.clearSearchHighlight()")
    }

    func highlightTtsText(_ snippet: String, autoFollow: Bool) {
        let q = jsQuote(snippet)
        let follow = autoFollow ? "true" : "false"
        eval("window.ReaderBridge && window.ReaderBridge.highlightTtsText(\(q), \(follow))")
    }

    func clearTtsHighlight() {
        eval("window.ReaderBridge && window.ReaderBridge.clearTtsHighlight()")
    }

    func recoverInputState() {
        eval("window.ReaderBridge && window.ReaderBridge.recoverInputState()")
    }

    func macTrackpadDrag(dx: Double) {
        eval("window.ReaderBridge && window.ReaderBridge.macTrackpadDrag(\(dx))")
    }

    func macTrackpadEnd(velocityX: Double, cancelled: Bool) {
        let cancelFlag = cancelled ? "true" : "false"
        eval("window.ReaderBridge && window.ReaderBridge.macTrackpadEnd(\(velocityX), \(cancelFlag))")
    }

    func extractSelection(completion: @escaping (SelectionPayload?) -> Void) {
        guard let webView else {
            completion(nil)
            return
        }
        webView.evaluateJavaScript("window.ReaderBridge ? window.ReaderBridge.getSelectionJson() : ''") { result, _ in
            guard let jsonStr = result as? String,
                  !jsonStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let data = jsonStr.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let quote = (obj["quote"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !quote.isEmpty
            else {
                completion(nil)
                return
            }
            let start = (obj["startChar"] as? NSNumber)?.intValue ?? 0
            let end = (obj["endChar"] as? NSNumber)?.intValue ?? 0
            let rawSnippet = (obj["readSnippet"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let contextText = (obj["contextText"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let contextStart = (obj["contextStart"] as? NSNumber)?.intValue
            let contextEnd = (obj["contextEnd"] as? NSNumber)?.intValue
            completion(
                SelectionPayload(
                    quote: quote,
                    startChar: start,
                    endChar: end,
                    readSnippet: rawSnippet.isEmpty ? quote : rawSnippet,
                    sectionIndex: self.activeSlot.sectionIndex >= 0 ? self.activeSlot.sectionIndex : nil,
                    contextText: contextText,
                    contextStart: contextStart,
                    contextEnd: contextEnd
                )
            )
        }
    }

    func getVisibleAnchorSnippet(completion: @escaping (String) -> Void) {
        guard let webView else {
            completion("")
            return
        }
        webView.evaluateJavaScript("window.ReaderBridge ? window.ReaderBridge.getVisibleAnchorSnippet() : ''") { result, _ in
            completion((result as? String) ?? "")
        }
    }

    func evalOn(_ webView: WKWebView, _ script: String) {
        DispatchQueue.main.async { [weak webView] in
            webView?.evaluateJavaScript(script, completionHandler: nil)
        }
    }

    private func eval(_ script: String) {
        guard let webView else { return }
        evalOn(webView, script)
    }

    func encodeNotesJson(_ notes: [BookNoteDto]) -> String {
        let list: [[String: Any]] = notes.compactMap { n in
            guard n.locator.hasPrefix("range:") else { return nil }
            return [
                "noteId": n.noteId,
                "locator": n.locator,
                "color": n.color,
                "style": n.style,
            ]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: list, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8)
        else { return "[]" }
        return str
    }

    func jsQuote(_ str: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [str]),
              var s = String(data: data, encoding: .utf8),
              s.count >= 2
        else { return "\"\"" }
        s.removeFirst()
        s.removeLast()
        return s
    }
}

private let readerLocalScheme = "reader"
private let readerLocalHost = "reader.local"

fileprivate struct SlotBootPayload: Sendable {
    let bootId: Int
    let configJson: String
    let notesJson: String
    let anchor: String
    let searchQuery: String
    let ttsSnippet: String
    let ttsAutoFollow: Bool
    let useBuiltinWenKai: Bool
}

final class ReaderSchemeHandler: NSObject, WKURLSchemeHandler {
    private static func loadResourceData(
        forResource name: String,
        withExtension ext: String,
        subdirectory: String
    ) -> Data? {
        guard let bundleUrl = Bundle.main.url(
            forResource: name,
            withExtension: ext,
            subdirectory: subdirectory
        ) else { return nil }
        return try? Data(contentsOf: bundleUrl)
    }

    private static let cachedBridgeCss: Data? = loadResourceData(
        forResource: "bridge",
        withExtension: "css",
        subdirectory: "reader_bridge"
    )
    private static let cachedBridgeJs: Data? = loadResourceData(
        forResource: "bridge",
        withExtension: "js",
        subdirectory: "reader_bridge"
    )
    private static let cachedMeasureHtml: Data? = loadResourceData(
        forResource: "measure",
        withExtension: "html",
        subdirectory: "reader_bridge"
    )
    private static let cachedWenKaiCss: Data? = loadResourceData(
        forResource: "lxgw-wenkai",
        withExtension: "css",
        subdirectory: "reader_bridge/fonts"
    )

    private static let viewportMetaRegex = try? NSRegularExpression(
        pattern: "<meta\\b[^>]*name\\s*=\\s*[\"']viewport[\"'][^>]*>",
        options: [.caseInsensitive]
    )
    private static let headCloseRegex = try? NSRegularExpression(
        pattern: "</head\\s*>",
        options: [.caseInsensitive]
    )
    private static let bodyOpenRegex = try? NSRegularExpression(
        pattern: "<body\\b",
        options: [.caseInsensitive]
    )
    private static let doctypeRegex = try? NSRegularExpression(
        pattern: "<!DOCTYPE[^>]*>",
        options: [.caseInsensitive]
    )
    private static let bodyCloseRegex = try? NSRegularExpression(
        pattern: "</body\\s*>",
        options: [.caseInsensitive]
    )

    private let lock = NSLock()
    private var activeTasks = Set<ObjectIdentifier>()
    private var bootPayloadsByUrl: [String: SlotBootPayload] = [:]
    private var bootPayloadOrder: [String] = []
    private let maxCachedBootPayloads = 12
    private var isCancelled = false

    func cancelAll() {
        lock.lock()
        isCancelled = true
        activeTasks.removeAll()
        bootPayloadsByUrl.removeAll()
        bootPayloadOrder.removeAll()
        lock.unlock()
    }

    fileprivate func setBootPayload(_ payload: SlotBootPayload, for urlString: String) {
        lock.lock()
        bootPayloadsByUrl[urlString] = payload
        bootPayloadOrder.removeAll { $0 == urlString }
        bootPayloadOrder.append(urlString)
        while bootPayloadOrder.count > maxCachedBootPayloads {
            let evicted = bootPayloadOrder.removeFirst()
            bootPayloadsByUrl.removeValue(forKey: evicted)
        }
        lock.unlock()
    }

    private func bootPayload(for urlString: String) -> SlotBootPayload? {
        lock.lock()
        defer { lock.unlock() }
        return bootPayloadsByUrl[urlString]
    }

    var bookId: String = ""
    var bookTitle: String = ""
    var chineseMode: String = "none"
    var paletteBgHex: String = "#F6EFE1"
    var paletteFgHex: String = "#3A2E21"

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let taskId = ObjectIdentifier(urlSchemeTask)
        lock.lock()
        if isCancelled {
            lock.unlock()
            return
        }
        activeTasks.insert(taskId)
        lock.unlock()

        let currentBookId = bookId
        let currentBookTitle = bookTitle
        let currentChinese = chineseMode
        let bgHex = paletteBgHex
        let fgHex = paletteFgHex
        let url = urlSchemeTask.request.url

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let result = await self.resolveRequest(
                url: url,
                bookId: currentBookId,
                bookTitle: currentBookTitle,
                chineseMode: currentChinese,
                bgHex: bgHex,
                fgHex: fgHex
            )

            guard self.isActive(taskId) else { return }

            await MainActor.run {
                guard self.consumeActive(taskId), let url else { return }
                let isText = result.mimeType.hasPrefix("text/")
                    || result.mimeType == "application/javascript"
                    || result.mimeType == "application/xhtml+xml"
                let contentType = isText ? "\(result.mimeType); charset=utf-8" : result.mimeType
                let isImmutableAsset = (
                    url.path.hasPrefix("/bridge/")
                        && url.path != "/bridge/bridge.css"
                        && url.path != "/bridge/bridge.js"
                )
                    || url.path.hasPrefix("/assets/font/")
                    || url.path.hasPrefix("/assets/texture/")
                let cacheControl = isImmutableAsset
                    ? "public, max-age=31536000, immutable"
                    : "no-store"
                let headers: [String: String] = [
                    "Content-Type": contentType,
                    "Content-Length": "\(result.data.count)",
                    "Cache-Control": cacheControl,
                    "Access-Control-Allow-Origin": "*",
                ]
                if let resp = HTTPURLResponse(url: url, statusCode: result.statusCode, httpVersion: "HTTP/1.1", headerFields: headers) {
                    urlSchemeTask.didReceive(resp)
                    urlSchemeTask.didReceive(result.data)
                    urlSchemeTask.didFinish()
                } else {
                    urlSchemeTask.didFailWithError(URLError(.cannotLoadFromNetwork))
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        lock.lock()
        activeTasks.remove(ObjectIdentifier(urlSchemeTask))
        lock.unlock()
    }

    private func isActive(_ taskId: ObjectIdentifier) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !isCancelled && activeTasks.contains(taskId)
    }

    private func consumeActive(_ taskId: ObjectIdentifier) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isCancelled else { return false }
        return activeTasks.remove(taskId) != nil
    }

    private func resolveRequest(
        url: URL?,
        bookId: String,
        bookTitle: String,
        chineseMode: String,
        bgHex: String,
        fgHex: String
    ) async -> (statusCode: Int, mimeType: String, data: Data) {
        guard let url, url.host == readerLocalHost else {
            return (403, "text/plain", Data())
        }
        let path = url.path

        do {
            if path == "/bridge/bridge.css" {
                if let data = Self.cachedBridgeCss ?? Self.loadResourceData(
                    forResource: "bridge",
                    withExtension: "css",
                    subdirectory: "reader_bridge"
                ) {
                    return (200, "text/css", data)
                }
                return (404, "text/plain", Data())
            }
            if path == "/bridge/bridge.js" {
                if let data = Self.cachedBridgeJs ?? Self.loadResourceData(
                    forResource: "bridge",
                    withExtension: "js",
                    subdirectory: "reader_bridge"
                ) {
                    return (200, "application/javascript", data)
                }
                return (404, "text/plain", Data())
            }
            if path == "/bridge/measure.html" {
                if let data = Self.cachedMeasureHtml ?? Self.loadResourceData(
                    forResource: "measure",
                    withExtension: "html",
                    subdirectory: "reader_bridge"
                ) {
                    return (200, "text/html", data)
                }
                return (404, "text/plain", Data())
            }
            if path == "/bridge/fonts/lxgw-wenkai.css" {
                if let data = Self.cachedWenKaiCss ?? Self.loadResourceData(
                    forResource: "lxgw-wenkai",
                    withExtension: "css",
                    subdirectory: "reader_bridge/fonts"
                ) {
                    return (200, "text/css", data)
                }
                return (404, "text/plain", Data())
            }
            let wenkaiPrefix = "/bridge/fonts/lxgw-wenkai/"
            if path.hasPrefix(wenkaiPrefix) {
                let filename = String(path.dropFirst(wenkaiPrefix.count))
                if filename.hasSuffix(".woff2"),
                   !filename.contains("/"),
                   !filename.contains(".."),
                   filename.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-") })
                {
                    let stem = String(filename.dropLast(".woff2".count))
                    if let bundleUrl = Bundle.main.url(
                        forResource: stem,
                        withExtension: "woff2",
                        subdirectory: "reader_bridge/fonts/lxgw-wenkai"
                    ), let data = try? Data(contentsOf: bundleUrl, options: .mappedIfSafe) {
                        return (200, "font/woff2", data)
                    }
                }
                return (404, "text/plain", Data())
            }

            let engine = try ReaderEngineHolder.shared.engine()

            if path.hasPrefix("/assets/font/") || path.hasPrefix("/assets/texture/") {
                let assetId = (path as NSString).lastPathComponent
                let res = try await engine.readCustomAssetBytes(assetId: assetId)
                return (200, res.mimeType, res.bytes)
            }

            let isMeasureRequest = url.query?.contains("measure=1") == true
            let boot = isMeasureRequest ? nil : bootPayload(for: url.absoluteString)

            let txtPrefix = "/book/\(bookId)/txt/"
            if path.hasPrefix(txtPrefix) {
                let rawIdx = String(path.dropFirst(txtPrefix.count)).replacingOccurrences(of: ".html", with: "")
                let chapterIdx = UInt32(rawIdx) ?? 0
                let article = try await engine.getTxtChapterXhtmlWithConv(
                    bookId: bookId,
                    chapterIndex: chapterIdx,
                    chineseMode: chineseMode
                )
                let html = Self.wrapTxtXhtml(
                    title: bookTitle,
                    article: article,
                    bgHex: bgHex,
                    fgHex: fgHex,
                    boot: boot
                )
                return (200, "text/html", Data(html.utf8))
            }

            let epubPrefix = "/book/\(bookId)/epub/"
            if path.hasPrefix(epubPrefix) {
                let encodedHref = String(path.dropFirst(epubPrefix.count))
                let relHref = encodedHref.removingPercentEncoding ?? encodedHref
                let res = try await engine.readEpubResourceWithConv(
                    bookId: bookId,
                    href: relHref,
                    chineseMode: chineseMode
                )
                let isHtml = res.mimeType == "application/xhtml+xml" || res.mimeType == "text/html"
                let isMainDoc = url.query?.contains("reader_frame=1") == true
                if isHtml && isMainDoc {
                    let rawStr = String(decoding: res.bytes, as: UTF8.self)
                    let injected = Self.injectBridgeIntoEpubHtml(
                        rawStr,
                        bgHex: bgHex,
                        fgHex: fgHex,
                        boot: boot
                    )
                    return (200, "text/html", Data(injected.utf8))
                }
                return (200, res.mimeType, res.bytes)
            }

            return (404, "text/plain", Data())
        } catch {
            let msg = "<html><body><pre>\(error.localizedDescription)</pre></body></html>"
            return (200, "text/html", Data(msg.utf8))
        }
    }

    private static func safeHex(_ raw: String, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#"), trimmed.count == 7 || trimmed.count == 9 else { return fallback }
        return trimmed
    }

    private static func bootStyleTag(bgHex: String, fgHex: String, useBuiltinWenKai: Bool) -> String {
        let bg = safeHex(bgHex, fallback: "#F6EFE1")
        let fg = safeHex(fgHex, fallback: "#3A2E21")
        let fontLink = useBuiltinWenKai
            ? "<link id=\"reader-builtin-font-link\" rel=\"stylesheet\" href=\"\(readerLocalScheme)://\(readerLocalHost)/bridge/fonts/lxgw-wenkai.css\"/>"
            : ""
        let fontVar = useBuiltinWenKai
            ? "--reader-font-family:'LXGWWenKai','Songti SC','Noto Serif CJK SC',Georgia,serif;"
            : ""
        return "\(fontLink)<style id=\"reader-boot-style\">:root{--reader-bg:\(bg);--reader-fg:\(fg);--reader-accent:\(fg);\(fontVar)}html,body{background-color:transparent !important;color:\(fg) !important;}body{opacity:0 !important;}</style>"
    }

    private static func bootDataScriptTag(_ boot: SlotBootPayload?) -> String {
        guard let boot else { return "" }
        let dict: [String: Any] = [
            "bootId": boot.bootId,
            "configJson": boot.configJson,
            "notesJson": boot.notesJson,
            "anchor": boot.anchor,
            "searchQuery": boot.searchQuery,
            "ttsSnippet": boot.ttsSnippet,
            "ttsAutoFollow": boot.ttsAutoFollow,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: []),
              let rawJson = String(data: data, encoding: .utf8)
        else { return "" }
        let safeJson = rawJson
            .replacingOccurrences(of: "<", with: "\\u003c")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        return "<script id=\"reader-boot-data\" type=\"application/json\">\(safeJson)</script>"
    }

    private static func firstRegexMatchRange(_ regex: NSRegularExpression?, in text: String) -> Range<String.Index>? {
        guard let regex else { return nil }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: nsRange) else { return nil }
        return Range(match.range, in: text)
    }

    private static func wrapTxtXhtml(
        title: String,
        article: String,
        bgHex: String,
        fgHex: String,
        boot: SlotBootPayload?
    ) -> String {
        let safeTitle = title.replacingOccurrences(of: "<", with: "&lt;")
        let styleTag = bootStyleTag(bgHex: bgHex, fgHex: fgHex, useBuiltinWenKai: boot?.useBuiltinWenKai == true)
        let bootTag = bootDataScriptTag(boot)
        return """
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head>
        <meta charset="utf-8"/>
        <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no"/>
        <title>\(safeTitle)</title>
        <link rel="stylesheet" href="\(readerLocalScheme)://\(readerLocalHost)/bridge/bridge.css"/>
        \(styleTag)
        </head>
        <body>
        \(article)
        \(bootTag)<script src="\(readerLocalScheme)://\(readerLocalHost)/bridge/bridge.js"></script>
        </body>
        </html>
        """
    }

    private static func injectBridgeIntoEpubHtml(
        _ rawHtml: String,
        bgHex: String,
        fgHex: String,
        boot: SlotBootPayload?
    ) -> String {
        let styleTag = bootStyleTag(bgHex: bgHex, fgHex: fgHex, useBuiltinWenKai: boot?.useBuiltinWenKai == true)
        let headInject = "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no\"/><link rel=\"stylesheet\" href=\"\(readerLocalScheme)://\(readerLocalHost)/bridge/bridge.css\"/>\(styleTag)"
        let jsTag = "\(bootDataScriptTag(boot))<script src=\"\(readerLocalScheme)://\(readerLocalHost)/bridge/bridge.js\"></script>"
        var html = rawHtml
        if let viewportRegex = Self.viewportMetaRegex {
            let nsRange = NSRange(html.startIndex..<html.endIndex, in: html)
            html = viewportRegex.stringByReplacingMatches(in: html, options: [], range: nsRange, withTemplate: "")
        }
        if let headRange = firstRegexMatchRange(Self.headCloseRegex, in: html) {
            html.insert(contentsOf: headInject, at: headRange.lowerBound)
        } else if let bodyOpen = firstRegexMatchRange(Self.bodyOpenRegex, in: html) {
            html.insert(contentsOf: headInject, at: bodyOpen.lowerBound)
        } else if let doctype = firstRegexMatchRange(Self.doctypeRegex, in: html) {
            html.insert(contentsOf: headInject, at: doctype.upperBound)
        } else {
            html = headInject + html
        }
        let fullNsRange = NSRange(html.startIndex..<html.endIndex, in: html)
        if let lastBodyMatch = Self.bodyCloseRegex?.matches(in: html, range: fullNsRange).last,
           let bodyRange = Range(lastBodyMatch.range, in: html)
        {
            html.insert(contentsOf: jsTag, at: bodyRange.lowerBound)
        } else {
            html += jsTag
        }
        return html
    }
}

#if os(iOS)
private func platformThemeColor(hex: String) -> UIColor {
    let rgb = parseRgbHex(hex) ?? (Float(0xF6) / 255.0, Float(0xEF) / 255.0, Float(0xE1) / 255.0)
    return UIColor(red: CGFloat(rgb.r), green: CGFloat(rgb.g), blue: CGFloat(rgb.b), alpha: 1.0)
}

private final class ReaderPlatformWebView: WKWebView {
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        // Custom JS selection + SelectionActionPill replace all native iOS edit/learn actions.
        return false
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .context else { return }
        builder.remove(menu: .learn)
        builder.remove(menu: .speech)
        builder.remove(menu: .lookup)
        builder.remove(menu: .share)
        builder.remove(menu: .replace)
        builder.remove(menu: .standardEdit)
        builder.remove(menu: .format)
        builder.remove(menu: .find)
        if #available(iOS 17.0, *) {
            builder.remove(menu: .autoFill)
        }
        builder.replaceChildren(ofMenu: .root) { _ in [] }
    }
}

private typealias PlatformSlotWebView = ReaderPlatformWebView

@MainActor
private final class DisplayLinkProxy: NSObject {
    weak var owner: ReflowWebPagerCoordinator?

    init(owner: ReflowWebPagerCoordinator) {
        self.owner = owner
    }

    @objc func tick(_ link: CADisplayLink) {
        owner?.stepTransitionAnimation()
    }
}

@MainActor
final class ReflowPagerUIView: UIView, UIGestureRecognizerDelegate {
    weak var coordinator: ReflowWebPagerCoordinator?
    private lazy var boundaryPanGesture: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleBoundaryPan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.delegate = self
        return pan
    }()

    /// Non-cancelling pan gesture that blocks ancestor modal zoom-dismiss gestures on iOS 18+/26
    /// while letting WKWebView handle in-chapter swipes, scrolling, and text selection uninterrupted.
    private lazy var dismissGuardPanGesture: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleDismissGuardPan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.delegate = self
        return pan
    }()

    /// Non-cancelling tap gesture that detects taps inside an active text selection even when
    /// WKContentView's internal UITextInteraction consumes DOM touch events.
    private lazy var selectionRetapGesture: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleSelectionRetap(_:)))
        tap.numberOfTapsRequired = 1
        tap.numberOfTouchesRequired = 1
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        tap.delegate = self
        return tap
    }()

    private var lastBoundsSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        addGestureRecognizer(boundaryPanGesture)
        addGestureRecognizer(dismissGuardPanGesture)
        addGestureRecognizer(selectionRetapGesture)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let sizeChanged = bounds.size != lastBoundsSize
        lastBoundsSize = bounds.size
        coordinator?.handleContainerLayout(sizeChanged: sizeChanged)
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === boundaryPanGesture {
            return coordinator?.canBeginIosBoundaryPan(boundaryPanGesture, in: self) ?? false
        }
        if gestureRecognizer === dismissGuardPanGesture {
            return coordinator?.canBeginIosDismissGuardPan(dismissGuardPanGesture, in: self) ?? false
        }
        if gestureRecognizer === selectionRetapGesture {
            return coordinator?.canBeginIosSelectionRetap() ?? false
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        if gestureRecognizer === boundaryPanGesture {
            // Exclusively own boundary swipes so WKWebView receives touchcancel (preventing
            // duplicate JS + native chapter turns) and ancestor zoom-dismiss pan is blocked.
            return false
        }
        if gestureRecognizer === dismissGuardPanGesture {
            guard otherGestureRecognizer !== boundaryPanGesture else { return false }
            return otherGestureRecognizer.view?.isDescendant(of: self) ?? false
        }
        if gestureRecognizer === selectionRetapGesture {
            return otherGestureRecognizer !== boundaryPanGesture
        }
        return false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard gestureRecognizer === boundaryPanGesture || gestureRecognizer === dismissGuardPanGesture else {
            return false
        }
        guard otherGestureRecognizer is UIPanGestureRecognizer,
              let otherView = otherGestureRecognizer.view,
              !otherView.isDescendant(of: self)
        else {
            return false
        }
        return true
    }

    @objc private func handleBoundaryPan(_ pan: UIPanGestureRecognizer) {
        coordinator?.handleIosBoundaryPan(pan, in: self)
    }

    @objc private func handleDismissGuardPan(_ pan: UIPanGestureRecognizer) {
        // Intentionally no-op: recognizing this non-cancelling pan causes ancestor modal
        // zoom-dismiss pan gestures to fail without cancelling WKWebView's touch stream.
    }

    @objc private func handleSelectionRetap(_ tap: UITapGestureRecognizer) {
        guard tap.state == .ended else { return }
        coordinator?.handleIosSelectionRetap(tap)
    }
}
#else
private func platformThemeColor(hex: String) -> NSColor {
    let rgb = parseRgbHex(hex) ?? (Float(0xF6) / 255.0, Float(0xEF) / 255.0, Float(0xE1) / 255.0)
    return NSColor(srgbRed: CGFloat(rgb.r), green: CGFloat(rgb.g), blue: CGFloat(rgb.b), alpha: 1.0)
}

private final class ReaderMacWebView: WKWebView {
    enum ScrollAxis {
        case undecided
        case horizontal
        case vertical
    }

    var isPaginated: Bool = true
    var isActiveSlot: Bool = true
    weak var webController: ReflowWebController?
    weak var pagerCoordinator: ReflowWebPagerCoordinator?

    private var gestureAxis: ScrollAxis = .undecided
    private var accumX: CGFloat = 0
    private var accumY: CGFloat = 0
    private var verticalCommitted: Bool = false
    private var pagerClaimedHorizontal: Bool = false
    private var lastDeltaTime: TimeInterval = 0
    private var velocityX: CGFloat = 0
    private var lastWheelFlipTime: TimeInterval = 0

    override var acceptsFirstResponder: Bool {
        isActiveSlot && super.acceptsFirstResponder
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isActiveSlot ? super.hitTest(point) : nil
    }

    override func mouseDown(with event: NSEvent) {
        if let win = window {
            if !(NSApp?.isActive ?? true) {
                NSApp?.activate(ignoringOtherApps: true)
            }
            if !win.isKeyWindow && MacWindowMonitorHub.shared.canPromoteReaderWindowToKey(win) {
                win.makeKeyAndOrderFront(nil)
            }
            if win.firstResponder !== self {
                win.makeFirstResponder(self)
            }
        }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if MacWindowMonitorHub.shared.dispatchKeyDown(event) == nil {
            return
        }
        super.keyDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        if let coord = pagerCoordinator, coord.handleMacRightClick(event: event, in: self) {
            return
        }
        super.rightMouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        // Handle Ctrl+Click as right-click when text is selected, and suppress native WKWebView menu.
        if event.type == .leftMouseDown && event.modifierFlags.contains(.control),
           let coord = pagerCoordinator
        {
            _ = coord.handleMacRightClick(event: event, in: self)
        }
        return nil
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        menu.removeAllItems()
    }

    override func scrollWheel(with event: NSEvent) {
        guard isPaginated else {
            if !event.momentumPhase.isEmpty,
               let coord = pagerCoordinator,
               CACurrentMediaTime() < coord.suppressScrollMomentumUntil
            {
                return
            }
            super.scrollWheel(with: event)
            return
        }

        if event.hasPreciseScrollingDeltas && (!event.phase.isEmpty || !event.momentumPhase.isEmpty) {
            // Ignore OS momentum tail so a single swipe turns at most one page.
            if !event.momentumPhase.isEmpty {
                return
            }

            if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
                gestureAxis = .undecided
                accumX = 0
                accumY = 0
                verticalCommitted = false
                pagerClaimedHorizontal = false
                velocityX = 0
                lastDeltaTime = event.timestamp
            }

            let isEnded = event.phase.contains(.ended) || event.phase.contains(.cancelled)
            if !isEnded && (event.phase.contains(.changed) || event.phase.contains(.began)) {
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
                        if pagerClaimedHorizontal {
                            _ = pagerCoordinator?.handleMacHorizontalTrackpadDrag(
                                accumX: accumX,
                                velocityX: velocityX,
                                timestamp: event.timestamp
                            )
                        } else if pagerCoordinator?.handleMacHorizontalTrackpadDrag(
                            accumX: accumX,
                            velocityX: velocityX,
                            timestamp: event.timestamp
                        ) == true {
                            pagerClaimedHorizontal = true
                        } else {
                            webController?.macTrackpadDrag(dx: Double(accumX))
                        }
                    } else if gestureAxis == .vertical && !verticalCommitted && abs(accumY) >= 48 {
                        verticalCommitted = true
                        pagerCoordinator?.notifyUserNavigate()
                        if accumY < 0 {
                            webController?.nextPage()
                        } else {
                            webController?.prevPage()
                        }
                    }
                }
            }

            if isEnded {
                if gestureAxis == .horizontal {
                    if pagerClaimedHorizontal {
                        pagerCoordinator?.handleMacHorizontalTrackpadEnd(
                            accumX: accumX,
                            velocityX: velocityX,
                            cancelled: event.phase.contains(.cancelled),
                            timestamp: event.timestamp
                        )
                    } else {
                        webController?.macTrackpadEnd(
                            velocityX: Double(velocityX),
                            cancelled: event.phase.contains(.cancelled)
                        )
                    }
                }
                gestureAxis = .undecided
                accumX = 0
                accumY = 0
                verticalCommitted = false
                pagerClaimedHorizontal = false
                velocityX = 0
            }
            return
        }

        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            ? event.scrollingDeltaX
            : event.scrollingDeltaY
        guard abs(delta) >= 0.5 else { return }
        guard event.timestamp - lastWheelFlipTime >= 0.16 else { return }
        lastWheelFlipTime = event.timestamp
        pagerCoordinator?.notifyUserNavigate()
        if delta < 0 {
            webController?.nextPage()
        } else {
            webController?.prevPage()
        }
    }
}

private final class MeasurerMacWebView: WKWebView {
    override var acceptsFirstResponder: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private typealias PlatformSlotWebView = ReaderMacWebView

@MainActor
final class ReflowPagerNSView: NSView {
    weak var coordinator: ReflowWebPagerCoordinator?
    private var lastBoundsSize: CGSize = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        let sizeChanged = bounds.size != lastBoundsSize
        lastBoundsSize = bounds.size
        coordinator?.handleContainerLayout(sizeChanged: sizeChanged)
    }
}
#endif

@MainActor
fileprivate final class WebViewSlot {
    let webView: PlatformSlotWebView
    var sectionIndex: Int = -1
    var loadedUrl: String = ""
    var isReady: Bool = false
    var isPainted: Bool = false
    var pageCur: Int = 1
    var pageTotal: Int = 1
    var fraction: Double = 0.0
    var locator: String = "char:0"
    var initialAnchor: String = "char:0"
    var appliedConfig: String = ""
    var appliedNotesJson: String = ""
    /// Last lexicon pushed to this slot, so redundant re-applies are skipped.
    var appliedVocabJson: String = ""
    var bootId: Int = 0
    var bootedConfig: String = ""
    var bootedNotesJson: String = ""
    var bootedAnchor: String = ""
    var bootedSearchQuery: String = ""
    var bootedTtsSnippet: String = ""

    init(webView: PlatformSlotWebView) {
        self.webView = webView
    }
}

@MainActor
private final class SlotScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var coordinator: ReflowWebPagerCoordinator?
    weak var slot: WebViewSlot?

    init(coordinator: ReflowWebPagerCoordinator, slot: WebViewSlot) {
        self.coordinator = coordinator
        self.slot = slot
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let coordinator, let slot else { return }
        coordinator.handleScriptMessage(from: slot, message: message)
    }
}

@MainActor
private final class MeasurerScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var coordinator: ReflowWebPagerCoordinator?

    init(coordinator: ReflowWebPagerCoordinator) {
        self.coordinator = coordinator
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        coordinator?.handleMeasurerMessage(message)
    }
}

@MainActor
final class ReflowWebPagerCoordinator: NSObject, WKNavigationDelegate {
    let controller: ReflowWebController
    let schemeHandler = ReaderSchemeHandler()
    /// Marker lexicon JSON pushed from the view model.
    var vocabLexiconJson: String = "[]"

    #if os(iOS)
    weak var containerView: ReflowPagerUIView?
    private var displayLink: CADisplayLink?
    private var displayLinkProxy: DisplayLinkProxy?
    #else
    weak var containerView: ReflowPagerNSView?
    private var animationTimer: Timer?
    #endif

    private var prevSlot: WebViewSlot?
    private var activeSlot: WebViewSlot!
    private var nextSlot: WebViewSlot?
    private var measurerWebView: WKWebView?
    private var lastActivePageCur: Int = 1
    private var activePageMovingBackward: Bool = false
    private var measurerLoaded: Bool = false
    private var measurerReady: Bool = false
    private var activePaginationLayoutKey: String = ""
    private var paginationJobCounter: Int = 0
    private var bootSeqCounter: Int = 0
    private var pendingMeasureWorkItem: DispatchWorkItem?
    private var queuedMeasureJob: (jobId: Int, layoutKey: String, urlsJson: String)?
    private var destroyed: Bool = false

    // Dynamic state synced from SwiftUI
    private var bookId: String = ""
    private var bookTitle: String = ""
    private var format: String = "EPUB"
    private var epubSpine: [String] = []
    private var totalSections: Int = 1
    private var chineseMode: String = "none"
    private var contentRevision: Int = 0
    private var bgHex: String = "#F6EFE1"
    private var fgHex: String = "#3A2E21"
    private var configJson: String = "{}"
    private var notes: [BookNoteDto] = []
    private var pendingAnchor: String? = nil
    private var pendingSearchQuery: String? = nil
    private var lastDispatchedAnchor: String? = nil
    private var lastDispatchedSearch: String? = nil
    private var activeTtsText: String? = nil
    private var ttsAutoFollow: Bool = true
    private var hasTextSelection: Bool = false
    private var isHorizontalPaginated: Bool = true
    private var animatePageTurn: Bool = true

    // Callbacks pushed from SwiftUI
    private var onTap: (Float, Float) -> Void = { _, _ in }
    private var onChapterBoundary: (Int) -> Void = { _ in }
    private var onSeamlessChapterTransition: (Int, Int, Int, Double, String) -> Void = { _, _, _, _, _ in }
    private var onPositionChanged: (Int, Int, Double, String) -> Void = { _, _, _, _ in }
    private var onSelectionChanged: (Bool, Float, Float, Float) -> Void = { _, _, _, _ in }
    private var onSelectionMenuRequested: (Float, Float, Float) -> Void = { _, _, _ in }
    private var onSelectionMenuDismissed: () -> Void = {}
    private var onSelectionContextMenu: (Float, Float) -> Void = { _, _ in }
    private var onHighlightTap: (String) -> Void = { _ in }
    private var onVocabTap: (String) -> Void = { _ in }
    private var onImageTap: (String) -> Void = { _ in }
    private var onFootnoteTap: (String, String, Float, Float, Float) -> Void = { _, _, _, _, _ in }
    private var onInternalLink: (String) -> Void = { _ in }
    private var onAnchorApplied: () -> Void = {}
    private var onSearchHighlightApplied: () -> Void = {}
    private var onExactPaginationPending: (String) -> Void = { _ in }
    private var onExactPaginationReady: (String, [Int]) -> Void = { _, _ in }
    private var onUserNavigate: () -> Void = {}
    private var onTtsMarkVisible: () -> Void = {}
    var suppressScrollMomentumUntil: TimeInterval = 0

    func notifyUserNavigate() {
        onUserNavigate()
    }

    #if os(macOS)
    func handleMacRightClick(event: NSEvent, in view: NSView) -> Bool {
        guard hasTextSelection else { return false }
        let pt = view.convert(event.locationInWindow, from: nil)
        let w = max(1.0, view.bounds.width)
        let h = max(1.0, view.bounds.height)
        let nx = Float(min(1.0, max(0.0, pt.x / w)))
        let rawY = view.isFlipped ? pt.y : (h - pt.y)
        let ny = Float(min(1.0, max(0.0, rawY / h)))
        onSelectionContextMenu(nx, ny)
        return true
    }
    #endif

    // Cross-chapter drag & animation state
    private var isDraggingBoundary: Bool = false
    private var dragDir: Int = 0
    private var dragStartTime: TimeInterval = 0
    private var currentTransitionTx: CGFloat = 0

    private var isAnimatingTransition: Bool = false
    private var animDir: Int = 0
    private var animCommitted: Bool = false
    private var animFromTx: CGFloat = 0
    private var animToTx: CGFloat = 0
    private var animStartTime: TimeInterval = 0
    private var animDuration: TimeInterval = 0
    private var lastChapterCommitTime: TimeInterval = 0
    private var preloadScheduled: Bool = false
    private var pendingInitialLoad: (sectionIndex: Int, urlString: String, anchor: String)? = nil

    init(controller: ReflowWebController) {
        self.controller = controller
        super.init()
    }

    #if os(iOS)
    func attachContainer(_ container: ReflowPagerUIView, initialBgHex: String) {
        self.containerView = container
        self.bgHex = initialBgHex
        container.coordinator = self
        container.backgroundColor = .clear
        setupSlotsIfNeeded()
    }
    #else
    func attachContainer(_ container: ReflowPagerNSView, initialBgHex: String) {
        self.containerView = container
        self.bgHex = initialBgHex
        container.coordinator = self
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor
        setupSlotsIfNeeded()
    }
    #endif

    private func setupSlotsIfNeeded() {
        guard activeSlot == nil, let container = containerView else { return }
        activeSlot = createSlot()
        container.addSubview(activeSlot.webView)
        controller.attachPager(self)
        controller.attach(activeSlot.webView)
        setIdleLayout()
    }

    private func teardownMeasurerWebView() {
        guard let mwv = measurerWebView else {
            measurerLoaded = false
            measurerReady = false
            return
        }
        measurerWebView = nil
        measurerLoaded = false
        measurerReady = false
        mwv.stopLoading()
        mwv.loadHTMLString("", baseURL: nil)
        mwv.navigationDelegate = nil
        mwv.uiDelegate = nil
        mwv.configuration.userContentController.removeScriptMessageHandler(forName: "readerMeasurer")
        mwv.removeFromSuperview()
    }

    private func ensureNeighborSlot(dir: Int) -> WebViewSlot {
        if dir > 0, let existing = nextSlot {
            return existing
        }
        if dir < 0, let existing = prevSlot {
            return existing
        }
        let slot = createSlot()
        let b = containerView?.bounds ?? .zero
        let offscreenX = max(1, b.width)
        let tx: CGFloat = (dir > 0) ? offscreenX : -offscreenX
        #if os(iOS)
        slot.webView.frame = b
        if b.width > 0 {
            slot.webView.transform = CGAffineTransform(translationX: tx, y: 0)
        }
        slot.webView.isUserInteractionEnabled = false
        slot.webView.accessibilityElementsHidden = true
        if let container = containerView {
            if let activeView = activeSlot?.webView, activeView.superview === container {
                container.insertSubview(slot.webView, belowSubview: activeView)
            } else {
                container.addSubview(slot.webView)
            }
        }
        #else
        slot.webView.isActiveSlot = false
        slot.webView.frame = b.width > 0 ? CGRect(x: tx, y: 0, width: b.width, height: b.height) : b
        slot.webView.isPaginated = isHorizontalPaginated
        if let container = containerView {
            if let activeView = activeSlot?.webView, activeView.superview === container {
                container.addSubview(slot.webView, positioned: .below, relativeTo: activeView)
            } else {
                container.addSubview(slot.webView)
            }
        }
        #endif
        setSlotVisible(slot, visible: false, animated: false)
        if dir > 0 {
            nextSlot = slot
        } else {
            prevSlot = slot
        }
        return slot
    }

    private func destroySlot(_ slot: inout WebViewSlot?) {
        guard let existing = slot else { return }
        slot = nil
        existing.sectionIndex = -1
        existing.loadedUrl = ""
        existing.isReady = false
        existing.isPainted = false
        existing.appliedConfig = ""
        existing.appliedNotesJson = ""
        setSlotVisible(existing, visible: false, animated: false)
        existing.webView.stopLoading()
        existing.webView.loadHTMLString("", baseURL: nil)
        existing.webView.navigationDelegate = nil
        existing.webView.uiDelegate = nil
        existing.webView.configuration.userContentController.removeScriptMessageHandler(forName: "readerBridge")
        #if os(macOS)
        existing.webView.pagerCoordinator = nil
        existing.webView.webController = nil
        #endif
        existing.webView.removeFromSuperview()
    }

    private func ensureMeasurerWebView() -> WKWebView? {
        if let existing = measurerWebView { return existing }
        guard !destroyed, let container = containerView else { return nil }
        let measurer = createMeasurerWebView()
        measurer.frame = container.bounds
        #if os(iOS)
        container.insertSubview(measurer, at: 0)
        #else
        container.addSubview(measurer, positioned: .below, relativeTo: container.subviews.first)
        #endif
        measurerWebView = measurer
        return measurer
    }

    private func createMeasurerWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(schemeHandler, forURLScheme: readerLocalScheme)
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = true
        config.defaultWebpagePreferences = prefs
        let proxy = MeasurerScriptMessageProxy(coordinator: self)
        config.userContentController.add(proxy, name: "readerMeasurer")

        #if os(iOS)
        let wv = WKWebView(frame: containerView?.bounds ?? .zero, configuration: config)
        #else
        let wv = MeasurerMacWebView(frame: containerView?.bounds ?? .zero, configuration: config)
        #endif
        wv.allowsBackForwardNavigationGestures = false
        wv.navigationDelegate = self
        #if os(iOS)
        wv.alpha = 0
        wv.isUserInteractionEnabled = false
        wv.accessibilityElementsHidden = true
        wv.scrollView.isScrollEnabled = false
        wv.scrollView.bounces = false
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        #else
        wv.alphaValue = 0
        wv.setValue(false, forKey: "drawsBackground")
        #endif
        return wv
    }

    private func createSlot() -> WebViewSlot {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(schemeHandler, forURLScheme: readerLocalScheme)
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = true
        config.defaultWebpagePreferences = prefs
        #if os(iOS)
        // Custom JS selection handles text highlighting, handle dragging, and menu placement on iOS,
        // preventing UIKit UITextInteraction/UIEditMenuInteraction ("Learn...") and multi-column selection bugs.
        config.preferences.isTextInteractionEnabled = false
        #endif

        let wv = PlatformSlotWebView(frame: containerView?.bounds ?? .zero, configuration: config)
        wv.allowsBackForwardNavigationGestures = false
        wv.navigationDelegate = self

        #if os(iOS)
        wv.isOpaque = false
        wv.backgroundColor = .clear
        wv.scrollView.backgroundColor = .clear
        wv.underPageBackgroundColor = .clear
        wv.alpha = 0
        wv.allowsLinkPreview = false
        wv.scrollView.bounces = false
        wv.scrollView.alwaysBounceHorizontal = false
        wv.scrollView.alwaysBounceVertical = false
        wv.scrollView.showsHorizontalScrollIndicator = false
        wv.scrollView.showsVerticalScrollIndicator = false
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.scrollView.isScrollEnabled = !isHorizontalPaginated
        #else
        let suppressContextMenuScript = WKUserScript(
            source: "document.addEventListener('contextmenu', function(e) { e.preventDefault(); }, true);",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        config.userContentController.addUserScript(suppressContextMenuScript)
        wv.setValue(false, forKey: "drawsBackground")
        wv.wantsLayer = true
        wv.layer?.backgroundColor = NSColor.clear.cgColor
        wv.alphaValue = 0
        wv.isPaginated = isHorizontalPaginated
        wv.webController = controller
        wv.pagerCoordinator = self
        #endif

        let slot = WebViewSlot(webView: wv)
        let proxy = SlotScriptMessageProxy(coordinator: self, slot: slot)
        config.userContentController.add(proxy, name: "readerBridge")
        return slot
    }

    private func allSlots() -> [WebViewSlot] {
        [prevSlot, activeSlot, nextSlot].compactMap { $0 }
    }

    private func slotForWebView(_ webView: WKWebView) -> WebViewSlot? {
        allSlots().first { $0.webView === webView }
    }

    private func notesForSection(_ sec: Int) -> [BookNoteDto] {
        notes.filter { Int($0.sectionIndex) == sec }
    }

    private func configForSection(_ sec: Int) -> String {
        patchBridgeConfigChapterFlags(
            baseJson: configJson,
            hasPrev: sec > 0,
            hasNext: sec + 1 < totalSections
        )
    }

    private func containerWidth() -> CGFloat {
        max(1, containerView?.bounds.width ?? 0)
    }

    func handleContainerLayout(sizeChanged: Bool) {
        guard !destroyed, let container = containerView, activeSlot != nil else { return }
        if sizeChanged {
            if isAnimatingTransition {
                finishTransitionImmediately()
            } else if isDraggingBoundary {
                isDraggingBoundary = false
                setIdleLayout()
            }
        }
        if !isAnimatingTransition && !isDraggingBoundary {
            let b = container.bounds
            measurerWebView?.frame = b
            setIdleLayout()
            if let deferred = pendingInitialLoad,
               b.width >= 100,
               b.height >= 100
            {
                pendingInitialLoad = nil
                let anchor = (pendingAnchor?.isEmpty == false) ? pendingAnchor! : deferred.anchor
                activeSlot.initialAnchor = anchor
                lastDispatchedAnchor = nil
                lastDispatchedSearch = nil
                loadSlot(activeSlot, sectionIndex: deferred.sectionIndex, urlString: deferred.urlString, isActive: true)
                setIdleLayout()
            }
        }
        if sizeChanged && container.bounds.width > 0 && container.bounds.height > 0 {
            refreshExactPaginationIfNeeded()
        }
    }

    func syncFromSwiftUI(
        bookId: String,
        bookTitle: String,
        format: String,
        sectionIndex: Int,
        epubSpine: [String],
        totalSections: Int,
        chineseMode: String,
        contentRevision: Int,
        paletteBgHex: String,
        paletteFgHex: String,
        bridgeConfigJson: String,
        notes: [BookNoteDto],
        vocabLexiconJson: String,
        pendingAnchor: String?,
        pendingSearchQuery: String?,
        activeTtsText: String?,
        ttsAutoFollow: Bool,
        hasTextSelection: Bool,
        isHorizontalPaginated: Bool,
        animatePageTurn: Bool,
        onTap: @escaping (Float, Float) -> Void,
        onChapterBoundary: @escaping (Int) -> Void,
        onSeamlessChapterTransition: @escaping (Int, Int, Int, Double, String) -> Void,
        onPositionChanged: @escaping (Int, Int, Double, String) -> Void,
        onSelectionChanged: @escaping (Bool, Float, Float, Float) -> Void,
        onSelectionMenuRequested: @escaping (Float, Float, Float) -> Void = { _, _, _ in },
        onSelectionMenuDismissed: @escaping () -> Void = {},
        onSelectionContextMenu: @escaping (Float, Float) -> Void = { _, _ in },
        onHighlightTap: @escaping (String) -> Void,
        onImageTap: @escaping (String) -> Void,
        onFootnoteTap: @escaping (String, String, Float, Float, Float) -> Void,
        onInternalLink: @escaping (String) -> Void,
        onAnchorApplied: @escaping () -> Void,
        onSearchHighlightApplied: @escaping () -> Void,
        onExactPaginationPending: @escaping (String) -> Void,
        onExactPaginationReady: @escaping (String, [Int]) -> Void,
        onUserNavigate: @escaping () -> Void = {},
        onTtsMarkVisible: @escaping () -> Void = {},
        onVocabTap: @escaping (String) -> Void = { _ in }
    ) {
        guard !destroyed, activeSlot != nil else { return }

        let wasPaginated = self.isHorizontalPaginated
        let bgChanged = self.bgHex != paletteBgHex

        self.bookId = bookId
        self.bookTitle = bookTitle
        self.format = format
        self.epubSpine = epubSpine
        self.totalSections = max(1, totalSections)
        self.chineseMode = chineseMode
        self.contentRevision = contentRevision
        self.bgHex = paletteBgHex
        self.fgHex = paletteFgHex
        self.configJson = bridgeConfigJson
        self.notes = notes
        self.vocabLexiconJson = vocabLexiconJson
        self.pendingAnchor = pendingAnchor
        self.pendingSearchQuery = pendingSearchQuery
        self.activeTtsText = activeTtsText
        self.ttsAutoFollow = ttsAutoFollow
        self.hasTextSelection = hasTextSelection
        self.isHorizontalPaginated = isHorizontalPaginated
        self.animatePageTurn = animatePageTurn

        self.onTap = onTap
        self.onChapterBoundary = onChapterBoundary
        self.onSeamlessChapterTransition = onSeamlessChapterTransition
        self.onPositionChanged = onPositionChanged
        self.onSelectionChanged = onSelectionChanged
        self.onSelectionMenuRequested = onSelectionMenuRequested
        self.onSelectionMenuDismissed = onSelectionMenuDismissed
        self.onSelectionContextMenu = onSelectionContextMenu
        self.onHighlightTap = onHighlightTap
        self.onVocabTap = onVocabTap
        self.onImageTap = onImageTap
        self.onFootnoteTap = onFootnoteTap
        self.onInternalLink = onInternalLink
        self.onAnchorApplied = onAnchorApplied
        self.onSearchHighlightApplied = onSearchHighlightApplied
        self.onExactPaginationPending = onExactPaginationPending
        self.onExactPaginationReady = onExactPaginationReady
        self.onUserNavigate = onUserNavigate
        self.onTtsMarkVisible = onTtsMarkVisible

        schemeHandler.bookId = bookId
        schemeHandler.bookTitle = bookTitle
        schemeHandler.chineseMode = chineseMode
        schemeHandler.paletteBgHex = paletteBgHex
        schemeHandler.paletteFgHex = paletteFgHex

        if bgChanged {
            applyThemeBackground(hex: paletteBgHex)
        }
        #if os(iOS)
        if wasPaginated != isHorizontalPaginated {
            for slot in allSlots() {
                slot.webView.scrollView.isScrollEnabled = !isHorizontalPaginated
            }
        }
        #else
        for slot in allSlots() {
            slot.webView.isPaginated = isHorizontalPaginated
        }
        #endif

        let targetUrl = buildAppleChapterUrl(
            bookId: bookId,
            format: format,
            sectionIndex: sectionIndex,
            epubSpine: epubSpine,
            totalSections: self.totalSections,
            chineseMode: chineseMode,
            contentRevision: contentRevision
        )

        if let targetUrl, activeSlot.sectionIndex != sectionIndex || activeSlot.loadedUrl != targetUrl {
            cancelTransitionOnly()
            let canPromoteNext = isHorizontalPaginated
                && nextSlot?.sectionIndex == sectionIndex
                && nextSlot?.loadedUrl == targetUrl
                && nextSlot?.isReady == true
                && (pendingAnchor == nil || pendingAnchor == "" || pendingAnchor == "char:0")
                && (pendingSearchQuery?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            let canPromotePrev = isHorizontalPaginated
                && prevSlot?.sectionIndex == sectionIndex
                && prevSlot?.loadedUrl == targetUrl
                && prevSlot?.isReady == true
                && pendingAnchor == "__LAST__"
                && (pendingSearchQuery?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)

            if canPromoteNext {
                pendingInitialLoad = nil
                promoteSlotFromExternal(1)
            } else if canPromotePrev {
                pendingInitialLoad = nil
                promoteSlotFromExternal(-1)
            } else {
                let anchor = (pendingAnchor?.isEmpty == false) ? pendingAnchor! : "char:0"
                let bounds = containerView?.bounds ?? .zero
                if bounds.width < 100 || bounds.height < 100 {
                    activeSlot.initialAnchor = anchor
                    pendingInitialLoad = (sectionIndex: sectionIndex, urlString: targetUrl, anchor: anchor)
                    setIdleLayout()
                } else {
                    pendingInitialLoad = nil
                    activeSlot.initialAnchor = anchor
                    lastDispatchedAnchor = nil
                    lastDispatchedSearch = nil
                    loadSlot(activeSlot, sectionIndex: sectionIndex, urlString: targetUrl, isActive: true)
                    setIdleLayout()
                }
            }
        }

        // Propagate updated view settings & section notes to all ready slots.
        for slot in allSlots() where slot.isReady && slot.sectionIndex >= 0 {
            let slotConfig = configForSection(slot.sectionIndex)
            if slot.appliedConfig != slotConfig {
                slot.appliedConfig = slotConfig
                controller.applySettingsJsonOn(slot.webView, configJson: slotConfig)
            }
            let slotNotes = notesForSection(slot.sectionIndex)
            let notesJson = controller.encodeNotesJson(slotNotes)
            if slot.appliedNotesJson != notesJson {
                slot.appliedNotesJson = notesJson
                controller.renderHighlightsOn(slot.webView, notes: slotNotes)
            }
            // Vocabulary underlines are applied after highlights because the
            // highlight wrappers split text nodes.
            if slot.appliedVocabJson != vocabLexiconJson {
                slot.appliedVocabJson = vocabLexiconJson
                controller.applyVocabMarksOn(slot.webView, lexiconJson: vocabLexiconJson)
            }
        }

        // Handle same-chapter anchor / search jumps when activeSlot is already ready.
        if activeSlot.isReady {
            if let q = pendingSearchQuery, !q.isEmpty {
                let key = "\(q)|\(pendingAnchor ?? "")"
                if lastDispatchedSearch != key {
                    lastDispatchedSearch = key
                    let near: Int = {
                        if let a = pendingAnchor, a.hasPrefix("char:"), let n = Int(a.dropFirst(5)) { return n }
                        return -1
                    }()
                    controller.scrollToSearchQuery(q, nearOffset: near)
                    DispatchQueue.main.async { [weak self] in
                        self?.onSearchHighlightApplied()
                        self?.onAnchorApplied()
                    }
                }
            } else if let anchor = pendingAnchor, !anchor.isEmpty {
                if lastDispatchedAnchor != anchor {
                    lastDispatchedAnchor = anchor
                    controller.goToAnchor(anchor)
                    DispatchQueue.main.async { [weak self] in
                        self?.onAnchorApplied()
                    }
                }
            } else {
                lastDispatchedAnchor = nil
                lastDispatchedSearch = nil
            }
        }

        if !isHorizontalPaginated {
            if wasPaginated {
                cancelTransitionOnly()
                setIdleLayout()
            }
            destroySlot(&prevSlot)
            destroySlot(&nextSlot)
        } else if activeSlot.isReady {
            ensureAdjacentPreloaded()
        }

        refreshExactPaginationIfNeeded()
    }

    private func refreshExactPaginationIfNeeded() {
        guard !destroyed,
              let bounds = containerView?.bounds,
              bounds.width > 0,
              bounds.height > 0,
              totalSections > 1
        else { return }

        let viewportW = max(300, Int(floor(bounds.width)))
        let viewportH = max(200, Int(floor(bounds.height)))
        let layoutKey = computePaginationLayoutKey(
            bookId: bookId,
            contentRevision: contentRevision,
            chineseConversion: chineseMode,
            viewportWidthPx: viewportW,
            viewportHeightPx: viewportH,
            bridgeConfigJson: configJson
        )
        guard layoutKey != activePaginationLayoutKey else { return }

        if let cached = PaginationCacheStore.load(bookId: bookId, layoutKey: layoutKey, expectedSections: totalSections) {
            activePaginationLayoutKey = layoutKey
            pendingMeasureWorkItem?.cancel()
            pendingMeasureWorkItem = nil
            queuedMeasureJob = nil
            if measurerReady, let mwv = measurerWebView {
                controller.evalOn(mwv, "window.ReaderMeasurer && window.ReaderMeasurer.cancel()")
            }
            teardownMeasurerWebView()
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.destroyed, self.activePaginationLayoutKey == layoutKey else { return }
                self.onExactPaginationReady(layoutKey, cached)
            }
            return
        }

        // Wait until the first page of activeSlot has painted before spawning background measurer WebView.
        guard activeSlot?.isPainted == true else { return }

        activePaginationLayoutKey = layoutKey
        pendingMeasureWorkItem?.cancel()
        pendingMeasureWorkItem = nil
        queuedMeasureJob = nil
        if measurerReady, let mwv = measurerWebView {
            controller.evalOn(mwv, "window.ReaderMeasurer && window.ReaderMeasurer.cancel()")
        }

        DispatchQueue.main.async { [weak self] in
            guard let self, !self.destroyed, self.activePaginationLayoutKey == layoutKey else { return }
            self.onExactPaginationPending(layoutKey)
        }

        paginationJobCounter += 1
        let jobId = paginationJobCounter
        let expectedSections = totalSections
        let urls: [String] = (0..<expectedSections).compactMap { sec in
            buildAppleChapterUrl(
                bookId: bookId,
                format: format,
                sectionIndex: sec,
                epubSpine: epubSpine,
                totalSections: expectedSections,
                chineseMode: chineseMode,
                contentRevision: contentRevision
            )
        }
        guard urls.count == expectedSections,
              let urlsData = try? JSONSerialization.data(withJSONObject: urls),
              let urlsJson = String(data: urlsData, encoding: .utf8)
        else { return }

        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.destroyed, self.activePaginationLayoutKey == layoutKey else { return }
            self.pendingMeasureWorkItem = nil
            self.queuedMeasureJob = (jobId: jobId, layoutKey: layoutKey, urlsJson: urlsJson)
            guard let mwv = self.ensureMeasurerWebView() else { return }
            if !self.measurerLoaded {
                self.measurerLoaded = true
                if let url = URL(string: "\(readerLocalScheme)://\(readerLocalHost)/bridge/measure.html") {
                    mwv.load(URLRequest(url: url))
                }
            } else if self.measurerReady {
                self.dispatchQueuedMeasureIfReady()
            }
        }
        pendingMeasureWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: work)
    }

    private func dispatchQueuedMeasureIfReady() {
        guard !destroyed, measurerReady, let mwv = measurerWebView, let job = queuedMeasureJob else { return }
        queuedMeasureJob = nil
        guard job.layoutKey == activePaginationLayoutKey else { return }
        let qLayout = controller.jsQuote(job.layoutKey)
        let qFormat = controller.jsQuote(format)
        let qCfg = controller.jsQuote(configJson)
        let qUrls = controller.jsQuote(job.urlsJson)
        controller.evalOn(
            mwv,
            "window.ReaderMeasurer && window.ReaderMeasurer.start(\(job.jobId), \(qLayout), \(qFormat), \(qCfg), \(qUrls))"
        )
    }

    fileprivate func handleMeasurerMessage(_ message: WKScriptMessage) {
        guard !destroyed,
              let dict = message.body as? [String: Any],
              let fn = dict["fn"] as? String
        else { return }
        let args = dict["args"] as? [Any] ?? []
        switch fn {
        case "onMeasurerReady":
            measurerReady = true
            dispatchQueuedMeasureIfReady()
        case "onBookPaginationMeasured":
            let jobId = (args.count > 0 ? (args[0] as? NSNumber)?.intValue : nil) ?? 0
            let layoutKey = (args.count > 1 ? args[1] as? String : nil) ?? ""
            let pagesJson = (args.count > 2 ? args[2] as? String : nil) ?? "[]"
            guard layoutKey == activePaginationLayoutKey,
                  jobId == paginationJobCounter,
                  let data = pagesJson.data(using: .utf8),
                  let rawArr = (try? JSONSerialization.jsonObject(with: data)) as? [Any]
            else { return }
            let pages = rawArr.map { max(1, ($0 as? NSNumber)?.intValue ?? 1) }
            guard pages.count == totalSections else { return }
            PaginationCacheStore.save(bookId: bookId, layoutKey: layoutKey, pages: pages)
            teardownMeasurerWebView()
            onExactPaginationReady(layoutKey, pages)
        default:
            break
        }
    }

    private func applyThemeBackground(hex: String) {
        #if os(iOS)
        containerView?.backgroundColor = .clear
        for slot in allSlots() {
            slot.webView.isOpaque = false
            slot.webView.backgroundColor = .clear
            slot.webView.scrollView.backgroundColor = .clear
            slot.webView.underPageBackgroundColor = .clear
        }
        #else
        let cg = NSColor.clear.cgColor
        containerView?.layer?.backgroundColor = cg
        for slot in allSlots() {
            slot.webView.layer?.backgroundColor = cg
        }
        #endif
    }

    private func setSlotVisible(_ slot: WebViewSlot, visible: Bool, animated: Bool) {
        #if os(iOS)
        let target: CGFloat = visible ? 1.0 : 0.0
        if animated && abs(slot.webView.alpha - target) > 0.01 {
            UIView.animate(withDuration: 0.14, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                slot.webView.alpha = target
            }
        } else {
            slot.webView.alpha = target
        }
        #else
        slot.webView.alphaValue = visible ? 1.0 : 0.0
        #endif
    }

    private static func usesBuiltinWenKai(configJson: String) -> Bool {
        guard let data = configJson.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        let family = dict["fontFamily"] as? String
        let customId = (dict["customFontId"] as? String) ?? ""
        return family == "lxgw-wenkai" && customId.isEmpty
    }

    private func loadSlot(_ slot: WebViewSlot, sectionIndex: Int, urlString: String, isActive: Bool) {
        guard let url = URL(string: urlString) else { return }
        slot.sectionIndex = sectionIndex
        slot.loadedUrl = urlString
        slot.isReady = false
        slot.isPainted = false
        slot.pageCur = 1
        slot.pageTotal = 1
        slot.fraction = 0.0
        slot.locator = slot.initialAnchor == "__LAST__" ? "__LAST__" : "char:0"
        slot.appliedConfig = ""
        slot.appliedNotesJson = ""

        let slotConfig = configForSection(sectionIndex)
        let slotNotes = notesForSection(sectionIndex)
        let notesJson = controller.encodeNotesJson(slotNotes)
        let bootAnchor: String
        let bootSearch: String
        let bootTtsSnippet: String
        let bootTtsAutoFollow: Bool
        if isActive {
            bootAnchor = (pendingAnchor?.isEmpty == false) ? pendingAnchor! : slot.initialAnchor
            bootSearch = pendingSearchQuery ?? ""
            bootTtsSnippet = activeTtsText ?? ""
            bootTtsAutoFollow = ttsAutoFollow
        } else {
            bootAnchor = slot.initialAnchor
            bootSearch = ""
            bootTtsSnippet = ""
            bootTtsAutoFollow = false
        }
        bootSeqCounter &+= 1
        let bootId = bootSeqCounter
        slot.bootId = bootId
        slot.bootedConfig = slotConfig
        slot.bootedNotesJson = notesJson
        slot.bootedAnchor = bootAnchor
        slot.bootedSearchQuery = bootSearch
        slot.bootedTtsSnippet = bootTtsSnippet
        schemeHandler.setBootPayload(
            SlotBootPayload(
                bootId: bootId,
                configJson: slotConfig,
                notesJson: notesJson,
                anchor: bootAnchor,
                searchQuery: bootSearch,
                ttsSnippet: bootTtsSnippet,
                ttsAutoFollow: bootTtsAutoFollow,
                useBuiltinWenKai: Self.usesBuiltinWenKai(configJson: slotConfig)
            ),
            for: url.absoluteString
        )

        #if os(macOS)
        setSlotVisible(slot, visible: isActive, animated: false)
        #else
        setSlotVisible(slot, visible: false, animated: false)
        #endif
        if isActive {
            controller.bridgeReady = false
            controller.hasPaintedActiveSlot = false
            lastActivePageCur = (slot.initialAnchor == "__LAST__") ? Int.max : 1
            activePageMovingBackward = false
        }
        slot.webView.load(URLRequest(url: url))
        if isActive {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) { [weak self, weak slot] in
                guard let self, let slot, !self.destroyed, slot === self.activeSlot, slot.loadedUrl == urlString else { return }
                if !slot.isPainted {
                    slot.isPainted = true
                    self.setSlotVisible(slot, visible: true, animated: true)
                    self.controller.hasPaintedActiveSlot = true
                    self.refreshExactPaginationIfNeeded()
                }
            }
        }
    }

    private func scheduleAdjacentPreload() {
        guard !preloadScheduled else { return }
        preloadScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self else { return }
            self.preloadScheduled = false
            if !self.destroyed && self.isHorizontalPaginated && self.activeSlot.isReady {
                self.ensureAdjacentPreloaded()
            }
        }
    }

    private func ensureAdjacentPreloaded() {
        guard !destroyed,
              !isDraggingBoundary,
              !isAnimatingTransition,
              activeSlot != nil,
              activeSlot.sectionIndex >= 0
        else { return }

        guard isHorizontalPaginated, totalSections > 1 else {
            destroySlot(&prevSlot)
            destroySlot(&nextSlot)
            return
        }

        let nextSec = activeSlot.sectionIndex + 1
        let nearEnd = (activeSlot.pageTotal - activeSlot.pageCur) <= 1
        if nearEnd,
           let nextUrl = buildAppleChapterUrl(
               bookId: bookId,
               format: format,
               sectionIndex: nextSec,
               epubSpine: epubSpine,
               totalSections: totalSections,
               chineseMode: chineseMode,
               contentRevision: contentRevision
           )
        {
            let ns = ensureNeighborSlot(dir: 1)
            if ns.sectionIndex != nextSec || ns.loadedUrl != nextUrl {
                ns.initialAnchor = "char:0"
                loadSlot(ns, sectionIndex: nextSec, urlString: nextUrl, isActive: false)
            }
        } else {
            destroySlot(&nextSlot)
        }

        let prevSec = activeSlot.sectionIndex - 1
        let shouldPreloadPrev = activeSlot.sectionIndex > 0 && (
            (prevSlot != nil && activeSlot.pageCur <= 2)
                || (activeSlot.pageCur <= 1 && activePageMovingBackward)
        )
        if shouldPreloadPrev,
           let prevUrl = buildAppleChapterUrl(
               bookId: bookId,
               format: format,
               sectionIndex: prevSec,
               epubSpine: epubSpine,
               totalSections: totalSections,
               chineseMode: chineseMode,
               contentRevision: contentRevision
           )
        {
            let ps = ensureNeighborSlot(dir: -1)
            if ps.sectionIndex != prevSec || ps.loadedUrl != prevUrl {
                ps.initialAnchor = "__LAST__"
                loadSlot(ps, sectionIndex: prevSec, urlString: prevUrl, isActive: false)
            }
        } else {
            destroySlot(&prevSlot)
        }
    }

    // MARK: - Slot Layout & Transitions

    private func bringSlotToFront(_ slot: WebViewSlot) {
        guard let container = containerView else { return }
        #if os(iOS)
        container.bringSubviewToFront(slot.webView)
        #else
        if slot.webView.superview === container {
            container.addSubview(slot.webView, positioned: .above, relativeTo: nil)
        }
        #endif
    }

    private func setSlotTranslation(_ slot: WebViewSlot, tx: CGFloat) {
        #if os(iOS)
        slot.webView.transform = tx == 0 ? .identity : CGAffineTransform(translationX: tx, y: 0)
        #else
        let b = containerView?.bounds ?? slot.webView.bounds
        slot.webView.frame = CGRect(x: tx, y: 0, width: b.width, height: b.height)
        #endif
    }

    private func setIdleLayout() {
        currentTransitionTx = 0
        let b = containerView?.bounds ?? .zero
        let offscreenX = max(1, b.width)
        for slot in allSlots() {
            let isActive = (slot === activeSlot)
            #if os(iOS)
            slot.webView.transform = .identity
            slot.webView.frame = b
            if !isActive && b.width > 0 {
                let tx: CGFloat = (slot === prevSlot) ? -offscreenX : offscreenX
                slot.webView.transform = CGAffineTransform(translationX: tx, y: 0)
            }
            slot.webView.isUserInteractionEnabled = isActive
            slot.webView.accessibilityElementsHidden = !isActive
            #else
            slot.webView.isActiveSlot = isActive
            if isActive || b.width <= 0 {
                slot.webView.frame = b
            } else {
                let tx: CGFloat = (slot === prevSlot) ? -offscreenX : offscreenX
                slot.webView.frame = CGRect(x: tx, y: 0, width: b.width, height: b.height)
            }
            #endif
            #if os(macOS)
            setSlotVisible(slot, visible: isActive, animated: false)
            #else
            setSlotVisible(slot, visible: isActive && slot.isPainted, animated: false)
            #endif
        }
        bringSlotToFront(activeSlot)
    }

    private func prepareTransitionStack(dir: Int) {
        let adj = ensureNeighborSlot(dir: dir)
        let other = dir > 0 ? prevSlot : nextSlot
        let w = containerWidth()
        let targetSec = activeSlot.sectionIndex + dir
        if let targetUrl = buildAppleChapterUrl(
            bookId: bookId,
            format: format,
            sectionIndex: targetSec,
            epubSpine: epubSpine,
            totalSections: totalSections,
            chineseMode: chineseMode,
            contentRevision: contentRevision
        ), adj.sectionIndex != targetSec || adj.loadedUrl != targetUrl {
            adj.initialAnchor = dir < 0 ? "__LAST__" : "char:0"
            loadSlot(adj, sectionIndex: targetSec, urlString: targetUrl, isActive: false)
        }
        if let other {
            setSlotTranslation(other, tx: dir > 0 ? -w : w)
            setSlotVisible(other, visible: false, animated: false)
        }
        setSlotTranslation(adj, tx: dir > 0 ? w : -w)
        setSlotVisible(adj, visible: adj.isPainted, animated: false)
        bringSlotToFront(adj)
        bringSlotToFront(activeSlot)
    }

    private func updateTransitionTranslations(dir: Int, tx: CGFloat) {
        let w = containerWidth()
        currentTransitionTx = tx
        setSlotTranslation(activeSlot, tx: tx)
        if let adj = (dir > 0 ? nextSlot : prevSlot) {
            setSlotTranslation(adj, tx: (dir > 0 ? w : -w) + tx)
        }
    }

    private func stopAnimationTimer() {
        isAnimatingTransition = false
        #if os(iOS)
        displayLink?.invalidate()
        displayLink = nil
        displayLinkProxy = nil
        #else
        animationTimer?.invalidate()
        animationTimer = nil
        #endif
    }

    private func cancelTransitionOnly() {
        stopAnimationTimer()
        isDraggingBoundary = false
        currentTransitionTx = 0
    }

    private func finishTransitionImmediately() {
        guard isAnimatingTransition else { return }
        let dir = animDir
        let committed = animCommitted
        stopAnimationTimer()
        if committed {
            commitSlotSwap(dir: dir)
        } else {
            setIdleLayout()
        }
    }

    func commitPendingTransitionIfNeeded() {
        guard !destroyed else { return }
        if isAnimatingTransition && animCommitted {
            finishTransitionImmediately()
        }
    }

    func requestPageTurn(_ dir: Int) -> Bool {
        guard !destroyed, isHorizontalPaginated, activeSlot != nil, activeSlot.isReady else { return false }
        if isAnimatingTransition {
            finishTransitionImmediately()
        }
        let atBoundary = dir > 0
            ? (activeSlot.pageCur >= activeSlot.pageTotal)
            : (activeSlot.pageCur <= 1)
        guard atBoundary else { return false }
        let targetSec = activeSlot.sectionIndex + dir
        if targetSec < 0 || targetSec >= totalSections {
            onChapterBoundary(dir)
            return true
        }
        animateTurnToAdjacent(dir: dir)
        return true
    }

    private func animateTurnToAdjacent(dir: Int) {
        let targetSec = activeSlot.sectionIndex + dir
        if targetSec < 0 || targetSec >= totalSections {
            onChapterBoundary(dir)
            return
        }
        if isAnimatingTransition {
            finishTransitionImmediately()
        }
        let w = containerView?.bounds.width ?? 0
        if !animatePageTurn || w <= 0 {
            prepareTransitionStack(dir: dir)
            commitSlotSwap(dir: dir)
            return
        }
        prepareTransitionStack(dir: dir)
        updateTransitionTranslations(dir: dir, tx: 0)
        animateSettleTransition(dir: dir, committed: true, fromTx: 0, isTap: true)
    }

    private func animateSettleTransition(dir: Int, committed: Bool, fromTx: CGFloat, isTap: Bool) {
        cancelTransitionOnly()
        let w = containerWidth()
        let toTx: CGFloat = committed ? (-CGFloat(dir) * w) : 0
        let remainingFrac = min(1.0, Double(abs(toTx - fromTx) / w))
        let dur = computePageTurnDurationSec(
            widthPt: Double(w),
            remainingFraction: remainingFrac,
            isTap: isTap
        )
        if abs(toTx - fromTx) <= 1.0 || dur <= 0 {
            if committed {
                commitSlotSwap(dir: dir)
            } else {
                setIdleLayout()
            }
            return
        }

        isAnimatingTransition = true
        animDir = dir
        animCommitted = committed
        animFromTx = fromTx
        animToTx = toTx
        animStartTime = CACurrentMediaTime()
        animDuration = dur

        #if os(iOS)
        let proxy = DisplayLinkProxy(owner: self)
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLinkProxy = proxy
        displayLink = link
        #else
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            guard let coordinator = self else { return }
            Task { @MainActor in
                coordinator.stepTransitionAnimation()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
        #endif
    }

    func stepTransitionAnimation() {
        guard !destroyed, isAnimatingTransition else {
            stopAnimationTimer()
            return
        }
        let elapsed = CACurrentMediaTime() - animStartTime
        let t = min(1.0, max(0.0, elapsed / max(0.001, animDuration)))
        let eased = 1.0 - pow(1.0 - t, 3.5)
        let tx = animFromTx + (animToTx - animFromTx) * CGFloat(eased)
        updateTransitionTranslations(dir: animDir, tx: tx)

        if t >= 1.0 {
            let dir = animDir
            let committed = animCommitted
            stopAnimationTimer()
            if committed {
                commitSlotSwap(dir: dir)
            } else {
                setIdleLayout()
            }
        }
    }

    private func rotateSlots(dir: Int) {
        let oldActive = activeSlot!

        if dir > 0 {
            guard let oldNext = nextSlot else {
                setIdleLayout()
                return
            }
            var stalePrev = prevSlot
            prevSlot = oldActive
            activeSlot = oldNext
            nextSlot = nil
            destroySlot(&stalePrev)

            oldActive.initialAnchor = "__LAST__"
            oldActive.pageCur = oldActive.pageTotal
            oldActive.fraction = oldActive.pageTotal <= 1 ? 0.0 : 1.0
            if oldActive.isReady {
                controller.evalOn(
                    oldActive.webView,
                    "window.ReaderBridge && window.ReaderBridge.prepareForBackgroundSlot(true)"
                )
            }
        } else {
            guard let oldPrev = prevSlot else {
                setIdleLayout()
                return
            }
            var staleNext = nextSlot
            nextSlot = oldActive
            activeSlot = oldPrev
            prevSlot = nil
            destroySlot(&staleNext)

            oldActive.initialAnchor = "char:0"
            oldActive.pageCur = 1
            oldActive.fraction = 0.0
            if oldActive.isReady {
                controller.evalOn(
                    oldActive.webView,
                    "window.ReaderBridge && window.ReaderBridge.prepareForBackgroundSlot(false)"
                )
            }
        }
        lastActivePageCur = activeSlot.pageCur
        activePageMovingBackward = dir < 0

        if activeSlot.isReady {
            controller.evalOn(
                activeSlot.webView,
                "window.ReaderBridge && window.ReaderBridge.setPinnedToLast(false)"
            )
        }

        setIdleLayout()
        #if os(macOS)
        if let win = activeSlot.webView.window,
           let respView = win.firstResponder as? NSView,
           respView === oldActive.webView || respView.isDescendant(of: oldActive.webView)
        {
            win.makeFirstResponder(activeSlot.webView)
        }
        #endif
        controller.attach(activeSlot.webView)
        controller.bridgeReady = activeSlot.isReady
        controller.hasPaintedActiveSlot = activeSlot.isPainted
        if activeSlot.isReady {
            controller.bridgeReadyTick &+= 1
        }
    }

    private func commitSlotSwap(dir: Int) {
        lastChapterCommitTime = CACurrentMediaTime()
        rotateSlots(dir: dir)
        let promoted = activeSlot!
        onSeamlessChapterTransition(
            promoted.sectionIndex,
            promoted.pageCur,
            promoted.pageTotal,
            promoted.fraction,
            promoted.locator
        )
        if promoted.isReady {
            scheduleAdjacentPreload()
        }
    }

    private func promoteSlotFromExternal(_ dir: Int) {
        rotateSlots(dir: dir)
        let promoted = activeSlot!
        let shouldClearAnchor = !(pendingAnchor?.isEmpty ?? true)
        let shouldClearSearch = !(pendingSearchQuery?.isEmpty ?? true)
        pendingAnchor = nil
        pendingSearchQuery = nil
        lastDispatchedAnchor = nil
        lastDispatchedSearch = nil
        let cur = promoted.pageCur
        let tot = promoted.pageTotal
        let frac = promoted.fraction
        let loc = promoted.locator
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.destroyed else { return }
            if shouldClearAnchor { self.onAnchorApplied() }
            if shouldClearSearch { self.onSearchHighlightApplied() }
            self.onPositionChanged(cur, tot, frac, loc)
        }
        scheduleAdjacentPreload()
    }

    // MARK: - iOS Boundary Pan Gesture

    #if os(iOS)
    func canBeginIosBoundaryPan(_ pan: UIPanGestureRecognizer, in view: UIView) -> Bool {
        guard !destroyed,
              isHorizontalPaginated,
              animatePageTurn,
              !hasTextSelection,
              activeSlot != nil,
              activeSlot.isReady,
              view.bounds.width > 0
        else { return false }

        let t = pan.translation(in: view)
        let v = pan.velocity(in: view)
        let dx = abs(t.x) >= 1 ? t.x : v.x
        let dy = abs(t.x) >= 1 ? t.y : v.y
        guard abs(dx) > 0.5, abs(dx) > abs(dy) * 1.15 else { return false }

        let dir = dx < 0 ? 1 : -1
        let atBoundary = dir > 0
            ? (activeSlot.pageCur >= activeSlot.pageTotal)
            : (activeSlot.pageCur <= 1)
        let hasAdjacent = dir > 0
            ? (activeSlot.sectionIndex + 1 < totalSections)
            : (activeSlot.sectionIndex > 0)
        return atBoundary && hasAdjacent
    }

    func canBeginIosDismissGuardPan(_ pan: UIPanGestureRecognizer, in view: UIView) -> Bool {
        guard !destroyed, activeSlot != nil, view.bounds.width > 0 else { return false }
        if canBeginIosBoundaryPan(pan, in: view) {
            return false
        }
        return true
    }

    func canBeginIosSelectionRetap() -> Bool {
        // With isTextInteractionEnabled == false, DOM touch events reach bridge.js directly.
        return false
    }

    func handleIosSelectionRetap(_ tap: UITapGestureRecognizer) {
        guard !destroyed, hasTextSelection, let slot = activeSlot else { return }
        let pt = tap.location(in: slot.webView)
        slot.webView.evaluateJavaScript(
            "window.ReaderBridge && window.ReaderBridge.handleNativeSelectionTap && window.ReaderBridge.handleNativeSelectionTap(\(pt.x), \(pt.y))",
            completionHandler: nil
        )
    }

    func handleIosBoundaryPan(_ pan: UIPanGestureRecognizer, in view: UIView) {
        guard !destroyed, activeSlot != nil else { return }
        let w = max(1, view.bounds.width)
        let txRaw = pan.translation(in: view).x
        let velPtPerMs = Double(pan.velocity(in: view).x) / 1000.0

        switch pan.state {
        case .began:
            if isAnimatingTransition {
                finishTransitionImmediately()
            }
            let dir = (txRaw == 0 ? pan.velocity(in: view).x : txRaw) < 0 ? 1 : -1
            let atBoundary = dir > 0
                ? (activeSlot.pageCur >= activeSlot.pageTotal)
                : (activeSlot.pageCur <= 1)
            let hasAdjacent = dir > 0
                ? (activeSlot.sectionIndex + 1 < totalSections)
                : (activeSlot.sectionIndex > 0)
            guard atBoundary && hasAdjacent else { return }

            controller.evalOn(activeSlot.webView, "window.ReaderBridge && window.ReaderBridge.recoverInputState()")
            isDraggingBoundary = true
            dragDir = dir
            dragStartTime = CACurrentMediaTime()
            prepareTransitionStack(dir: dir)
            pan.setTranslation(.zero, in: view)
            updateTransitionTranslations(dir: dir, tx: 0)

        case .changed:
            guard isDraggingBoundary else { return }
            applyInteractiveCrossChapterDrag(rawDx: txRaw, width: w)

        case .ended:
            guard isDraggingBoundary else { return }
            let dir = dragDir
            let tx = currentTransitionTx
            let durationMs = max(1.0, (CACurrentMediaTime() - dragStartTime) * 1000.0)
            isDraggingBoundary = false
            let validDirection = (dir > 0 && tx < 0) || (dir < 0 && tx > 0)
            let committed = validDirection && shouldCommitHorizontalPageTurn(
                dir: dir,
                totalDxPt: Double(txRaw),
                velocityPtPerMs: velPtPerMs,
                widthPt: Double(w),
                durationMs: durationMs
            )
            animateSettleTransition(dir: dir, committed: committed, fromTx: tx, isTap: false)

        case .cancelled, .failed:
            guard isDraggingBoundary else { return }
            let dir = dragDir
            let tx = currentTransitionTx
            isDraggingBoundary = false
            animateSettleTransition(dir: dir, committed: false, fromTx: tx, isTap: false)

        default:
            break
        }
    }
    #endif

    // MARK: - macOS Trackpad Cross-Chapter Drag

    #if os(macOS)
    func handleMacHorizontalTrackpadDrag(accumX: CGFloat, velocityX: CGFloat, timestamp: TimeInterval) -> Bool {
        guard !destroyed, isHorizontalPaginated, animatePageTurn, activeSlot != nil, activeSlot.isReady else {
            return false
        }
        let w = containerWidth()
        if !isDraggingBoundary {
            guard abs(accumX) >= 4 else { return false }
            let dir = accumX < 0 ? 1 : -1
            let atBoundary = dir > 0
                ? (activeSlot.pageCur >= activeSlot.pageTotal)
                : (activeSlot.pageCur <= 1)
            let hasAdjacent = dir > 0
                ? (activeSlot.sectionIndex + 1 < totalSections)
                : (activeSlot.sectionIndex > 0)
            guard atBoundary && hasAdjacent else { return false }

            if isAnimatingTransition {
                finishTransitionImmediately()
            }
            if hasTextSelection {
                controller.evalOn(activeSlot.webView, "window.ReaderBridge && window.ReaderBridge.clearSelection()")
            }
            isDraggingBoundary = true
            dragDir = dir
            dragStartTime = timestamp
            prepareTransitionStack(dir: dir)
        }
        applyInteractiveCrossChapterDrag(rawDx: accumX, width: w)
        return true
    }

    func handleMacHorizontalTrackpadEnd(accumX: CGFloat, velocityX: CGFloat, cancelled: Bool, timestamp: TimeInterval) {
        guard isDraggingBoundary else { return }
        let dir = dragDir
        let tx = currentTransitionTx
        let w = containerWidth()
        let durationMs = max(1.0, (timestamp - dragStartTime) * 1000.0)
        isDraggingBoundary = false
        if cancelled {
            animateSettleTransition(dir: dir, committed: false, fromTx: tx, isTap: false)
            return
        }
        let validDirection = (dir > 0 && tx < 0) || (dir < 0 && tx > 0)
        let committed = validDirection && shouldCommitHorizontalPageTurn(
            dir: dir,
            totalDxPt: Double(accumX),
            velocityPtPerMs: Double(velocityX),
            widthPt: Double(w),
            durationMs: durationMs
        )
        animateSettleTransition(dir: dir, committed: committed, fromTx: tx, isTap: false)
    }
    #endif

    private func applyInteractiveCrossChapterDrag(rawDx: CGFloat, width w: CGFloat) {
        let isSinglePageChapter = activeSlot.pageTotal <= 1
        let canCrossNext = activeSlot.sectionIndex + 1 < totalSections
        let canCrossPrev = activeSlot.sectionIndex > 0

        if isSinglePageChapter && rawDx != 0 {
            let desiredDir = rawDx < 0 ? 1 : -1
            let canCrossDesired = desiredDir > 0 ? canCrossNext : canCrossPrev
            if desiredDir != dragDir && canCrossDesired {
                if let oldAdj = (dragDir > 0 ? nextSlot : prevSlot) {
                    setSlotTranslation(oldAdj, tx: 0)
                }
                dragDir = desiredDir
                prepareTransitionStack(dir: dragDir)
            }
            let tx: CGFloat
            if rawDx < 0 {
                tx = canCrossNext ? max(-w, min(0, rawDx)) : CGFloat(tanh(Double(rawDx) / 140.0) * 64.0)
            } else {
                tx = canCrossPrev ? max(0, min(w, rawDx)) : CGFloat(tanh(Double(rawDx) / 140.0) * 64.0)
            }
            if (dragDir > 0 && tx <= 0) || (dragDir < 0 && tx >= 0) {
                updateTransitionTranslations(dir: dragDir, tx: tx)
            } else {
                currentTransitionTx = tx
                setSlotTranslation(activeSlot, tx: tx)
                if let adj = (dragDir > 0 ? nextSlot : prevSlot) {
                    setSlotTranslation(adj, tx: dragDir > 0 ? w : -w)
                }
            }
        } else {
            let tx: CGFloat = dragDir > 0
                ? max(-w, min(0, rawDx))
                : max(0, min(w, rawDx))
            updateTransitionTranslations(dir: dragDir, tx: tx)
        }
    }

    // MARK: - JS Bridge Callbacks & WKNavigationDelegate

    fileprivate func handleScriptMessage(from slot: WebViewSlot, message: WKScriptMessage) {
        guard !destroyed,
              let dict = message.body as? [String: Any],
              let fn = dict["fn"] as? String
        else { return }
        let args = dict["args"] as? [Any] ?? []

        switch fn {
        case "onTouchHeartbeat":
            break
        case "onBridgeBootReady":
            let bootId = (args.first as? NSNumber)?.intValue ?? 0
            handleSlotBridgeBootReady(slot, bootId: bootId)
        case "onBridgeReady":
            handleSlotBridgeReady(slot)
        case "onFirstPaintReady":
            handleSlotFirstPaintReady(slot)
        case "onTap":
            guard slot === activeSlot else { return }
            let nx = (args.first as? NSNumber)?.floatValue ?? 0.5
            let ny = (args.dropFirst().first as? NSNumber)?.floatValue ?? 0.5
            onTap(nx, ny)
        case "onChapterBoundary":
            guard slot === activeSlot else { return }
            let dir = (args.first as? NSNumber)?.intValue ?? 1
            suppressScrollMomentumUntil = CACurrentMediaTime() + 0.55
            handleActiveChapterBoundary(dir)
        case "onUserNavigate":
            guard slot === activeSlot else { return }
            onUserNavigate()
        case "onTtsMarkVisible":
            guard slot === activeSlot else { return }
            onTtsMarkVisible()
        case "onPositionChanged":
            let cur = (args.count > 0 ? (args[0] as? NSNumber)?.intValue : nil) ?? 1
            let tot = (args.count > 1 ? (args[1] as? NSNumber)?.intValue : nil) ?? 1
            let frac = (args.count > 2 ? (args[2] as? NSNumber)?.doubleValue : nil) ?? 0.0
            let loc = (args.count > 3 ? args[3] as? String : nil) ?? "char:0"
            handleSlotPositionChanged(slot, pageCur: cur, pageTotal: tot, fraction: frac, locator: loc)
        case "onSelectionChanged":
            guard slot === activeSlot else { return }
            let hasSel = (args.count > 0 ? (args[0] as? NSNumber)?.boolValue : nil) ?? false
            let nx = (args.count > 1 ? (args[1] as? NSNumber)?.floatValue : nil) ?? 0.5
            let top = (args.count > 2 ? (args[2] as? NSNumber)?.floatValue : nil) ?? 0.0
            let bot = (args.count > 3 ? (args[3] as? NSNumber)?.floatValue : nil) ?? 0.0
            onSelectionChanged(hasSel, nx, top, bot)
        case "onSelectionMenuRequested":
            guard slot === activeSlot else { return }
            let nx = (args.count > 0 ? (args[0] as? NSNumber)?.floatValue : nil) ?? 0.5
            let top = (args.count > 1 ? (args[1] as? NSNumber)?.floatValue : nil) ?? 0.0
            let bot = (args.count > 2 ? (args[2] as? NSNumber)?.floatValue : nil) ?? 0.0
            onSelectionMenuRequested(nx, top, bot)
        case "onSelectionMenuDismissed":
            guard slot === activeSlot else { return }
            onSelectionMenuDismissed()
        case "onSelectionHaptic":
            #if os(iOS)
            guard slot === activeSlot else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            #endif
        case "onHighlightTap":
            guard slot === activeSlot else { return }
            if let noteId = args.first as? String {
                onHighlightTap(noteId)
            }
        case "onVocabTap":
            guard slot === activeSlot else { return }
            if let lemma = args.first as? String, !lemma.isEmpty {
                onVocabTap(lemma)
            }
        case "onImageTap":
            guard slot === activeSlot else { return }
            if let src = args.first as? String {
                onImageTap(src)
            }
        case "onFootnoteTap":
            guard slot === activeSlot else { return }
            let label = (args.count > 0 ? args[0] as? String : nil) ?? ""
            let body = (args.count > 1 ? args[1] as? String : nil) ?? ""
            let nx = (args.count > 2 ? (args[2] as? NSNumber)?.floatValue : nil) ?? 0.5
            let top = (args.count > 3 ? (args[3] as? NSNumber)?.floatValue : nil) ?? 0.45
            let bot = (args.count > 4 ? (args[4] as? NSNumber)?.floatValue : nil) ?? 0.5
            onFootnoteTap(label, body, nx, top, bot)
        case "onInternalLink":
            guard slot === activeSlot else { return }
            if let href = args.first as? String {
                onInternalLink(href)
            }
        default:
            break
        }
    }

    private func handleSlotBridgeBootReady(_ slot: WebViewSlot, bootId: Int) {
        guard !destroyed, !slot.loadedUrl.isEmpty, slot.sectionIndex >= 0 else { return }
        if bootId == 0 || bootId != slot.bootId {
            handleSlotBridgeReady(slot)
            return
        }

        let currentConfig = configForSection(slot.sectionIndex)
        let currentNotes = notesForSection(slot.sectionIndex)
        let currentNotesJson = controller.encodeNotesJson(currentNotes)

        slot.isReady = true
        slot.appliedConfig = slot.bootedConfig
        slot.appliedNotesJson = slot.bootedNotesJson

        if currentConfig != slot.appliedConfig {
            slot.appliedConfig = currentConfig
            controller.applySettingsJsonOn(slot.webView, configJson: currentConfig)
        }
        if currentNotesJson != slot.appliedNotesJson {
            slot.appliedNotesJson = currentNotesJson
            controller.renderHighlightsOn(slot.webView, notes: currentNotes)
        }

        if slot === activeSlot {
            let initialPendingAnchor = pendingAnchor
            let initialPendingSearch = pendingSearchQuery
            lastDispatchedAnchor = initialPendingAnchor
            lastDispatchedSearch = (initialPendingSearch?.isEmpty == false)
                ? "\(initialPendingSearch!)|\(initialPendingAnchor ?? "")"
                : nil

            if !slot.bootedSearchQuery.isEmpty && pendingSearchQuery == slot.bootedSearchQuery {
                pendingSearchQuery = nil
                onSearchHighlightApplied()
                if !(pendingAnchor?.isEmpty ?? true) {
                    pendingAnchor = nil
                    onAnchorApplied()
                }
            } else if let q = pendingSearchQuery, !q.isEmpty {
                let near: Int = {
                    if let a = pendingAnchor, a.hasPrefix("char:"), let n = Int(a.dropFirst(5)) { return n }
                    return -1
                }()
                controller.scrollToSearchQuery(q, nearOffset: near)
                pendingSearchQuery = nil
                onSearchHighlightApplied()
                if !(pendingAnchor?.isEmpty ?? true) {
                    pendingAnchor = nil
                    onAnchorApplied()
                }
            } else if !slot.bootedAnchor.isEmpty && pendingAnchor == slot.bootedAnchor {
                pendingAnchor = nil
                onAnchorApplied()
            } else if let anchor = pendingAnchor, !anchor.isEmpty {
                controller.goToAnchor(anchor)
                pendingAnchor = nil
                onAnchorApplied()
            }

            if let tts = activeTtsText, !tts.isEmpty, tts != slot.bootedTtsSnippet {
                controller.highlightTtsText(tts, autoFollow: ttsAutoFollow)
            }

            controller.bridgeReady = true
            controller.bridgeReadyTick &+= 1
            scheduleAdjacentPreload()
        }
    }

    private func handleSlotBridgeReady(_ slot: WebViewSlot) {
        guard !destroyed, !slot.loadedUrl.isEmpty, slot.sectionIndex >= 0 else { return }
        let slotConfig = configForSection(slot.sectionIndex)
        let slotNotes = notesForSection(slot.sectionIndex)
        slot.isReady = true
        slot.appliedConfig = slotConfig
        slot.appliedNotesJson = controller.encodeNotesJson(slotNotes)

        if slot === activeSlot {
            let anchor = (pendingAnchor?.isEmpty == false) ? pendingAnchor! : slot.initialAnchor
            let search = pendingSearchQuery
            lastDispatchedAnchor = pendingAnchor
            lastDispatchedSearch = (search?.isEmpty == false) ? "\(search!)|\(pendingAnchor ?? "")" : nil
            controller.initChapterOn(
                slot.webView,
                configJson: slotConfig,
                notes: slotNotes,
                anchor: anchor,
                searchQuery: search,
                ttsSnippet: activeTtsText,
                ttsAutoFollow: ttsAutoFollow
            )
            controller.bridgeReady = true
            controller.bridgeReadyTick &+= 1
            if !(pendingAnchor?.isEmpty ?? true) {
                pendingAnchor = nil
                onAnchorApplied()
            }
            if !(pendingSearchQuery?.isEmpty ?? true) {
                pendingSearchQuery = nil
                onSearchHighlightApplied()
            }
            scheduleAdjacentPreload()
        } else {
            let anchor = (slot === prevSlot) ? "__LAST__" : "char:0"
            slot.initialAnchor = anchor
            controller.initChapterOn(
                slot.webView,
                configJson: slotConfig,
                notes: slotNotes,
                anchor: anchor,
                searchQuery: nil,
                ttsSnippet: nil,
                ttsAutoFollow: false
            )
        }
    }

    private func handleSlotFirstPaintReady(_ slot: WebViewSlot) {
        guard !destroyed, !slot.loadedUrl.isEmpty else { return }
        slot.isPainted = true
        if slot === activeSlot {
            setSlotVisible(slot, visible: true, animated: true)
            if !controller.hasPaintedActiveSlot {
                controller.hasPaintedActiveSlot = true
            }
            refreshExactPaginationIfNeeded()
        } else {
            let activeTransitionDir = isDraggingBoundary ? dragDir : (isAnimatingTransition ? animDir : 0)
            let isCurrentAdj = (activeTransitionDir > 0 && slot === nextSlot)
                || (activeTransitionDir < 0 && slot === prevSlot)
            if isCurrentAdj {
                setSlotVisible(slot, visible: true, animated: false)
            }
        }
    }

    private func handleSlotPositionChanged(
        _ slot: WebViewSlot,
        pageCur: Int,
        pageTotal: Int,
        fraction: Double,
        locator: String
    ) {
        guard !destroyed else { return }
        let safeTotal = max(1, pageTotal)
        let safeCur = min(max(1, pageCur), safeTotal)
        let layoutChanged = slot.pageCur != safeCur || slot.pageTotal != safeTotal
        slot.pageCur = safeCur
        slot.pageTotal = safeTotal
        slot.fraction = fraction
        slot.locator = locator.isEmpty ? "char:0" : locator
        if slot === activeSlot {
            let prevCur = lastActivePageCur
            lastActivePageCur = safeCur
            if prevCur == Int.max {
                activePageMovingBackward = safeCur < safeTotal
            } else if safeCur != prevCur {
                activePageMovingBackward = safeCur < prevCur
            }
            onPositionChanged(safeCur, safeTotal, fraction, slot.locator)
            if layoutChanged && isHorizontalPaginated && activeSlot.isReady {
                scheduleAdjacentPreload()
            }
        }
    }

    private func handleActiveChapterBoundary(_ dir: Int) {
        guard !destroyed else { return }
        // Ignore stale JS boundary callbacks if a native cross-chapter drag/animation is
        // already in progress or just committed from the same swipe.
        if isDraggingBoundary || isAnimatingTransition || (CACurrentMediaTime() - lastChapterCommitTime) < 0.35 {
            return
        }
        let targetSec = activeSlot.sectionIndex + dir
        if isHorizontalPaginated && targetSec >= 0 && targetSec < totalSections {
            animateTurnToAdjacent(dir: dir)
        } else {
            onChapterBoundary(dir)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard !destroyed, let slot = slotForWebView(webView) else { return }
        slot.isReady = false
        slot.isPainted = false
        if slot === activeSlot {
            controller.bridgeReady = false
            controller.hasPaintedActiveSlot = false
            lastDispatchedAnchor = nil
            lastDispatchedSearch = nil
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !destroyed, let slot = slotForWebView(webView), !slot.loadedUrl.isEmpty else { return }
        let expectedUrl = slot.loadedUrl
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak slot] in
            guard let self, let slot, !self.destroyed, !slot.isReady, slot.loadedUrl == expectedUrl else { return }
            self.controller.evalOn(
                slot.webView,
                "window.ReaderBridge && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.readerBridge && window.webkit.messageHandlers.readerBridge.postMessage({fn:'onBridgeReady',args:[]})"
            )
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if let url = navigationAction.request.url,
           url.host == readerLocalHost || url.absoluteString == "about:blank"
        {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func destroyAll() {
        guard !destroyed else { return }
        destroyed = true
        schemeHandler.cancelAll()
        pendingInitialLoad = nil
        pendingMeasureWorkItem?.cancel()
        pendingMeasureWorkItem = nil
        queuedMeasureJob = nil
        cancelTransitionOnly()
        controller.detachAll()
        teardownMeasurerWebView()
        destroySlot(&prevSlot)
        destroySlot(&nextSlot)
        var optActive: WebViewSlot? = activeSlot
        activeSlot = nil
        destroySlot(&optActive)
        containerView = nil
    }
}

struct ReflowWebView: View {
    let bookId: String
    let bookTitle: String
    let format: String
    let sectionIndex: Int
    let epubSpine: [String]
    let totalSections: Int
    let contentRevision: Int
    let chineseMode: String
    let paletteBgHex: String
    let paletteFgHex: String
    let bridgeConfigJson: String
    let notes: [BookNoteDto]
    /// Marker lexicon JSON for `applyVocabMarks`.
    var vocabLexiconJson: String = "[]"
    let pendingAnchor: String?
    let pendingSearchQuery: String?
    let activeTtsText: String?
    let ttsAutoFollow: Bool
    let hasTextSelection: Bool
    let animatePageTurn: Bool
    @ObservedObject var controller: ReflowWebController

    var onTap: (Float, Float) -> Void
    var onChapterBoundary: (Int) -> Void
    var onSeamlessChapterTransition: (Int, Int, Int, Double, String) -> Void
    var onPositionChanged: (Int, Int, Double, String) -> Void
    var onSelectionChanged: (Bool, Float, Float, Float) -> Void
    var onSelectionMenuRequested: (Float, Float, Float) -> Void = { _, _, _ in }
    var onSelectionMenuDismissed: () -> Void = {}
    var onSelectionContextMenu: (Float, Float) -> Void = { _, _ in }
    var onHighlightTap: (String) -> Void
    /// Fired when a vocabulary underline is tapped.
    var onVocabTap: (String) -> Void = { _ in }
    var onImageTap: (String) -> Void
    var onFootnoteTap: (String, String, Float, Float, Float) -> Void
    var onInternalLink: (String) -> Void
    var onAnchorApplied: () -> Void
    var onSearchHighlightApplied: () -> Void
    var onExactPaginationPending: (String) -> Void = { _ in }
    var onExactPaginationReady: (String, [Int]) -> Void = { _, _ in }
    var onUserNavigate: () -> Void = {}
    var onTtsMarkVisible: () -> Void = {}

    var body: some View {
        PlatformReflowWebViewRepresentable(
            bookId: bookId,
            bookTitle: bookTitle,
            format: format,
            sectionIndex: sectionIndex,
            epubSpine: epubSpine,
            totalSections: totalSections,
            contentRevision: contentRevision,
            chineseMode: chineseMode,
            paletteBgHex: paletteBgHex,
            paletteFgHex: paletteFgHex,
            bridgeConfigJson: bridgeConfigJson,
            notes: notes,
            vocabLexiconJson: vocabLexiconJson,
            pendingAnchor: pendingAnchor,
            pendingSearchQuery: pendingSearchQuery,
            isHorizontalPaginated: true,
            animatePageTurn: animatePageTurn,
            activeTtsText: activeTtsText,
            ttsAutoFollow: ttsAutoFollow,
            hasTextSelection: hasTextSelection,
            controller: controller,
            onTap: onTap,
            onChapterBoundary: onChapterBoundary,
            onSeamlessChapterTransition: onSeamlessChapterTransition,
            onPositionChanged: onPositionChanged,
            onSelectionChanged: onSelectionChanged,
            onSelectionMenuRequested: onSelectionMenuRequested,
            onSelectionMenuDismissed: onSelectionMenuDismissed,
            onSelectionContextMenu: onSelectionContextMenu,
            onHighlightTap: onHighlightTap,
            onImageTap: onImageTap,
            onFootnoteTap: onFootnoteTap,
            onInternalLink: onInternalLink,
            onAnchorApplied: onAnchorApplied,
            onSearchHighlightApplied: onSearchHighlightApplied,
            onExactPaginationPending: onExactPaginationPending,
            onExactPaginationReady: onExactPaginationReady,
            onUserNavigate: onUserNavigate,
            onTtsMarkVisible: onTtsMarkVisible,
            onVocabTap: onVocabTap
        )
    }
}

#if os(iOS)
private struct PlatformReflowWebViewRepresentable: UIViewRepresentable {
    let bookId: String
    let bookTitle: String
    let format: String
    let sectionIndex: Int
    let epubSpine: [String]
    let totalSections: Int
    let contentRevision: Int
    let chineseMode: String
    let paletteBgHex: String
    let paletteFgHex: String
    let bridgeConfigJson: String
    let notes: [BookNoteDto]
    let vocabLexiconJson: String
    let pendingAnchor: String?
    let pendingSearchQuery: String?
    let isHorizontalPaginated: Bool
    let animatePageTurn: Bool
    let activeTtsText: String?
    let ttsAutoFollow: Bool
    let hasTextSelection: Bool
    let controller: ReflowWebController

    var onTap: (Float, Float) -> Void
    var onChapterBoundary: (Int) -> Void
    var onSeamlessChapterTransition: (Int, Int, Int, Double, String) -> Void
    var onPositionChanged: (Int, Int, Double, String) -> Void
    var onSelectionChanged: (Bool, Float, Float, Float) -> Void
    var onSelectionMenuRequested: (Float, Float, Float) -> Void = { _, _, _ in }
    var onSelectionMenuDismissed: () -> Void = {}
    var onSelectionContextMenu: (Float, Float) -> Void = { _, _ in }
    var onHighlightTap: (String) -> Void
    var onImageTap: (String) -> Void
    var onFootnoteTap: (String, String, Float, Float, Float) -> Void
    var onInternalLink: (String) -> Void
    var onAnchorApplied: () -> Void
    var onSearchHighlightApplied: () -> Void
    var onExactPaginationPending: (String) -> Void
    var onExactPaginationReady: (String, [Int]) -> Void
    var onUserNavigate: () -> Void
    var onTtsMarkVisible: () -> Void
    var onVocabTap: (String) -> Void = { _ in }

    func makeCoordinator() -> ReflowWebPagerCoordinator {
        ReflowWebPagerCoordinator(controller: controller)
    }

    func makeUIView(context: Context) -> ReflowPagerUIView {
        let view = ReflowPagerUIView(frame: .zero)
        context.coordinator.attachContainer(view, initialBgHex: paletteBgHex)
        return view
    }

    func updateUIView(_ uiView: ReflowPagerUIView, context: Context) {
        context.coordinator.syncFromSwiftUI(
            bookId: bookId,
            bookTitle: bookTitle,
            format: format,
            sectionIndex: sectionIndex,
            epubSpine: epubSpine,
            totalSections: totalSections,
            chineseMode: chineseMode,
            contentRevision: contentRevision,
            paletteBgHex: paletteBgHex,
            paletteFgHex: paletteFgHex,
            bridgeConfigJson: bridgeConfigJson,
            notes: notes,
            vocabLexiconJson: vocabLexiconJson,
            pendingAnchor: pendingAnchor,
            pendingSearchQuery: pendingSearchQuery,
            activeTtsText: activeTtsText,
            ttsAutoFollow: ttsAutoFollow,
            hasTextSelection: hasTextSelection,
            isHorizontalPaginated: isHorizontalPaginated,
            animatePageTurn: animatePageTurn,
            onTap: onTap,
            onChapterBoundary: onChapterBoundary,
            onSeamlessChapterTransition: onSeamlessChapterTransition,
            onPositionChanged: onPositionChanged,
            onSelectionChanged: onSelectionChanged,
            onSelectionMenuRequested: onSelectionMenuRequested,
            onSelectionMenuDismissed: onSelectionMenuDismissed,
            onSelectionContextMenu: onSelectionContextMenu,
            onHighlightTap: onHighlightTap,
            onImageTap: onImageTap,
            onFootnoteTap: onFootnoteTap,
            onInternalLink: onInternalLink,
            onAnchorApplied: onAnchorApplied,
            onSearchHighlightApplied: onSearchHighlightApplied,
            onExactPaginationPending: onExactPaginationPending,
            onExactPaginationReady: onExactPaginationReady,
            onUserNavigate: onUserNavigate,
            onTtsMarkVisible: onTtsMarkVisible,
            onVocabTap: onVocabTap
        )
    }

    static func dismantleUIView(_ uiView: ReflowPagerUIView, coordinator: ReflowWebPagerCoordinator) {
        coordinator.destroyAll()
    }
}
#else
private struct PlatformReflowWebViewRepresentable: NSViewRepresentable {
    let bookId: String
    let bookTitle: String
    let format: String
    let sectionIndex: Int
    let epubSpine: [String]
    let totalSections: Int
    let contentRevision: Int
    let chineseMode: String
    let paletteBgHex: String
    let paletteFgHex: String
    let bridgeConfigJson: String
    let notes: [BookNoteDto]
    let vocabLexiconJson: String
    let pendingAnchor: String?
    let pendingSearchQuery: String?
    let isHorizontalPaginated: Bool
    let animatePageTurn: Bool
    let activeTtsText: String?
    let ttsAutoFollow: Bool
    let hasTextSelection: Bool
    let controller: ReflowWebController

    var onTap: (Float, Float) -> Void
    var onChapterBoundary: (Int) -> Void
    var onSeamlessChapterTransition: (Int, Int, Int, Double, String) -> Void
    var onPositionChanged: (Int, Int, Double, String) -> Void
    var onSelectionChanged: (Bool, Float, Float, Float) -> Void
    var onSelectionMenuRequested: (Float, Float, Float) -> Void = { _, _, _ in }
    var onSelectionMenuDismissed: () -> Void = {}
    var onSelectionContextMenu: (Float, Float) -> Void = { _, _ in }
    var onHighlightTap: (String) -> Void
    var onImageTap: (String) -> Void
    var onFootnoteTap: (String, String, Float, Float, Float) -> Void
    var onInternalLink: (String) -> Void
    var onAnchorApplied: () -> Void
    var onSearchHighlightApplied: () -> Void
    var onExactPaginationPending: (String) -> Void
    var onExactPaginationReady: (String, [Int]) -> Void
    var onUserNavigate: () -> Void
    var onTtsMarkVisible: () -> Void
    var onVocabTap: (String) -> Void = { _ in }

    func makeCoordinator() -> ReflowWebPagerCoordinator {
        ReflowWebPagerCoordinator(controller: controller)
    }

    func makeNSView(context: Context) -> ReflowPagerNSView {
        let view = ReflowPagerNSView(frame: .zero)
        context.coordinator.attachContainer(view, initialBgHex: paletteBgHex)
        return view
    }

    func updateNSView(_ nsView: ReflowPagerNSView, context: Context) {
        context.coordinator.syncFromSwiftUI(
            bookId: bookId,
            bookTitle: bookTitle,
            format: format,
            sectionIndex: sectionIndex,
            epubSpine: epubSpine,
            totalSections: totalSections,
            chineseMode: chineseMode,
            contentRevision: contentRevision,
            paletteBgHex: paletteBgHex,
            paletteFgHex: paletteFgHex,
            bridgeConfigJson: bridgeConfigJson,
            notes: notes,
            vocabLexiconJson: vocabLexiconJson,
            pendingAnchor: pendingAnchor,
            pendingSearchQuery: pendingSearchQuery,
            activeTtsText: activeTtsText,
            ttsAutoFollow: ttsAutoFollow,
            hasTextSelection: hasTextSelection,
            isHorizontalPaginated: isHorizontalPaginated,
            animatePageTurn: animatePageTurn,
            onTap: onTap,
            onChapterBoundary: onChapterBoundary,
            onSeamlessChapterTransition: onSeamlessChapterTransition,
            onPositionChanged: onPositionChanged,
            onSelectionChanged: onSelectionChanged,
            onSelectionMenuRequested: onSelectionMenuRequested,
            onSelectionMenuDismissed: onSelectionMenuDismissed,
            onSelectionContextMenu: onSelectionContextMenu,
            onHighlightTap: onHighlightTap,
            onImageTap: onImageTap,
            onFootnoteTap: onFootnoteTap,
            onInternalLink: onInternalLink,
            onAnchorApplied: onAnchorApplied,
            onSearchHighlightApplied: onSearchHighlightApplied,
            onExactPaginationPending: onExactPaginationPending,
            onExactPaginationReady: onExactPaginationReady,
            onUserNavigate: onUserNavigate,
            onTtsMarkVisible: onTtsMarkVisible,
            onVocabTap: onVocabTap
        )
    }

    static func dismantleNSView(_ nsView: ReflowPagerNSView, coordinator: ReflowWebPagerCoordinator) {
        nsView.coordinator = nil
        coordinator.destroyAll()
    }
}
#endif
