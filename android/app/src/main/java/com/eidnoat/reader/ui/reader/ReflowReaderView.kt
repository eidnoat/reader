package com.eidnoat.reader.ui.reader

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Color
import android.graphics.Point
import android.graphics.Rect
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.ActionMode
import android.view.Menu
import android.view.MenuInflater
import android.view.MotionEvent
import android.view.ScrollCaptureTarget
import android.view.View
import android.view.ViewGroup
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.PopupMenu
import androidx.annotation.Keep
import androidx.annotation.RequiresApi
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.viewinterop.AndroidView
import com.eidnoat.reader.core.ReaderCoreHolder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import uniffi.reader_ffi.BookNoteDto
import java.io.ByteArrayInputStream
import java.lang.ref.WeakReference
import java.util.function.Consumer
import kotlin.math.abs

private const val LOCAL_HOST = "reader.local"

data class SelectionPayload(
    val quote: String,
    val startChar: Int,
    val endChar: Int,
)

class ReflowWebController {
    private var webViewRef: WeakReference<WebView>? = null
    internal var bridgeReady: Boolean = false
    var bridgeReadyTick: Int by mutableIntStateOf(0)
        internal set

    internal fun attach(webView: WebView) {
        webViewRef = WeakReference(webView)
    }

    internal fun detach() {
        webViewRef = null
        bridgeReady = false
    }

    fun nextPage() {
        eval("window.ReaderBridge && window.ReaderBridge.nextPage()")
    }

    fun prevPage() {
        eval("window.ReaderBridge && window.ReaderBridge.prevPage()")
    }

    fun goToLastPage() {
        eval("window.ReaderBridge && window.ReaderBridge.goToLastPage()")
    }

    fun goToFraction(fraction: Double) {
        eval("window.ReaderBridge && window.ReaderBridge.goToFraction($fraction)")
    }

    fun goToAnchor(locator: String) {
        val quoted = JSONObject.quote(locator)
        eval("window.ReaderBridge && window.ReaderBridge.goToAnchor($quoted)")
    }

    fun initChapter(
        configJson: String,
        notes: List<BookNoteDto>,
        anchor: String?,
        searchQuery: String?,
        ttsSnippet: String? = null,
        ttsAutoFollow: Boolean = true,
    ) {
        val qCfg = JSONObject.quote(configJson)
        val qNotes = JSONObject.quote(encodeNotesJson(notes))
        val qAnchor = JSONObject.quote(anchor.orEmpty())
        val qSearch = JSONObject.quote(searchQuery.orEmpty())
        val qTts = JSONObject.quote(ttsSnippet.orEmpty())
        val follow = if (ttsAutoFollow) "true" else "false"
        eval("window.ReaderBridge && window.ReaderBridge.initChapter($qCfg, $qNotes, $qAnchor, $qSearch, $qTts, $follow)")
    }

    fun applySettingsJson(configJson: String) {
        val quoted = JSONObject.quote(configJson)
        eval("window.ReaderBridge && window.ReaderBridge.applySettings($quoted)")
    }

    fun renderHighlights(notes: List<BookNoteDto>) {
        val quoted = JSONObject.quote(encodeNotesJson(notes))
        eval("window.ReaderBridge && window.ReaderBridge.renderHighlights($quoted)")
    }

    private fun encodeNotesJson(notes: List<BookNoteDto>): String {
        val arr = JSONArray()
        notes.forEach { n ->
            if (n.locator.startsWith("range:")) {
                arr.put(
                    JSONObject().apply {
                        put("noteId", n.noteId)
                        put("locator", n.locator)
                        put("color", n.color)
                        put("style", n.style)
                    },
                )
            }
        }
        return arr.toString()
    }

    fun scrollToSearchQuery(query: String, nearOffset: Int = -1) {
        val quoted = JSONObject.quote(query)
        eval("window.ReaderBridge && window.ReaderBridge.scrollToSearchQuery($quoted, $nearOffset)")
    }

    fun extractSelection(onResult: (SelectionPayload?) -> Unit) {
        val wv = webViewRef?.get() ?: return onResult(null)
        wv.evaluateJavascript("window.ReaderBridge ? window.ReaderBridge.getSelectionJson() : ''") { raw ->
            val payload = runCatching {
                val jsonStr = (JSONTokener(raw ?: "null").nextValue() as? String)?.trim()
                if (jsonStr.isNullOrEmpty()) return@runCatching null
                val obj = JSONObject(jsonStr)
                val quote = obj.optString("quote").trim()
                if (quote.isEmpty()) return@runCatching null
                SelectionPayload(
                    quote = quote,
                    startChar = obj.optInt("startChar", 0),
                    endChar = obj.optInt("endChar", 0),
                )
            }.getOrNull()
            onResult(payload)
        }
    }

    fun clearSelection() {
        eval("window.ReaderBridge && window.ReaderBridge.clearSelection()")
    }

    fun highlightTtsText(snippet: String, autoFollow: Boolean) {
        val quoted = JSONObject.quote(snippet)
        val follow = if (autoFollow) "true" else "false"
        eval("window.ReaderBridge && window.ReaderBridge.highlightTtsText($quoted, $follow)")
    }

    fun clearTtsHighlight() {
        eval("window.ReaderBridge && window.ReaderBridge.clearTtsHighlight()")
    }

    fun recoverInputState() {
        eval("window.ReaderBridge && window.ReaderBridge.recoverInputState()")
    }

    fun recoverFromScreenshot(forcePauseResume: Boolean = false) {
        val wv = webViewRef?.get() ?: return
        if (wv is ReaderWebView) {
            wv.recoverFromScreenshot(forcePauseResume = forcePauseResume)
        } else {
            recoverInputState()
        }
    }

    fun getVisibleAnchorSnippet(onResult: (String) -> Unit) {
        val wv = webViewRef?.get() ?: return onResult("")
        wv.evaluateJavascript("window.ReaderBridge ? window.ReaderBridge.getVisibleAnchorSnippet() : ''") { raw ->
            val snippet = runCatching {
                (JSONTokener(raw ?: "\"\"").nextValue() as? String).orEmpty()
            }.getOrDefault("")
            onResult(snippet)
        }
    }

    private fun eval(script: String) {
        val wv = webViewRef?.get() ?: return
        wv.post { wv.evaluateJavascript(script, null) }
    }
}

@Keep
class NativeJsCallbacks(
    private val dispatch: (() -> Unit) -> Unit,
    private val onReadyCallback: () -> Unit,
    private val onTapCallback: (Float, Float) -> Unit,
    private val onChapterBoundaryCallback: (Int) -> Unit,
    private val onPositionChangedCallback: (Int, Int, Double, String) -> Unit,
    private val onSelectionChangedCallback: (Boolean, Float, Float, Float) -> Unit,
    private val onHighlightTapCallback: (String) -> Unit,
    private val onImageTapCallback: (String) -> Unit,
    private val onFootnoteTapCallback: (String, String, Float, Float, Float) -> Unit,
    private val onInternalLinkCallback: (String) -> Unit,
    private val onTouchHeartbeatCallback: () -> Unit = {},
) {
    constructor(
        mainHandler: Handler,
        onReadyCallback: () -> Unit,
        onTapCallback: (Float, Float) -> Unit,
        onChapterBoundaryCallback: (Int) -> Unit,
        onPositionChangedCallback: (Int, Int, Double, String) -> Unit,
        onSelectionChangedCallback: (Boolean, Float, Float, Float) -> Unit,
        onHighlightTapCallback: (String) -> Unit,
        onImageTapCallback: (String) -> Unit,
        onFootnoteTapCallback: (String, String, Float, Float, Float) -> Unit,
        onInternalLinkCallback: (String) -> Unit,
        onTouchHeartbeatCallback: () -> Unit = {},
    ) : this(
        dispatch = { block -> mainHandler.post(block) },
        onReadyCallback = onReadyCallback,
        onTapCallback = onTapCallback,
        onChapterBoundaryCallback = onChapterBoundaryCallback,
        onPositionChangedCallback = onPositionChangedCallback,
        onSelectionChangedCallback = onSelectionChangedCallback,
        onHighlightTapCallback = onHighlightTapCallback,
        onImageTapCallback = onImageTapCallback,
        onFootnoteTapCallback = onFootnoteTapCallback,
        onInternalLinkCallback = onInternalLinkCallback,
        onTouchHeartbeatCallback = onTouchHeartbeatCallback,
    )

    @JavascriptInterface
    fun onTouchHeartbeat() {
        onTouchHeartbeatCallback()
    }

    @JavascriptInterface
    fun onBridgeReady() {
        dispatch { onReadyCallback() }
    }

    @JavascriptInterface
    fun onTap(normX: Double, normY: Double) {
        dispatch { onTapCallback(normX.toFloat(), normY.toFloat()) }
    }

    @JavascriptInterface
    fun onChapterBoundary(dir: Int) {
        dispatch { onChapterBoundaryCallback(dir) }
    }

    @JavascriptInterface
    fun onPositionChanged(pageCur: Int, pageTotal: Int, fraction: Double, locator: String) {
        dispatch { onPositionChangedCallback(pageCur, pageTotal, fraction, locator) }
    }

    @JavascriptInterface
    fun onSelectionChanged(hasSelection: Boolean, normX: Double, normTop: Double, normBottom: Double) {
        dispatch {
            onSelectionChangedCallback(
                hasSelection,
                normX.toFloat(),
                normTop.toFloat(),
                normBottom.toFloat(),
            )
        }
    }

    @JavascriptInterface
    fun onHighlightTap(noteId: String) {
        dispatch { onHighlightTapCallback(noteId) }
    }

    @JavascriptInterface
    fun onImageTap(src: String) {
        dispatch { onImageTapCallback(src) }
    }

    @JavascriptInterface
    fun onFootnoteTap(label: String, text: String, normX: Double, normTop: Double, normBottom: Double) {
        dispatch {
            onFootnoteTapCallback(
                label,
                text,
                normX.toFloat(),
                normTop.toFloat(),
                normBottom.toFloat(),
            )
        }
    }

    @JavascriptInterface
    fun onInternalLink(href: String) {
        dispatch { onInternalLinkCallback(href) }
    }
}

private val HEX_COLOR_REGEX = Regex("""^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$""")

private fun safeCssHex(raw: String, fallback: String): String =
    if (HEX_COLOR_REGEX.matches(raw.trim())) raw.trim() else fallback

private fun parseAndroidHexColor(raw: String, fallback: Int): Int =
    runCatching { Color.parseColor(safeCssHex(raw, "")) }.getOrDefault(fallback)

private fun bootStyleTag(bgHex: String, fgHex: String): String {
    val bg = safeCssHex(bgHex, "#F6EFE1")
    val fg = safeCssHex(fgHex, "#3A2E21")
    return """<style id="reader-boot-style">:root{--reader-bg:$bg;--reader-fg:$fg;--reader-accent:$fg;}html,body{background-color:$bg !important;color:$fg !important;}body{opacity:0 !important;}</style>"""
}

private fun wrapTxtXhtml(title: String, articleXhtml: String, bgHex: String, fgHex: String): String =
    """<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no"/>
<title>${title.replace("<", "&lt;")}</title>
<link rel="stylesheet" href="https://$LOCAL_HOST/bridge/bridge.css"/>
${bootStyleTag(bgHex, fgHex)}
</head>
<body>
$articleXhtml
<script src="https://$LOCAL_HOST/bridge/bridge.js"></script>
</body>
</html>"""

private val VIEWPORT_META_REGEX = Regex("""<meta\b[^>]*name\s*=\s*["']viewport["'][^>]*>""", RegexOption.IGNORE_CASE)

private fun injectBridgeIntoEpubHtml(rawHtml: String, bgHex: String, fgHex: String): String {
    val headInject = """<meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no"/><link rel="stylesheet" href="https://$LOCAL_HOST/bridge/bridge.css"/>${bootStyleTag(bgHex, fgHex)}"""
    val jsTag = """<script src="https://$LOCAL_HOST/bridge/bridge.js"></script>"""
    var html = VIEWPORT_META_REGEX.replace(rawHtml, "")
    val headClose = Regex("</head>", RegexOption.IGNORE_CASE).find(html)
    html = if (headClose != null) {
        html.substring(0, headClose.range.first) + headInject + html.substring(headClose.range.first)
    } else {
        headInject + html
    }
    val bodyClose = Regex("</body>", RegexOption.IGNORE_CASE).find(html)
    html = if (bodyClose != null) {
        html.substring(0, bodyClose.range.first) + jsTag + html.substring(bodyClose.range.first)
    } else {
        html + jsTag
    }
    return html
}

private fun localResponse(mime: String, bytes: ByteArray): WebResourceResponse {
    val resp = WebResourceResponse(mime, "utf-8", ByteArrayInputStream(bytes))
    resp.responseHeaders = mapOf(
        "Access-Control-Allow-Origin" to "https://$LOCAL_HOST",
        "Cache-Control" to "no-store",
    )
    return resp
}

private fun interceptLocalRequest(
    context: Context,
    request: WebResourceRequest,
    bookId: String,
    bookTitle: String,
    chineseModeProvider: () -> String,
    paletteProvider: () -> Pair<String, String>,
): WebResourceResponse? {
    val url = request.url
    if (url.host != LOCAL_HOST) {
        // Block external network requests from untrusted book HTML.
        return WebResourceResponse(
            "text/plain",
            "utf-8",
            403,
            "Blocked",
            emptyMap(),
            ByteArrayInputStream(ByteArray(0)),
        )
    }
    val path = url.path.orEmpty()
    return runCatching {
        val appCtx = context.applicationContext
        val engine = ReaderCoreHolder.engine()
        when {
            path == "/bridge/bridge.css" -> {
                val bytes = appCtx.assets.open("reader_bridge/bridge.css").use { it.readBytes() }
                localResponse("text/css", bytes)
            }
            path == "/bridge/bridge.js" -> {
                val bytes = appCtx.assets.open("reader_bridge/bridge.js").use { it.readBytes() }
                localResponse("application/javascript", bytes)
            }
            path.startsWith("/assets/font/") || path.startsWith("/assets/texture/") -> {
                val assetId = path.substringAfterLast('/')
                val res = runBlocking(Dispatchers.IO) { engine.readCustomAssetBytes(assetId) }
                localResponse(res.mimeType, res.bytes)
            }
            path.startsWith("/book/$bookId/txt/") -> {
                val idxStr = path.removePrefix("/book/$bookId/txt/").removeSuffix(".html")
                val chapterIdx = idxStr.toUIntOrNull() ?: 0u
                val conv = chineseModeProvider()
                val (bgHex, fgHex) = paletteProvider()
                val article = runBlocking(Dispatchers.IO) {
                    engine.getTxtChapterXhtmlWithConv(bookId, chapterIdx, conv)
                }
                localResponse("text/html", wrapTxtXhtml(bookTitle, article, bgHex, fgHex).toByteArray(Charsets.UTF_8))
            }
            path.startsWith("/book/$bookId/epub/") -> {
                val relHref = Uri.decode(path.removePrefix("/book/$bookId/epub/"))
                val conv = chineseModeProvider()
                val (bgHex, fgHex) = paletteProvider()
                val res = runBlocking(Dispatchers.IO) {
                    engine.readEpubResourceWithConv(bookId, relHref, conv)
                }
                val isHtmlDoc = res.mimeType == "application/xhtml+xml" || res.mimeType == "text/html"
                if (isHtmlDoc && (request.isForMainFrame || url.getQueryParameter("reader_frame") == "1")) {
                    val injected = injectBridgeIntoEpubHtml(res.bytes.toString(Charsets.UTF_8), bgHex, fgHex)
                    localResponse("text/html", injected.toByteArray(Charsets.UTF_8))
                } else {
                    localResponse(res.mimeType, res.bytes)
                }
            }
            else -> WebResourceResponse(
                "text/plain",
                "utf-8",
                404,
                "Not Found",
                emptyMap(),
                ByteArrayInputStream(ByteArray(0)),
            )
        }
    }.getOrElse { err ->
        if (!request.isForMainFrame) {
            WebResourceResponse(
                "text/plain",
                "utf-8",
                404,
                "Not Found",
                emptyMap(),
                ByteArrayInputStream(ByteArray(0)),
            )
        } else {
            val msg = "<html><body><pre>${err.message}</pre></body></html>".toByteArray(Charsets.UTF_8)
            localResponse("text/html", msg)
        }
    }
}

/** Suppresses the Android floating selection ActionMode menu and prevents screenshot/scroll-capture freezes. */
private class ReaderWebView(context: Context) : WebView(context) {
    @Volatile
    private var lastJsTouchHeartbeatMs: Long = 0L
    @Volatile
    private var missedJsTouchCount = 0
    var bridgeReadyProvider: () -> Boolean = { false }
    var fallbackTapHandler: (Float, Float) -> Unit = { _, _ -> }
    var requestReloadHandler: () -> Unit = {}

    private var pointerStreamActive = false
    private var suppressUntilStreamEnds = false
    private var gestureValidSinglePointer = false
    private var gestureDownTimeMs = 0L
    private var gestureDownX = 0f
    private var gestureDownY = 0f

    init {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            scrollCaptureHint = View.SCROLL_CAPTURE_HINT_EXCLUDE
        }
    }

    @RequiresApi(Build.VERSION_CODES.S)
    override fun onScrollCaptureSearch(
        localVisibleRect: Rect,
        windowOffset: Point,
        targets: Consumer<ScrollCaptureTarget>,
    ) {
        // Deliberately do not register any ScrollCaptureTarget so OEM long-screenshot hooks leave WebView alone.
    }

    fun markJsTouchHeartbeat() {
        lastJsTouchHeartbeatMs = SystemClock.uptimeMillis()
        missedJsTouchCount = 0
    }

    private fun dispatchSyntheticCancel() {
        if (!pointerStreamActive) return
        val now = SystemClock.uptimeMillis()
        val cancel = MotionEvent.obtain(now, now, MotionEvent.ACTION_CANCEL, 0f, 0f, 0)
        runCatching { super.onTouchEvent(cancel) }
        cancel.recycle()
        pointerStreamActive = false
    }

    fun recoverFromScreenshot(forcePauseResume: Boolean = false) {
        post {
            suppressUntilStreamEnds = false
            gestureValidSinglePointer = false
            dispatchSyntheticCancel()
            parent?.requestDisallowInterceptTouchEvent(false)
            if (forcePauseResume) {
                onPause()
            }
            onResume()
            resumeTimers()
            invalidate()
            evaluateJavascript("window.ReaderBridge && window.ReaderBridge.recoverInputState()", null)
        }
    }

    override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
        super.onWindowFocusChanged(hasWindowFocus)
        if (hasWindowFocus) {
            recoverFromScreenshot(forcePauseResume = false)
        } else {
            evaluateJavascript("window.ReaderBridge && window.ReaderBridge.recoverInputState()", null)
        }
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        val action = event.actionMasked
        if (action == MotionEvent.ACTION_DOWN) {
            if (pointerStreamActive) {
                dispatchSyntheticCancel()
            }
            suppressUntilStreamEnds = false
            pointerStreamActive = true
            gestureValidSinglePointer = true
            gestureDownTimeMs = event.eventTime
            gestureDownX = event.x
            gestureDownY = event.y
            return super.onTouchEvent(event)
        }

        if (suppressUntilStreamEnds) {
            if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) {
                suppressUntilStreamEnds = false
                pointerStreamActive = false
            }
            return true
        }

        if (action == MotionEvent.ACTION_POINTER_DOWN || event.pointerCount >= 2) {
            suppressUntilStreamEnds = true
            gestureValidSinglePointer = false
            dispatchSyntheticCancel()
            post {
                evaluateJavascript("window.ReaderBridge && window.ReaderBridge.recoverInputState()", null)
            }
            return true
        }

        if (action == MotionEvent.ACTION_CANCEL) {
            pointerStreamActive = false
            gestureValidSinglePointer = false
            val handled = super.onTouchEvent(event)
            post {
                evaluateJavascript("window.ReaderBridge && window.ReaderBridge.recoverInputState()", null)
            }
            return handled
        }

        if (action == MotionEvent.ACTION_UP) {
            pointerStreamActive = false
            val wasValid = gestureValidSinglePointer
            gestureValidSinglePointer = false
            val gDown = gestureDownTimeMs
            val dx = event.x - gestureDownX
            val dy = event.y - gestureDownY
            val dt = event.eventTime - gDown
            val upX = event.x
            val upY = event.y
            val handled = super.onTouchEvent(event)

            if (wasValid && bridgeReadyProvider()) {
                val density = resources.displayMetrics.density.coerceAtLeast(1f)
                postDelayed(
                    {
                        if (!bridgeReadyProvider()) return@postDelayed
                        if (lastJsTouchHeartbeatMs >= gDown - 20L) return@postDelayed

                        val isHorizontalSwipe =
                            abs(dx) > 36f * density &&
                                abs(dx) > abs(dy) * 1.15f &&
                                dt in 25L..1600L
                        val isTap =
                            abs(dx) < 14f * density &&
                                abs(dy) < 14f * density &&
                                dt in 30L..400L &&
                                width > 0 &&
                                height > 0

                        if (!isHorizontalSwipe && !isTap) return@postDelayed

                        missedJsTouchCount += 1
                        if (isHorizontalSwipe) {
                            val dir = if (dx < 0f) 1 else -1
                            evaluateJavascript(
                                "window.ReaderBridge && window.ReaderBridge.handleNativeFallbackSwipe($dir)",
                                null,
                            )
                        } else {
                            fallbackTapHandler(
                                (upX / width.toFloat()).coerceIn(0f, 1f),
                                (upY / height.toFloat()).coerceIn(0f, 1f),
                            )
                        }

                        if (missedJsTouchCount >= 2) {
                            missedJsTouchCount = 0
                            requestReloadHandler()
                        } else {
                            recoverFromScreenshot(forcePauseResume = true)
                        }
                    },
                    60L,
                )
            }
            return handled
        }

        return super.onTouchEvent(event)
    }

    override fun startActionMode(callback: ActionMode.Callback?): ActionMode? {
        if (callback == null) return null
        return SilentActionMode(context, this, callback)
    }

    override fun startActionMode(callback: ActionMode.Callback?, type: Int): ActionMode? {
        if (callback == null) return null
        return SilentActionMode(context, this, callback)
    }

    private class SilentActionMode(
        private val ctx: Context,
        anchorView: View,
        private val delegate: ActionMode.Callback,
    ) : ActionMode() {
        private val hiddenMenu: Menu = PopupMenu(ctx, anchorView).menu
        private var finished = false

        init {
            delegate.onCreateActionMode(this, hiddenMenu)
            hiddenMenu.clear()
        }

        override fun setTitle(title: CharSequence?) {}
        override fun setTitle(resId: Int) {}
        override fun setSubtitle(subtitle: CharSequence?) {}
        override fun setSubtitle(resId: Int) {}
        override fun setCustomView(view: View?) {}
        override fun invalidate() {}
        override fun invalidateContentRect() {}
        override fun hide(duration: Long) {}
        override fun getMenu(): Menu = hiddenMenu
        override fun getTitle(): CharSequence = ""
        override fun getSubtitle(): CharSequence = ""
        override fun getCustomView(): View? = null
        override fun getMenuInflater(): MenuInflater = MenuInflater(ctx)

        override fun finish() {
            if (!finished) {
                finished = true
                delegate.onDestroyActionMode(this)
            }
        }
    }
}

@SuppressLint("SetJavaScriptEnabled")
@Composable
fun ReflowReaderView(
    modifier: Modifier = Modifier,
    controller: ReflowWebController,
    bookId: String,
    bookTitle: String,
    format: String,
    sectionIndex: Int,
    epubChapterHref: String?,
    chineseConversion: String,
    contentRevision: Int,
    bgHex: String = "#F6EFE1",
    fgHex: String = "#3A2E21",
    configJson: String,
    pendingAnchor: String?,
    pendingSearchQuery: String?,
    notes: List<BookNoteDto>,
    activeTtsText: String? = null,
    ttsAutoFollow: Boolean = true,
    onAnchorApplied: () -> Unit,
    onSearchHighlightApplied: () -> Unit,
    onTap: (Float, Float) -> Unit,
    onChapterBoundary: (Int) -> Unit,
    onPositionChanged: (Int, Int, Double, String) -> Unit,
    onSelectionChanged: (Boolean, Float, Float, Float) -> Unit,
    onHighlightTap: (String) -> Unit,
    onImageTap: (String) -> Unit,
    onFootnoteTap: (String, String, Float, Float, Float) -> Unit,
    onInternalLink: (String) -> Unit,
    onRequestReload: () -> Unit = {},
) {
    val latestConv by rememberUpdatedState(chineseConversion)
    val latestBgHex by rememberUpdatedState(bgHex)
    val latestFgHex by rememberUpdatedState(fgHex)
    val latestConfig by rememberUpdatedState(configJson)
    val latestNotes by rememberUpdatedState(notes)
    val latestAnchor by rememberUpdatedState(pendingAnchor)
    val latestSearch by rememberUpdatedState(pendingSearchQuery)
    val latestTtsText by rememberUpdatedState(activeTtsText)
    val latestTtsFollow by rememberUpdatedState(ttsAutoFollow)

    val latestOnTap by rememberUpdatedState(onTap)
    val latestOnBoundary by rememberUpdatedState(onChapterBoundary)
    val latestOnPosition by rememberUpdatedState(onPositionChanged)
    val latestOnSelection by rememberUpdatedState(onSelectionChanged)
    val latestOnHighlightTap by rememberUpdatedState(onHighlightTap)
    val latestOnImageTap by rememberUpdatedState(onImageTap)
    val latestOnFootnoteTap by rememberUpdatedState(onFootnoteTap)
    val latestOnInternalLink by rememberUpdatedState(onInternalLink)
    val latestOnAnchorApplied by rememberUpdatedState(onAnchorApplied)
    val latestOnSearchApplied by rememberUpdatedState(onSearchHighlightApplied)
    val latestOnRequestReload by rememberUpdatedState(onRequestReload)

    var lastLoadedKey by remember { mutableStateOf("") }
    val mainHandler = remember { Handler(Looper.getMainLooper()) }

    val targetUrl = remember(bookId, format, sectionIndex, epubChapterHref, chineseConversion, contentRevision) {
        if (format.equals("TXT", ignoreCase = true)) {
            "https://$LOCAL_HOST/book/$bookId/txt/$sectionIndex.html?rev=$contentRevision&conv=$chineseConversion"
        } else {
            val href = epubChapterHref ?: ""
            "https://$LOCAL_HOST/book/$bookId/epub/${Uri.encode(href, "/")}?reader_frame=1&sec=$sectionIndex&rev=$contentRevision&conv=$chineseConversion"
        }
    }

    LaunchedEffect(configJson, targetUrl) {
        if (controller.bridgeReady && lastLoadedKey == targetUrl) {
            controller.applySettingsJson(configJson)
        }
    }

    LaunchedEffect(notes) {
        if (controller.bridgeReady) {
            controller.renderHighlights(notes)
        }
    }

    LaunchedEffect(pendingAnchor, pendingSearchQuery, targetUrl, controller.bridgeReadyTick) {
        if (!controller.bridgeReady || lastLoadedKey != targetUrl) return@LaunchedEffect
        val anchor = pendingAnchor
        val search = pendingSearchQuery
        when {
            !anchor.isNullOrEmpty() && !search.isNullOrBlank() -> {
                val nearOffset = anchor.removePrefix("char:").toIntOrNull() ?: -1
                controller.scrollToSearchQuery(search, nearOffset)
                latestOnAnchorApplied()
                latestOnSearchApplied()
            }
            !anchor.isNullOrEmpty() -> {
                controller.goToAnchor(anchor)
                latestOnAnchorApplied()
            }
            !search.isNullOrBlank() -> {
                controller.scrollToSearchQuery(search, -1)
                latestOnSearchApplied()
            }
        }
    }

    DisposableEffect(Unit) {
        onDispose { controller.detach() }
    }

    AndroidView(
        modifier = modifier,
        factory = { ctx ->
            ReaderWebView(ctx).apply {
                layoutParams = ViewGroup.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT,
                )
                setBackgroundColor(parseAndroidHexColor(bgHex, Color.TRANSPARENT))
                isVerticalScrollBarEnabled = false
                isHorizontalScrollBarEnabled = false
                bridgeReadyProvider = { controller.bridgeReady }
                fallbackTapHandler = { nx, ny -> latestOnTap(nx, ny) }
                requestReloadHandler = { latestOnRequestReload() }
                settings.apply {
                    javaScriptEnabled = true
                    domStorageEnabled = false
                    allowFileAccess = false
                    allowContentAccess = false
                    builtInZoomControls = false
                    displayZoomControls = false
                    mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                    textZoom = 100
                }
                val bridgeObj = NativeJsCallbacks(
                    mainHandler = mainHandler,
                    onReadyCallback = {
                        controller.bridgeReady = true
                        controller.bridgeReadyTick += 1
                        val anchor = latestAnchor
                        val search = latestSearch
                        controller.initChapter(
                            configJson = latestConfig,
                            notes = latestNotes,
                            anchor = anchor,
                            searchQuery = search,
                            ttsSnippet = latestTtsText,
                            ttsAutoFollow = latestTtsFollow,
                        )
                        if (!anchor.isNullOrEmpty()) {
                            latestOnAnchorApplied()
                        }
                        if (!search.isNullOrBlank()) {
                            latestOnSearchApplied()
                        }
                    },
                    onTapCallback = { x, y -> latestOnTap(x, y) },
                    onChapterBoundaryCallback = { dir -> latestOnBoundary(dir) },
                    onPositionChangedCallback = { c, t, f, l -> latestOnPosition(c, t, f, l) },
                    onSelectionChangedCallback = { has, ax, ty, by -> latestOnSelection(has, ax, ty, by) },
                    onHighlightTapCallback = { id -> latestOnHighlightTap(id) },
                    onImageTapCallback = { src -> latestOnImageTap(src) },
                    onFootnoteTapCallback = { lbl, txt, nx, nt, nb -> latestOnFootnoteTap(lbl, txt, nx, nt, nb) },
                    onInternalLinkCallback = { href -> latestOnInternalLink(href) },
                    onTouchHeartbeatCallback = { markJsTouchHeartbeat() },
                )
                addJavascriptInterface(bridgeObj, "AndroidReaderBridge")
                webViewClient = object : WebViewClient() {
                    override fun shouldInterceptRequest(
                        view: WebView?,
                        request: WebResourceRequest,
                    ): WebResourceResponse? = interceptLocalRequest(
                        context = ctx,
                        request = request,
                        bookId = bookId,
                        bookTitle = bookTitle,
                        chineseModeProvider = { latestConv },
                        paletteProvider = { latestBgHex to latestFgHex },
                    )

                    override fun onPageFinished(view: WebView?, url: String?) {
                        mainHandler.postDelayed(
                            {
                                if (!controller.bridgeReady) {
                                    view?.evaluateJavascript(
                                        "window.ReaderBridge && window.AndroidReaderBridge && window.AndroidReaderBridge.onBridgeReady()",
                                        null,
                                    )
                                }
                            },
                            250L,
                        )
                    }
                }
                controller.attach(this)
            }
        },
        update = { webView ->
            webView.setBackgroundColor(parseAndroidHexColor(bgHex, Color.TRANSPARENT))
            if (lastLoadedKey != targetUrl && (!format.equals("EPUB", ignoreCase = true) || epubChapterHref != null)) {
                lastLoadedKey = targetUrl
                controller.bridgeReady = false
                webView.loadUrl(targetUrl)
            }
        },
    )
}
