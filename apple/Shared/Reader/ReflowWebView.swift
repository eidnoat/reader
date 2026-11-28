import Foundation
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
}

@MainActor
final class ReflowWebController: ObservableObject {
    weak var webView: WKWebView?
    var bridgeReady: Bool = false
    @Published var bridgeReadyTick: Int = 0

    func attach(_ webView: WKWebView) {
        self.webView = webView
    }

    func detach(_ webView: WKWebView) {
        if self.webView === webView {
            self.webView = nil
            self.bridgeReady = false
        }
    }

    func nextPage() {
        eval("window.ReaderBridge && window.ReaderBridge.nextPage()")
    }

    func prevPage() {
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
        eval("window.ReaderBridge && window.ReaderBridge.initChapter(\(qCfg), \(qNotes), \(qAnchor), \(qSearch), \(qTts), \(follow))")
    }

    func applySettingsJson(_ configJson: String) {
        let q = jsQuote(configJson)
        eval("window.ReaderBridge && window.ReaderBridge.applySettings(\(q))")
    }

    func renderHighlights(_ notes: [BookNoteDto]) {
        let q = jsQuote(encodeNotesJson(notes))
        eval("window.ReaderBridge && window.ReaderBridge.renderHighlights(\(q))")
    }

    func scrollToSearchQuery(_ query: String, nearOffset: Int = -1) {
        let q = jsQuote(query)
        eval("window.ReaderBridge && window.ReaderBridge.scrollToSearchQuery(\(q), \(nearOffset))")
    }

    func clearSelection() {
        eval("window.ReaderBridge && window.ReaderBridge.clearSelection()")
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
            completion(SelectionPayload(quote: quote, startChar: start, endChar: end))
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

    private func eval(_ script: String) {
        DispatchQueue.main.async { [weak webView] in
            webView?.evaluateJavaScript(script, completionHandler: nil)
        }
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

    private func jsQuote(_ str: String) -> String {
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

final class ReaderSchemeHandler: NSObject, WKURLSchemeHandler {
    private let lock = NSLock()
    private var activeTasks = Set<ObjectIdentifier>()

    var bookId: String = ""
    var bookTitle: String = ""
    var chineseMode: String = "none"
    var paletteBgHex: String = "#F6EFE1"
    var paletteFgHex: String = "#3A2E21"

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let taskId = ObjectIdentifier(urlSchemeTask)
        lock.lock()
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
                let headers: [String: String] = [
                    "Content-Type": contentType,
                    "Content-Length": "\(result.data.count)",
                    "Cache-Control": "no-store",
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
        return activeTasks.contains(taskId)
    }

    private func consumeActive(_ taskId: ObjectIdentifier) -> Bool {
        lock.lock()
        defer { lock.unlock() }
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
                if let bundleUrl = Bundle.main.url(forResource: "bridge", withExtension: "css", subdirectory: "reader_bridge"),
                   let data = try? Data(contentsOf: bundleUrl)
                {
                    return (200, "text/css", data)
                }
                return (404, "text/plain", Data())
            }
            if path == "/bridge/bridge.js" {
                if let bundleUrl = Bundle.main.url(forResource: "bridge", withExtension: "js", subdirectory: "reader_bridge"),
                   let data = try? Data(contentsOf: bundleUrl)
                {
                    return (200, "application/javascript", data)
                }
                return (404, "text/plain", Data())
            }

            let engine = try ReaderEngineHolder.shared.engine()

            if path.hasPrefix("/assets/font/") || path.hasPrefix("/assets/texture/") {
                let assetId = (path as NSString).lastPathComponent
                let res = try await engine.readCustomAssetBytes(assetId: assetId)
                return (200, res.mimeType, res.bytes)
            }

            let txtPrefix = "/book/\(bookId)/txt/"
            if path.hasPrefix(txtPrefix) {
                let rawIdx = String(path.dropFirst(txtPrefix.count)).replacingOccurrences(of: ".html", with: "")
                let chapterIdx = UInt32(rawIdx) ?? 0
                let article = try await engine.getTxtChapterXhtmlWithConv(
                    bookId: bookId,
                    chapterIndex: chapterIdx,
                    chineseMode: chineseMode
                )
                let html = Self.wrapTxtXhtml(title: bookTitle, article: article, bgHex: bgHex, fgHex: fgHex)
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
                if isHtml && isMainDoc, let rawStr = String(data: res.bytes, encoding: .utf8) {
                    let injected = Self.injectBridgeIntoEpubHtml(rawStr, bgHex: bgHex, fgHex: fgHex)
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

    private static func bootStyleTag(bgHex: String, fgHex: String) -> String {
        let bg = safeHex(bgHex, fallback: "#F6EFE1")
        let fg = safeHex(fgHex, fallback: "#3A2E21")
        return "<style id=\"reader-boot-style\">:root{--reader-bg:\(bg);--reader-fg:\(fg);--reader-accent:\(fg);}html,body{background-color:\(bg) !important;color:\(fg) !important;}body{opacity:0 !important;}</style>"
    }

    private static func wrapTxtXhtml(title: String, article: String, bgHex: String, fgHex: String) -> String {
        let safeTitle = title.replacingOccurrences(of: "<", with: "&lt;")
        return """
        <?xml version="1.0" encoding="utf-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head>
        <meta charset="utf-8"/>
        <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no"/>
        <title>\(safeTitle)</title>
        <link rel="stylesheet" href="\(readerLocalScheme)://\(readerLocalHost)/bridge/bridge.css"/>
        \(bootStyleTag(bgHex: bgHex, fgHex: fgHex))
        </head>
        <body>
        \(article)
        <script src="\(readerLocalScheme)://\(readerLocalHost)/bridge/bridge.js"></script>
        </body>
        </html>
        """
    }

    private static func injectBridgeIntoEpubHtml(_ rawHtml: String, bgHex: String, fgHex: String) -> String {
        let headInject = "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no\"/><link rel=\"stylesheet\" href=\"\(readerLocalScheme)://\(readerLocalHost)/bridge/bridge.css\"/>\(bootStyleTag(bgHex: bgHex, fgHex: fgHex))"
        let jsTag = "<script src=\"\(readerLocalScheme)://\(readerLocalHost)/bridge/bridge.js\"></script>"
        var html = rawHtml.replacingOccurrences(
            of: "(?i)<meta\\b[^>]*name\\s*=\\s*[\"']viewport[\"'][^>]*>",
            with: "",
            options: .regularExpression
        )
        if let headRange = html.range(of: "</head>", options: .caseInsensitive) {
            html.insert(contentsOf: headInject, at: headRange.lowerBound)
        } else {
            html = headInject + html
        }
        if let bodyRange = html.range(of: "</body>", options: .caseInsensitive) {
            html.insert(contentsOf: jsTag, at: bodyRange.lowerBound)
        } else {
            html += jsTag
        }
        return html
    }
}

#if os(iOS)
private final class ReaderPlatformWebView: WKWebView {
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        // Suppress system floating Callout menu so custom SelectionActionPill handles highlight/note/copy.
        return false
    }
}
#else
private final class ReaderMacWebView: WKWebView {
    enum ScrollAxis {
        case undecided
        case horizontal
        case vertical
    }

    var isPaginated: Bool = true
    weak var webController: ReflowWebController?

    private var gestureAxis: ScrollAxis = .undecided
    private var accumX: CGFloat = 0
    private var accumY: CGFloat = 0
    private var verticalCommitted: Bool = false
    private var lastDeltaTime: TimeInterval = 0
    private var velocityX: CGFloat = 0
    private var lastWheelFlipTime: TimeInterval = 0

    override func scrollWheel(with event: NSEvent) {
        guard isPaginated else {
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
                        webController?.macTrackpadDrag(dx: Double(accumX))
                    } else if gestureAxis == .vertical && !verticalCommitted && abs(accumY) >= 48 {
                        verticalCommitted = true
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
                    webController?.macTrackpadEnd(
                        velocityX: Double(velocityX),
                        cancelled: event.phase.contains(.cancelled)
                    )
                }
                gestureAxis = .undecided
                accumX = 0
                accumY = 0
                verticalCommitted = false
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
        if delta < 0 {
            webController?.nextPage()
        } else {
            webController?.prevPage()
        }
    }
}
#endif

final class ReflowWebCoordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    let controller: ReflowWebController
    let schemeHandler = ReaderSchemeHandler()
    var lastLoadedUrl: String?
    var latestConfigJson: String = "{}"
    var lastAppliedConfig: String?
    var lastNotes: [BookNoteDto] = []
    var latestNotesJson: String = "[]"
    var lastRenderedNotesJson: String?
    var lastPendingAnchor: String?
    var lastPendingSearch: String?
    var lastDispatchedAnchor: String?
    var lastDispatchedSearch: String?
    var lastTtsSnippet: String?
    var lastTtsAutoFollow: Bool = true

    var onBridgeReady: () -> Void = {}
    var onTap: (Float, Float) -> Void = { _, _ in }
    var onChapterBoundary: (Int) -> Void = { _ in }
    var onPositionChanged: (Int, Int, Double, String) -> Void = { _, _, _, _ in }
    var onSelectionChanged: (Bool, Float, Float, Float) -> Void = { _, _, _, _ in }
    var onHighlightTap: (String) -> Void = { _ in }
    var onImageTap: (String) -> Void = { _ in }
    var onFootnoteTap: (String, String, Float, Float, Float) -> Void = { _, _, _, _, _ in }
    var onInternalLink: (String) -> Void = { _ in }
    var onAnchorApplied: () -> Void = {}
    var onSearchHighlightApplied: () -> Void = {}

    init(controller: ReflowWebController) {
        self.controller = controller
    }

    @MainActor
    func syncAndApply(
        webView wv: WKWebView,
        bookId: String,
        bookTitle: String,
        chineseMode: String,
        paletteBgHex: String,
        paletteFgHex: String,
        chapterUrlString: String,
        bridgeConfigJson: String,
        notes: [BookNoteDto],
        pendingAnchor: String?,
        pendingSearchQuery: String?,
        activeTtsText: String?,
        ttsAutoFollow: Bool,
        onTap: @escaping (Float, Float) -> Void,
        onChapterBoundary: @escaping (Int) -> Void,
        onPositionChanged: @escaping (Int, Int, Double, String) -> Void,
        onSelectionChanged: @escaping (Bool, Float, Float, Float) -> Void,
        onHighlightTap: @escaping (String) -> Void,
        onImageTap: @escaping (String) -> Void,
        onFootnoteTap: @escaping (String, String, Float, Float, Float) -> Void,
        onInternalLink: @escaping (String) -> Void,
        onAnchorApplied: @escaping () -> Void,
        onSearchHighlightApplied: @escaping () -> Void
    ) {
        schemeHandler.bookId = bookId
        schemeHandler.bookTitle = bookTitle
        schemeHandler.chineseMode = chineseMode
        schemeHandler.paletteBgHex = paletteBgHex
        schemeHandler.paletteFgHex = paletteFgHex

        latestConfigJson = bridgeConfigJson
        lastNotes = notes
        latestNotesJson = controller.encodeNotesJson(notes)
        lastPendingAnchor = pendingAnchor
        lastPendingSearch = pendingSearchQuery
        lastTtsSnippet = activeTtsText
        lastTtsAutoFollow = ttsAutoFollow
        self.onTap = onTap
        self.onChapterBoundary = onChapterBoundary
        self.onPositionChanged = onPositionChanged
        self.onSelectionChanged = onSelectionChanged
        self.onHighlightTap = onHighlightTap
        self.onImageTap = onImageTap
        self.onFootnoteTap = onFootnoteTap
        self.onInternalLink = onInternalLink
        self.onAnchorApplied = onAnchorApplied
        self.onSearchHighlightApplied = onSearchHighlightApplied

        if lastLoadedUrl != chapterUrlString, let url = URL(string: chapterUrlString) {
            lastLoadedUrl = chapterUrlString
            controller.bridgeReady = false
            lastAppliedConfig = nil
            lastRenderedNotesJson = nil
            lastDispatchedAnchor = nil
            lastDispatchedSearch = nil
            wv.load(URLRequest(url: url))
            return
        }

        guard controller.bridgeReady else { return }

        if lastAppliedConfig != bridgeConfigJson {
            lastAppliedConfig = bridgeConfigJson
            controller.applySettingsJson(bridgeConfigJson)
        }
        if lastRenderedNotesJson != latestNotesJson {
            lastRenderedNotesJson = latestNotesJson
            controller.renderHighlights(notes)
        }

        if let q = pendingSearchQuery, !q.isEmpty {
            let key = "\(q)|\(pendingAnchor ?? "")"
            if lastDispatchedSearch != key {
                lastDispatchedSearch = key
                let near: Int = {
                    if let a = pendingAnchor, a.hasPrefix("char:"), let n = Int(a.dropFirst(5)) { return n }
                    return -1
                }()
                controller.scrollToSearchQuery(q, nearOffset: near)
                DispatchQueue.main.async {
                    onSearchHighlightApplied()
                    onAnchorApplied()
                }
            }
        } else if let anchor = pendingAnchor, !anchor.isEmpty {
            if lastDispatchedAnchor != anchor {
                lastDispatchedAnchor = anchor
                controller.goToAnchor(anchor)
                DispatchQueue.main.async {
                    onAnchorApplied()
                }
            }
        } else {
            lastDispatchedAnchor = nil
            lastDispatchedSearch = nil
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let dict = message.body as? [String: Any],
              let fn = dict["fn"] as? String
        else { return }
        let args = dict["args"] as? [Any] ?? []

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch fn {
            case "onTouchHeartbeat":
                break
            case "onBridgeReady":
                let cfg = self.latestConfigJson
                let notes = self.lastNotes
                let notesJson = self.latestNotesJson
                self.lastAppliedConfig = cfg
                self.lastRenderedNotesJson = notesJson
                self.lastDispatchedAnchor = self.lastPendingAnchor
                self.lastDispatchedSearch = self.lastPendingSearch
                self.controller.initChapter(
                    configJson: cfg,
                    notes: notes,
                    anchor: self.lastPendingAnchor,
                    searchQuery: self.lastPendingSearch,
                    ttsSnippet: self.lastTtsSnippet,
                    ttsAutoFollow: self.lastTtsAutoFollow
                )
                self.controller.bridgeReady = true
                self.controller.bridgeReadyTick &+= 1
                self.onBridgeReady()
                self.onAnchorApplied()
                self.onSearchHighlightApplied()
            case "onTap":
                let nx = (args.first as? NSNumber)?.floatValue ?? 0.5
                let ny = (args.dropFirst().first as? NSNumber)?.floatValue ?? 0.5
                self.onTap(nx, ny)
            case "onChapterBoundary":
                let dir = (args.first as? NSNumber)?.intValue ?? 1
                self.onChapterBoundary(dir)
            case "onPositionChanged":
                let cur = (args.count > 0 ? (args[0] as? NSNumber)?.intValue : nil) ?? 1
                let tot = (args.count > 1 ? (args[1] as? NSNumber)?.intValue : nil) ?? 1
                let frac = (args.count > 2 ? (args[2] as? NSNumber)?.doubleValue : nil) ?? 0.0
                let loc = (args.count > 3 ? args[3] as? String : nil) ?? "char:0"
                self.onPositionChanged(cur, tot, frac, loc)
            case "onSelectionChanged":
                let hasSel = (args.count > 0 ? (args[0] as? NSNumber)?.boolValue : nil) ?? false
                let nx = (args.count > 1 ? (args[1] as? NSNumber)?.floatValue : nil) ?? 0.5
                let top = (args.count > 2 ? (args[2] as? NSNumber)?.floatValue : nil) ?? 0.0
                let bot = (args.count > 3 ? (args[3] as? NSNumber)?.floatValue : nil) ?? 0.0
                self.onSelectionChanged(hasSel, nx, top, bot)
            case "onHighlightTap":
                if let noteId = args.first as? String {
                    self.onHighlightTap(noteId)
                }
            case "onImageTap":
                if let src = args.first as? String {
                    self.onImageTap(src)
                }
            case "onFootnoteTap":
                let label = (args.count > 0 ? args[0] as? String : nil) ?? ""
                let body = (args.count > 1 ? args[1] as? String : nil) ?? ""
                let nx = (args.count > 2 ? (args[2] as? NSNumber)?.floatValue : nil) ?? 0.5
                let top = (args.count > 3 ? (args[3] as? NSNumber)?.floatValue : nil) ?? 0.45
                let bot = (args.count > 4 ? (args[4] as? NSNumber)?.floatValue : nil) ?? 0.5
                self.onFootnoteTap(label, body, nx, top, bot)
            case "onInternalLink":
                if let href = args.first as? String {
                    self.onInternalLink(href)
                }
            default:
                break
            }
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        controller.bridgeReady = false
        lastDispatchedAnchor = nil
        lastDispatchedSearch = nil
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if let url = navigationAction.request.url, url.host == readerLocalHost {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }
}

struct ReflowWebView: View {
    let bookId: String
    let bookTitle: String
    let format: String
    let sectionIndex: Int
    let epubSpine: [String]
    let contentRevision: Int
    let chineseMode: String
    let paletteBgHex: String
    let paletteFgHex: String
    let bridgeConfigJson: String
    let notes: [BookNoteDto]
    let pendingAnchor: String?
    let pendingSearchQuery: String?
    let readingFlow: String
    let writingMode: String
    let activeTtsText: String?
    let ttsAutoFollow: Bool
    @ObservedObject var controller: ReflowWebController

    var onTap: (Float, Float) -> Void
    var onChapterBoundary: (Int) -> Void
    var onPositionChanged: (Int, Int, Double, String) -> Void
    var onSelectionChanged: (Bool, Float, Float, Float) -> Void
    var onHighlightTap: (String) -> Void
    var onImageTap: (String) -> Void
    var onFootnoteTap: (String, String, Float, Float, Float) -> Void
    var onInternalLink: (String) -> Void
    var onAnchorApplied: () -> Void
    var onSearchHighlightApplied: () -> Void

    private var chapterUrlString: String {
        let baseUrl: String
        if format.caseInsensitiveCompare("EPUB") == .orderedSame {
            let rawHref = (sectionIndex >= 0 && sectionIndex < epubSpine.count) ? epubSpine[sectionIndex] : ""
            let encoded = rawHref.split(separator: "/").map {
                String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
            }.joined(separator: "/")
            baseUrl = "\(readerLocalScheme)://\(readerLocalHost)/book/\(bookId)/epub/\(encoded)?reader_frame=1"
        } else {
            baseUrl = "\(readerLocalScheme)://\(readerLocalHost)/book/\(bookId)/txt/\(sectionIndex).html"
        }
        return "\(baseUrl)\(baseUrl.contains("?") ? "&" : "?")v=\(contentRevision)-\(chineseMode)"
    }

    var body: some View {
        PlatformReflowWebViewRepresentable(
            bookId: bookId,
            bookTitle: bookTitle,
            chineseMode: chineseMode,
            paletteBgHex: paletteBgHex,
            paletteFgHex: paletteFgHex,
            chapterUrlString: chapterUrlString,
            bridgeConfigJson: bridgeConfigJson,
            notes: notes,
            pendingAnchor: pendingAnchor,
            pendingSearchQuery: pendingSearchQuery,
            isPaginated: readingFlow == "paginated" && writingMode != "vertical-rl",
            activeTtsText: activeTtsText,
            ttsAutoFollow: ttsAutoFollow,
            controller: controller,
            onTap: onTap,
            onChapterBoundary: onChapterBoundary,
            onPositionChanged: onPositionChanged,
            onSelectionChanged: onSelectionChanged,
            onHighlightTap: onHighlightTap,
            onImageTap: onImageTap,
            onFootnoteTap: onFootnoteTap,
            onInternalLink: onInternalLink,
            onAnchorApplied: onAnchorApplied,
            onSearchHighlightApplied: onSearchHighlightApplied
        )
    }
}

#if os(iOS)
private struct PlatformReflowWebViewRepresentable: UIViewRepresentable {
    let bookId: String
    let bookTitle: String
    let chineseMode: String
    let paletteBgHex: String
    let paletteFgHex: String
    let chapterUrlString: String
    let bridgeConfigJson: String
    let notes: [BookNoteDto]
    let pendingAnchor: String?
    let pendingSearchQuery: String?
    let isPaginated: Bool
    let activeTtsText: String?
    let ttsAutoFollow: Bool
    let controller: ReflowWebController

    var onTap: (Float, Float) -> Void
    var onChapterBoundary: (Int) -> Void
    var onPositionChanged: (Int, Int, Double, String) -> Void
    var onSelectionChanged: (Bool, Float, Float, Float) -> Void
    var onHighlightTap: (String) -> Void
    var onImageTap: (String) -> Void
    var onFootnoteTap: (String, String, Float, Float, Float) -> Void
    var onInternalLink: (String) -> Void
    var onAnchorApplied: () -> Void
    var onSearchHighlightApplied: () -> Void

    func makeCoordinator() -> ReflowWebCoordinator {
        ReflowWebCoordinator(controller: controller)
    }

    func makeUIView(context: Context) -> WKWebView {
        let coord = context.coordinator
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(coord.schemeHandler, forURLScheme: readerLocalScheme)
        config.userContentController.add(coord, name: "readerBridge")
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = true
        config.defaultWebpagePreferences = prefs

        let wv = ReaderPlatformWebView(frame: .zero, configuration: config)
        wv.isOpaque = false
        wv.backgroundColor = .clear
        wv.scrollView.backgroundColor = .clear
        wv.scrollView.bounces = false
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.allowsBackForwardNavigationGestures = false
        wv.navigationDelegate = coord
        controller.attach(wv)
        return wv
    }

    func updateUIView(_ wv: WKWebView, context: Context) {
        wv.scrollView.isScrollEnabled = !isPaginated
        context.coordinator.syncAndApply(
            webView: wv,
            bookId: bookId,
            bookTitle: bookTitle,
            chineseMode: chineseMode,
            paletteBgHex: paletteBgHex,
            paletteFgHex: paletteFgHex,
            chapterUrlString: chapterUrlString,
            bridgeConfigJson: bridgeConfigJson,
            notes: notes,
            pendingAnchor: pendingAnchor,
            pendingSearchQuery: pendingSearchQuery,
            activeTtsText: activeTtsText,
            ttsAutoFollow: ttsAutoFollow,
            onTap: onTap,
            onChapterBoundary: onChapterBoundary,
            onPositionChanged: onPositionChanged,
            onSelectionChanged: onSelectionChanged,
            onHighlightTap: onHighlightTap,
            onImageTap: onImageTap,
            onFootnoteTap: onFootnoteTap,
            onInternalLink: onInternalLink,
            onAnchorApplied: onAnchorApplied,
            onSearchHighlightApplied: onSearchHighlightApplied
        )
    }

    static func dismantleUIView(_ wv: WKWebView, coordinator: ReflowWebCoordinator) {
        wv.configuration.userContentController.removeScriptMessageHandler(forName: "readerBridge")
        coordinator.controller.detach(wv)
    }
}
#else
private struct PlatformReflowWebViewRepresentable: NSViewRepresentable {
    let bookId: String
    let bookTitle: String
    let chineseMode: String
    let paletteBgHex: String
    let paletteFgHex: String
    let chapterUrlString: String
    let bridgeConfigJson: String
    let notes: [BookNoteDto]
    let pendingAnchor: String?
    let pendingSearchQuery: String?
    let isPaginated: Bool
    let activeTtsText: String?
    let ttsAutoFollow: Bool
    let controller: ReflowWebController

    var onTap: (Float, Float) -> Void
    var onChapterBoundary: (Int) -> Void
    var onPositionChanged: (Int, Int, Double, String) -> Void
    var onSelectionChanged: (Bool, Float, Float, Float) -> Void
    var onHighlightTap: (String) -> Void
    var onImageTap: (String) -> Void
    var onFootnoteTap: (String, String, Float, Float, Float) -> Void
    var onInternalLink: (String) -> Void
    var onAnchorApplied: () -> Void
    var onSearchHighlightApplied: () -> Void

    func makeCoordinator() -> ReflowWebCoordinator {
        ReflowWebCoordinator(controller: controller)
    }

    func makeNSView(context: Context) -> ReaderMacWebView {
        let coord = context.coordinator
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(coord.schemeHandler, forURLScheme: readerLocalScheme)
        config.userContentController.add(coord, name: "readerBridge")
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = true
        config.defaultWebpagePreferences = prefs

        let wv = ReaderMacWebView(frame: .zero, configuration: config)
        wv.setValue(false, forKey: "drawsBackground")
        wv.allowsBackForwardNavigationGestures = false
        wv.isPaginated = isPaginated
        wv.webController = controller
        wv.navigationDelegate = coord
        controller.attach(wv)
        return wv
    }

    func updateNSView(_ wv: ReaderMacWebView, context: Context) {
        wv.isPaginated = isPaginated
        wv.webController = controller
        context.coordinator.syncAndApply(
            webView: wv,
            bookId: bookId,
            bookTitle: bookTitle,
            chineseMode: chineseMode,
            paletteBgHex: paletteBgHex,
            paletteFgHex: paletteFgHex,
            chapterUrlString: chapterUrlString,
            bridgeConfigJson: bridgeConfigJson,
            notes: notes,
            pendingAnchor: pendingAnchor,
            pendingSearchQuery: pendingSearchQuery,
            activeTtsText: activeTtsText,
            ttsAutoFollow: ttsAutoFollow,
            onTap: onTap,
            onChapterBoundary: onChapterBoundary,
            onPositionChanged: onPositionChanged,
            onSelectionChanged: onSelectionChanged,
            onHighlightTap: onHighlightTap,
            onImageTap: onImageTap,
            onFootnoteTap: onFootnoteTap,
            onInternalLink: onInternalLink,
            onAnchorApplied: onAnchorApplied,
            onSearchHighlightApplied: onSearchHighlightApplied
        )
    }

    static func dismantleNSView(_ wv: ReaderMacWebView, coordinator: ReflowWebCoordinator) {
        wv.configuration.userContentController.removeScriptMessageHandler(forName: "readerBridge")
        coordinator.controller.detach(wv)
    }
}
#endif
