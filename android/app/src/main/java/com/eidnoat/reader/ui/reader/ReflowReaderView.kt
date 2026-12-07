package com.eidnoat.reader.ui.reader

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.TimeInterpolator
import android.animation.ValueAnimator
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
import android.view.ViewConfiguration
import android.view.ViewGroup
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import android.widget.PopupMenu
import androidx.annotation.Keep
import androidx.annotation.RequiresApi
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.viewinterop.AndroidView
import com.eidnoat.reader.core.ReaderCoreHolder
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import uniffi.reader_ffi.BookNoteDto
import uniffi.reader_ffi.OpenBookBundleDto
import java.io.ByteArrayInputStream
import java.lang.ref.WeakReference
import java.util.concurrent.ConcurrentHashMap
import java.util.function.Consumer
import kotlin.math.abs
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.tanh

private const val LOCAL_HOST = "reader.local"

private val HAS_PREV_CHAPTER_REGEX = Regex(""""hasPrevChapter"\s*:\s*(?:true|false)""")
private val HAS_NEXT_CHAPTER_REGEX = Regex(""""hasNextChapter"\s*:\s*(?:true|false)""")

internal fun shouldCommitHorizontalPageTurn(
    dir: Int,
    totalDxDp: Float,
    velocityDpPerMs: Float,
    widthDp: Float,
    durationMs: Long,
): Boolean {
    if (dir == 0) return false
    val directionalDist = if (dir > 0) -totalDxDp else totalDxDp
    val directionalVel = if (dir > 0) -velocityDpPerMs else velocityDpPerMs
    val notReversing = directionalVel >= -0.25f
    if (!notReversing) return false
    return directionalDist > widthDp * 0.22f ||
        (directionalVel > 0.35f && directionalDist > 16f) ||
        (durationMs < 300L && directionalDist > 28f && directionalVel >= 0f)
}

internal fun computePageTurnDurationMs(
    widthDp: Float,
    remainingFraction: Float,
    isTap: Boolean,
): Long {
    if (isTap) {
        return if (widthDp >= 760f) 250L else 210L
    }
    val baseDur = if (widthDp >= 760f) 240f else 220f
    val clampedFrac = remainingFraction.coerceIn(0f, 1f)
    return (clampedFrac * baseDur).roundToInt().coerceIn(100, baseDur.toInt() + 10).toLong()
}

internal fun computeCrossChapterDragTranslation(
    rawDxPx: Float,
    widthPx: Float,
    density: Float,
    canCrossPrev: Boolean,
    canCrossNext: Boolean,
): Float {
    val safeW = widthPx.coerceAtLeast(1f)
    val safeDensity = density.coerceAtLeast(1f)
    return when {
        rawDxPx < 0f -> {
            if (canCrossNext) {
                rawDxPx.coerceIn(-safeW, 0f)
            } else {
                val dxDp = rawDxPx / safeDensity
                (tanh(dxDp / 140.0) * 64.0 * safeDensity).toFloat()
            }
        }
        rawDxPx > 0f -> {
            if (canCrossPrev) {
                rawDxPx.coerceIn(0f, safeW)
            } else {
                val dxDp = rawDxPx / safeDensity
                (tanh(dxDp / 140.0) * 64.0 * safeDensity).toFloat()
            }
        }
        else -> 0f
    }
}

internal fun patchBridgeConfigChapterFlags(
    baseJson: String,
    hasPrev: Boolean,
    hasNext: Boolean,
): String {
    var patched = baseJson
    patched = if (HAS_PREV_CHAPTER_REGEX.containsMatchIn(patched)) {
        HAS_PREV_CHAPTER_REGEX.replaceFirst(patched, "\"hasPrevChapter\":$hasPrev")
    } else if (patched.endsWith("}")) {
        val prefix = if (patched.trim() == "{") "{" else patched.dropLast(1) + ","
        "$prefix\"hasPrevChapter\":$hasPrev}"
    } else {
        patched
    }
    patched = if (HAS_NEXT_CHAPTER_REGEX.containsMatchIn(patched)) {
        HAS_NEXT_CHAPTER_REGEX.replaceFirst(patched, "\"hasNextChapter\":$hasNext")
    } else if (patched.endsWith("}")) {
        val prefix = if (patched.trim() == "{") "{" else patched.dropLast(1) + ","
        "$prefix\"hasNextChapter\":$hasNext}"
    } else {
        patched
    }
    return patched
}

internal fun buildChapterUrl(
    bookId: String,
    format: String,
    sectionIndex: Int,
    epubSpine: List<String>,
    totalSections: Int,
    chineseConversion: String,
    contentRevision: Int,
    encodeEpubPath: (String) -> String = { Uri.encode(it, "/") },
): String? {
    if (sectionIndex < 0 || sectionIndex >= totalSections) return null
    return if (format.equals("TXT", ignoreCase = true)) {
        "https://$LOCAL_HOST/book/$bookId/txt/$sectionIndex.html?rev=$contentRevision&conv=$chineseConversion"
    } else {
        val href = epubSpine.getOrNull(sectionIndex) ?: return null
        "https://$LOCAL_HOST/book/$bookId/epub/${encodeEpubPath(href)}?reader_frame=1&sec=$sectionIndex&rev=$contentRevision&conv=$chineseConversion"
    }
}

data class SelectionPayload(
    val quote: String,
    val startChar: Int,
    val endChar: Int,
    val readSnippet: String = quote,
    val sectionIndex: Int? = null,
)

class ReflowWebController {
    private var webViewRef: WeakReference<WebView>? = null
    private var pagerRef: WeakReference<ReflowPagerContainer>? = null
    internal var bridgeReady: Boolean = false
    var bridgeReadyTick: Int by mutableIntStateOf(0)
        internal set
    var firstPaintReadyTick: Int by mutableIntStateOf(0)
        internal set

    internal fun attach(webView: WebView) {
        webViewRef = WeakReference(webView)
    }

    internal fun attachPager(pager: ReflowPagerContainer) {
        pagerRef = WeakReference(pager)
    }

    internal fun detach() {
        webViewRef = null
        pagerRef = null
        bridgeReady = false
    }

    fun nextPage() {
        val pager = pagerRef?.get()
        if (pager != null && pager.requestPageTurn(1)) return
        eval("window.ReaderBridge && window.ReaderBridge.nextPage()")
    }

    fun prevPage() {
        val pager = pagerRef?.get()
        if (pager != null && pager.requestPageTurn(-1)) return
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
        val wv = webViewRef?.get() ?: return
        initChapterOn(wv, configJson, notes, anchor, searchQuery, ttsSnippet, ttsAutoFollow)
    }

    internal fun initChapterOn(
        webView: WebView,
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
        evalOn(
            webView,
            "window.ReaderBridge && window.ReaderBridge.initChapter($qCfg, $qNotes, $qAnchor, $qSearch, $qTts, $follow)",
        )
    }

    fun applySettingsJson(configJson: String) {
        val wv = webViewRef?.get() ?: return
        applySettingsJsonOn(wv, configJson)
    }

    internal fun applySettingsJsonOn(webView: WebView, configJson: String) {
        val quoted = JSONObject.quote(configJson)
        evalOn(webView, "window.ReaderBridge && window.ReaderBridge.applySettings($quoted)")
    }

    fun renderHighlights(notes: List<BookNoteDto>) {
        val wv = webViewRef?.get() ?: return
        renderHighlightsOn(wv, notes)
    }

    internal fun renderHighlightsOn(webView: WebView, notes: List<BookNoteDto>) {
        val quoted = JSONObject.quote(encodeNotesJson(notes))
        evalOn(webView, "window.ReaderBridge && window.ReaderBridge.renderHighlights($quoted)")
    }

    internal fun encodeNotesJson(notes: List<BookNoteDto>): String {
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
                    readSnippet = obj.optString("readSnippet").trim().ifEmpty { quote },
                )
            }.getOrNull()
            onResult(payload)
        }
    }

    fun clearSelection() {
        eval("window.ReaderBridge && window.ReaderBridge.clearSelection()")
    }

    fun clearSearchHighlight() {
        eval("window.ReaderBridge && window.ReaderBridge.clearSearchHighlight()")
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

    internal fun evalOn(webView: WebView, script: String) {
        webView.post { webView.evaluateJavascript(script, null) }
    }

    private fun eval(script: String) {
        val wv = webViewRef?.get() ?: return
        evalOn(wv, script)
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
    private val onUserNavigateCallback: () -> Unit = {},
    private val onTtsMarkVisibleCallback: () -> Unit = {},
    private val onBridgeBootedCallback: () -> Unit = {},
    private val onFirstPaintReadyCallback: () -> Unit = {},
    private val onSelectionStateCallback: ((Boolean, Boolean, Float, Float, Float) -> Unit)? = null,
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
        onUserNavigateCallback: () -> Unit = {},
        onTtsMarkVisibleCallback: () -> Unit = {},
        onBridgeBootedCallback: () -> Unit = {},
        onFirstPaintReadyCallback: () -> Unit = {},
        onSelectionStateCallback: ((Boolean, Boolean, Float, Float, Float) -> Unit)? = null,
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
        onUserNavigateCallback = onUserNavigateCallback,
        onTtsMarkVisibleCallback = onTtsMarkVisibleCallback,
        onBridgeBootedCallback = onBridgeBootedCallback,
        onFirstPaintReadyCallback = onFirstPaintReadyCallback,
        onSelectionStateCallback = onSelectionStateCallback,
    )

    @JavascriptInterface
    fun onTouchHeartbeat() {
        onTouchHeartbeatCallback()
    }

    @JavascriptInterface
    fun onUserNavigate() {
        dispatch { onUserNavigateCallback() }
    }

    @JavascriptInterface
    fun onTtsMarkVisible() {
        dispatch { onTtsMarkVisibleCallback() }
    }

    @JavascriptInterface
    fun onBridgeBooted() {
        dispatch { onBridgeBootedCallback() }
    }

    @JavascriptInterface
    fun onFirstPaintReady() {
        dispatch { onFirstPaintReadyCallback() }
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
    fun onSelectionState(
        hasSelection: Boolean,
        showMenu: Boolean,
        normX: Double,
        normTop: Double,
        normBottom: Double,
    ) {
        dispatch {
            val cb = onSelectionStateCallback
            if (cb != null) {
                cb(hasSelection, showMenu, normX.toFloat(), normTop.toFloat(), normBottom.toFloat())
            } else {
                onSelectionChangedCallback(hasSelection, normX.toFloat(), normTop.toFloat(), normBottom.toFloat())
            }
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

@Keep
private class NativeMeasurerCallbacks(
    private val mainHandler: Handler,
    private val onReadyCallback: () -> Unit,
    private val onMeasuredCallback: (Int, String, String) -> Unit,
) {
    @JavascriptInterface
    fun onMeasurerReady() {
        mainHandler.post(onReadyCallback)
    }

    @JavascriptInterface
    fun onBookPaginationMeasured(jobId: Int, layoutKey: String, pagesJson: String) {
        mainHandler.post { onMeasuredCallback(jobId, layoutKey, pagesJson) }
    }
}

private val HEX_COLOR_REGEX = Regex("""^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$""")

private fun safeCssHex(raw: String, fallback: String): String =
    if (HEX_COLOR_REGEX.matches(raw.trim())) raw.trim() else fallback

private fun parseAndroidHexColor(raw: String, fallback: Int): Int =
    runCatching { Color.parseColor(safeCssHex(raw, "")) }.getOrDefault(fallback)

internal object ReaderBridgeAssetCache {
    private val lock = Any()
    private var cachedCssBytes: ByteArray? = null
    private var cachedCssText: String? = null
    private var cachedJsBytes: ByteArray? = null

    fun cssBytes(context: Context): ByteArray {
        synchronized(lock) {
            cachedCssBytes?.let { return it }
        }
        val bytes = context.applicationContext.assets.open("reader_bridge/bridge.css").use { it.readBytes() }
        val text = bytes.toString(Charsets.UTF_8)
        synchronized(lock) {
            if (cachedCssBytes == null) {
                cachedCssBytes = bytes
                cachedCssText = text
            }
            return cachedCssBytes!!
        }
    }

    fun cssText(context: Context): String {
        synchronized(lock) {
            cachedCssText?.let { return it }
        }
        cssBytes(context)
        synchronized(lock) {
            return cachedCssText!!
        }
    }

    fun jsBytes(context: Context): ByteArray {
        synchronized(lock) {
            cachedJsBytes?.let { return it }
        }
        val bytes = context.applicationContext.assets.open("reader_bridge/bridge.js").use { it.readBytes() }
        synchronized(lock) {
            if (cachedJsBytes == null) {
                cachedJsBytes = bytes
            }
            return cachedJsBytes!!
        }
    }

    fun warm(context: Context) {
        runCatching { cssBytes(context) }
        runCatching { jsBytes(context) }
    }
}

internal object BookOpenPrefetchCache {
    private sealed class PrefetchChapter {
        data class Txt(val xhtml: String) : PrefetchChapter()
        data class Epub(val mimeType: String, val bytes: ByteArray) : PrefetchChapter()
    }

    private class Entry(
        val bookId: String,
        val isTablet: Boolean,
        val bundleDeferred: CompletableDeferred<OpenBookBundleDto?> = CompletableDeferred(),
    ) {
        @Volatile
        var bundleJob: Job? = null

        @Volatile
        var chapterKey: String? = null

        @Volatile
        var chapterDeferred: Deferred<PrefetchChapter?>? = null

        var bundleConsumed: Boolean = false
        var chapterConsumed: Boolean = false

        fun cancel() {
            bundleJob?.cancel()
            bundleDeferred.cancel()
            chapterDeferred?.cancel()
            chapterDeferred = null
        }
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val lock = Any()
    private var current: Entry? = null
    private var evictJob: Job? = null

    fun prefetch(context: Context, bookId: String, @Suppress("UNUSED_PARAMETER") format: String, isTablet: Boolean) {
        if (bookId.isBlank()) return
        val appCtx = context.applicationContext
        val entry = Entry(bookId = bookId, isTablet = isTablet)
        val old: Entry?
        val oldEvict: Job?
        synchronized(lock) {
            old = current
            oldEvict = evictJob
            current = entry
            evictJob = scope.launch {
                delay(10_000L)
                synchronized(lock) {
                    if (current === entry) {
                        current = null
                        entry.cancel()
                    }
                }
            }
        }
        oldEvict?.cancel()
        old?.cancel()

        entry.bundleJob = scope.launch {
            try {
                ReaderBridgeAssetCache.warm(appCtx)
                val engine = runCatching { ReaderCoreHolder.engine() }.getOrNull()
                val bundle = engine?.let { runCatching { it.prepareOpenBook(bookId, isTablet) }.getOrNull() }
                if (bundle != null && engine != null) {
                    val isPdf = bundle.book.format.equals("PDF", ignoreCase = true)
                    if (!isPdf) {
                        val conv = ViewSettingsState.fromJson(bundle.viewSettingsJson).chineseConversion
                        val sec = (bundle.progress?.sectionIndex?.toInt() ?: 0).coerceAtLeast(0)
                        if (bundle.book.format.equals("EPUB", ignoreCase = true) && bundle.epubSpine.isNotEmpty()) {
                            val href = bundle.epubSpine[sec.coerceAtMost(bundle.epubSpine.lastIndex)]
                            val key = "EPUB:$href:$conv"
                            val cDef = scope.async {
                                runCatching {
                                    val res = engine.readEpubResourceWithConv(bookId, href, conv)
                                    PrefetchChapter.Epub(res.mimeType, res.bytes)
                                }.getOrNull()
                            }
                            synchronized(lock) {
                                if (current === entry && !entry.chapterConsumed) {
                                    entry.chapterKey = key
                                    entry.chapterDeferred = cDef
                                } else {
                                    cDef.cancel()
                                }
                            }
                        } else if (bundle.book.format.equals("TXT", ignoreCase = true)) {
                            val total = maxOf(1, bundle.txtChapterCount.toInt())
                            val clampedSec = sec.coerceAtMost(total - 1)
                            val key = "TXT:$clampedSec:$conv"
                            val cDef = scope.async {
                                runCatching {
                                    val xhtml = engine.getTxtChapterXhtmlWithConv(bookId, clampedSec.toUInt(), conv)
                                    PrefetchChapter.Txt(xhtml)
                                }.getOrNull()
                            }
                            synchronized(lock) {
                                if (current === entry && !entry.chapterConsumed) {
                                    entry.chapterKey = key
                                    entry.chapterDeferred = cDef
                                } else {
                                    cDef.cancel()
                                }
                            }
                        }
                    }
                }
                entry.bundleDeferred.complete(bundle)
            } catch (t: Throwable) {
                entry.bundleDeferred.complete(null)
            }
        }
    }

    suspend fun consumeBundle(bookId: String, isTablet: Boolean): OpenBookBundleDto? {
        val entry: Entry
        val deferred: Deferred<OpenBookBundleDto?>
        synchronized(lock) {
            val cur = current ?: return null
            if (cur.bookId != bookId || cur.isTablet != isTablet || cur.bundleConsumed) {
                return null
            }
            cur.bundleConsumed = true
            entry = cur
            deferred = cur.bundleDeferred
        }
        val res = runCatching { deferred.await() }.getOrNull()
        synchronized(lock) {
            if (current === entry && entry.bundleConsumed && (entry.chapterDeferred == null || entry.chapterConsumed)) {
                current = null
                evictJob?.cancel()
                evictJob = null
            }
        }
        return res
    }

    suspend fun consumeTxtChapter(bookId: String, chapterIndex: Int, chineseMode: String): String? {
        val res = consumeChapter(bookId, "TXT:$chapterIndex:$chineseMode") as? PrefetchChapter.Txt
        return res?.xhtml
    }

    suspend fun consumeEpubResource(bookId: String, href: String, chineseMode: String): Pair<String, ByteArray>? {
        val res = consumeChapter(bookId, "EPUB:$href:$chineseMode") as? PrefetchChapter.Epub
        return res?.let { it.mimeType to it.bytes }
    }

    private suspend fun consumeChapter(bookId: String, key: String): PrefetchChapter? {
        val deferred: Deferred<PrefetchChapter?>?
        synchronized(lock) {
            val cur = current ?: return null
            if (cur.bookId != bookId || cur.chapterConsumed || cur.chapterKey != key) {
                return null
            }
            cur.chapterConsumed = true
            deferred = cur.chapterDeferred
            cur.chapterDeferred = null
            if (cur.bundleConsumed) {
                current = null
                evictJob?.cancel()
                evictJob = null
            }
        }
        return runCatching { deferred?.await() }.getOrNull()
    }
}

private fun escapeInlineScriptJson(json: String): String =
    json.replace("</", "<\\/")
        .replace("<!--", "<\\!--")
        .replace("\u2028", "\\u2028")
        .replace("\u2029", "\\u2029")

private fun bootStyleTag(bgHex: String, fgHex: String): String {
    val bg = safeCssHex(bgHex, "#F6EFE1")
    val fg = safeCssHex(fgHex, "#3A2E21")
    return """<style id="reader-boot-style">:root{--reader-bg:$bg;--reader-fg:$fg;--reader-accent:$fg;}html,body{background-color:transparent !important;color:$fg !important;}body{opacity:0 !important;}</style>"""
}

private fun wrapTxtXhtml(
    title: String,
    articleXhtml: String,
    bgHex: String,
    fgHex: String,
    inlineBridgeCss: String? = null,
    bootJson: String? = null,
): String {
    val cssTag = if (inlineBridgeCss != null) {
        """<style id="reader-bridge-css">$inlineBridgeCss</style>"""
    } else {
        """<link rel="stylesheet" href="https://$LOCAL_HOST/bridge/bridge.css"/>"""
    }
    val bootTag = if (bootJson != null) {
        """<script>window.__READER_BOOT__=${escapeInlineScriptJson(bootJson)};</script>"""
    } else {
        ""
    }
    return """<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no"/>
<title>${title.replace("<", "&lt;")}</title>
$cssTag
${bootStyleTag(bgHex, fgHex)}
</head>
<body>
$articleXhtml
$bootTag<script src="https://$LOCAL_HOST/bridge/bridge.js"></script>
</body>
</html>"""
}

private val VIEWPORT_META_REGEX = Regex("""<meta\b[^>]*name\s*=\s*["']viewport["'][^>]*>""", RegexOption.IGNORE_CASE)

private val HTML_VOID_ELEMENTS = setOf(
    "area", "base", "br", "col", "embed", "hr", "img",
    "input", "link", "meta", "param", "source", "track", "wbr",
)

private val HTML_RAW_TEXT_ELEMENTS = setOf("script", "style", "title", "textarea")

private fun isAsciiTagNameChar(c: Char): Boolean {
    return (c in 'A'..'Z') || (c in 'a'..'z') || (c in '0'..'9') || c == ':' || c == '_' || c == '-'
}

/**
 * Expands self-closing XHTML tags (e.g. `<title/>`, `<script .../>`, `<div/>`) into explicit
 * start/end tags before serving XHTML documents as `text/html` to WebView.
 * Preserves HTML void elements and foreign-content tags inside `<svg>` / `<math>`.
 */
internal fun expandSelfClosingXhtmlTags(rawHtml: String): String {
    if (!rawHtml.contains("/>")) return rawHtml
    val n = rawHtml.length
    val out = StringBuilder(n + 64)
    var i = 0
    var svgDepth = 0
    var mathDepth = 0

    while (i < n) {
        val ch = rawHtml[i]
        if (ch != '<') {
            out.append(ch)
            i++
            continue
        }

        // HTML comment <!-- ... -->
        if (i + 3 < n && rawHtml[i + 1] == '!' && rawHtml[i + 2] == '-' && rawHtml[i + 3] == '-') {
            val end = rawHtml.indexOf("-->", i + 4)
            if (end < 0) {
                out.append(rawHtml, i, n)
                break
            }
            out.append(rawHtml, i, end + 3)
            i = end + 3
            continue
        }

        // Declaration <!...> or processing instruction <?...>
        if (i + 1 < n && (rawHtml[i + 1] == '!' || rawHtml[i + 1] == '?')) {
            out.append(rawHtml, i, i + 2)
            i += 2
            continue
        }

        // Closing tag </...>
        if (i + 1 < n && rawHtml[i + 1] == '/') {
            var nameEnd = i + 2
            while (nameEnd < n && isAsciiTagNameChar(rawHtml[nameEnd])) {
                nameEnd++
            }
            val tagLower = rawHtml.substring(i + 2, nameEnd).lowercase()
            val closeIdx = rawHtml.indexOf('>', nameEnd)
            if (closeIdx < 0) {
                out.append(rawHtml, i, n)
                break
            }
            if (tagLower == "svg" && svgDepth > 0) {
                svgDepth--
            } else if (tagLower == "math" && mathDepth > 0) {
                mathDepth--
            }
            out.append(rawHtml, i, closeIdx + 1)
            i = closeIdx + 1
            continue
        }

        // Opening tag <tagName ...>
        var nameEnd = i + 1
        while (nameEnd < n && isAsciiTagNameChar(rawHtml[nameEnd])) {
            nameEnd++
        }
        if (nameEnd == i + 1) {
            out.append(ch)
            i++
            continue
        }

        val tagName = rawHtml.substring(i + 1, nameEnd)
        val tagLower = tagName.lowercase()

        var j = nameEnd
        var quote = '\u0000'
        var tagEnd = -1
        while (j < n) {
            val c = rawHtml[j]
            if (quote == '\u0000') {
                if (c == '"' || c == '\'') {
                    quote = c
                } else if (c == '>') {
                    tagEnd = j
                    break
                }
            } else if (c == quote) {
                quote = '\u0000'
            }
            j++
        }

        if (tagEnd < 0) {
            out.append(rawHtml, i, n)
            break
        }

        val isSelfClosing = tagEnd > i + 1 && rawHtml[tagEnd - 1] == '/'
        if (isSelfClosing) {
            if (tagLower !in HTML_VOID_ELEMENTS && svgDepth == 0 && mathDepth == 0) {
                out.append(rawHtml, i, tagEnd - 1)
                out.append("></").append(tagName).append('>')
            } else {
                out.append(rawHtml, i, tagEnd + 1)
            }
            i = tagEnd + 1
            continue
        }

        out.append(rawHtml, i, tagEnd + 1)
        i = tagEnd + 1

        if (tagLower == "svg") {
            svgDepth++
        } else if (tagLower == "math") {
            mathDepth++
        } else if (tagLower in HTML_RAW_TEXT_ELEMENTS && svgDepth == 0 && mathDepth == 0) {
            var k = i
            var matched = false
            while (k + 2 + tagLower.length < n) {
                if (rawHtml[k] == '<' && rawHtml[k + 1] == '/' &&
                    rawHtml.regionMatches(k + 2, tagLower, 0, tagLower.length, ignoreCase = true)
                ) {
                    var closeEnd = k + 2 + tagLower.length
                    while (closeEnd < n && rawHtml[closeEnd] in charArrayOf(' ', '\t', '\n', '\r')) {
                        closeEnd++
                    }
                    if (closeEnd < n && rawHtml[closeEnd] == '>') {
                        out.append(rawHtml, i, closeEnd + 1)
                        i = closeEnd + 1
                        matched = true
                        break
                    }
                }
                k++
            }
            if (!matched) {
                out.append(rawHtml, i, n)
                break
            }
        }
    }

    return out.toString()
}

private fun injectBridgeIntoEpubHtml(
    rawHtml: String,
    bgHex: String,
    fgHex: String,
    inlineBridgeCss: String? = null,
    bootJson: String? = null,
): String {
    val cssTag = if (inlineBridgeCss != null) {
        """<style id="reader-bridge-css">$inlineBridgeCss</style>"""
    } else {
        """<link rel="stylesheet" href="https://$LOCAL_HOST/bridge/bridge.css"/>"""
    }
    val headInject = """<meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no"/>$cssTag${bootStyleTag(bgHex, fgHex)}"""
    val bootTag = if (bootJson != null) {
        """<script>window.__READER_BOOT__=${escapeInlineScriptJson(bootJson)};</script>"""
    } else {
        ""
    }
    val jsTag = """$bootTag<script src="https://$LOCAL_HOST/bridge/bridge.js"></script>"""
    var html = VIEWPORT_META_REGEX.replace(rawHtml, "")
    val headClose = Regex("</head\\s*>", RegexOption.IGNORE_CASE).find(html)
    html = if (headClose != null) {
        html.substring(0, headClose.range.first) + headInject + html.substring(headClose.range.first)
    } else {
        val bodyOpen = Regex("<body\\b", RegexOption.IGNORE_CASE).find(html)
        if (bodyOpen != null) {
            html.substring(0, bodyOpen.range.first) + headInject + html.substring(bodyOpen.range.first)
        } else {
            val doctype = Regex("<!DOCTYPE[^>]*>", RegexOption.IGNORE_CASE).find(html)
            if (doctype != null) {
                val pos = doctype.range.last + 1
                html.substring(0, pos) + headInject + html.substring(pos)
            } else {
                headInject + html
            }
        }
    }
    val bodyClose = Regex("</body\\s*>", RegexOption.IGNORE_CASE).findAll(html).lastOrNull()
    html = if (bodyClose != null) {
        html.substring(0, bodyClose.range.first) + jsTag + html.substring(bodyClose.range.first)
    } else {
        html + jsTag
    }
    return html
}

private fun localResponse(
    mime: String,
    bytes: ByteArray,
    cacheControl: String = "no-store",
): WebResourceResponse {
    val resp = WebResourceResponse(mime, "utf-8", ByteArrayInputStream(bytes))
    resp.responseHeaders = mapOf(
        "Access-Control-Allow-Origin" to "https://$LOCAL_HOST",
        "Cache-Control" to cacheControl,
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
    consumeBootJson: (String) -> String? = { null },
    usePrefetch: Boolean = false,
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
    val isMeasureSubDoc = url.getQueryParameter("measure") == "1"
    return runCatching {
        val appCtx = context.applicationContext
        val engine = ReaderCoreHolder.engine()
        when {
            path == "/bridge/bridge.css" -> {
                localResponse(
                    "text/css",
                    ReaderBridgeAssetCache.cssBytes(appCtx),
                    cacheControl = "public, max-age=31536000, immutable",
                )
            }
            path == "/bridge/bridge.js" -> {
                localResponse(
                    "application/javascript",
                    ReaderBridgeAssetCache.jsBytes(appCtx),
                    cacheControl = "public, max-age=31536000, immutable",
                )
            }
            path == "/bridge/measure.html" -> {
                val bytes = appCtx.assets.open("reader_bridge/measure.html").use { it.readBytes() }
                localResponse("text/html", bytes)
            }
            path == "/bridge/fonts/LXGWWenKai.woff" -> {
                val stream = appCtx.assets.open("reader_bridge/fonts/LXGWWenKai.woff")
                WebResourceResponse(
                    "font/woff",
                    null,
                    200,
                    "OK",
                    mapOf(
                        "Cache-Control" to "public, max-age=31536000, immutable",
                        "Access-Control-Allow-Origin" to "*",
                    ),
                    stream,
                )
            }
            path.startsWith("/assets/font/") || path.startsWith("/assets/texture/") -> {
                val assetId = path.substringAfterLast('/')
                val res = runBlocking(Dispatchers.IO) { engine.readCustomAssetBytes(assetId) }
                localResponse(
                    res.mimeType,
                    res.bytes,
                    cacheControl = "public, max-age=31536000, immutable",
                )
            }
            path.startsWith("/book/$bookId/txt/") -> {
                val idxStr = path.removePrefix("/book/$bookId/txt/").removeSuffix(".html")
                val chapterIdx = idxStr.toUIntOrNull() ?: 0u
                val conv = chineseModeProvider()
                val (bgHex, fgHex) = paletteProvider()
                val article = runBlocking(Dispatchers.IO) {
                    val prefetched = if (usePrefetch && !isMeasureSubDoc) {
                        BookOpenPrefetchCache.consumeTxtChapter(bookId, chapterIdx.toInt(), conv)
                    } else {
                        null
                    }
                    prefetched ?: engine.getTxtChapterXhtmlWithConv(bookId, chapterIdx, conv)
                }
                val inlineCss = if (isMeasureSubDoc) null else ReaderBridgeAssetCache.cssText(appCtx)
                val bootJson = if (isMeasureSubDoc) null else consumeBootJson(url.toString())
                localResponse(
                    "text/html",
                    wrapTxtXhtml(
                        title = bookTitle,
                        articleXhtml = article,
                        bgHex = bgHex,
                        fgHex = fgHex,
                        inlineBridgeCss = inlineCss,
                        bootJson = bootJson,
                    ).toByteArray(Charsets.UTF_8),
                )
            }
            path.startsWith("/book/$bookId/epub/") -> {
                val relHref = Uri.decode(path.removePrefix("/book/$bookId/epub/"))
                val conv = chineseModeProvider()
                val (bgHex, fgHex) = paletteProvider()
                val (mimeType, bytes) = runBlocking(Dispatchers.IO) {
                    val prefetched = if (usePrefetch && !isMeasureSubDoc) {
                        BookOpenPrefetchCache.consumeEpubResource(bookId, relHref, conv)
                    } else {
                        null
                    }
                    prefetched ?: engine.readEpubResourceWithConv(bookId, relHref, conv).let { it.mimeType to it.bytes }
                }
                val isHtmlDoc = mimeType == "application/xhtml+xml" || mimeType == "text/html"
                if (isHtmlDoc && (request.isForMainFrame || url.getQueryParameter("reader_frame") == "1")) {
                    val inlineCss = if (isMeasureSubDoc) null else ReaderBridgeAssetCache.cssText(appCtx)
                    val bootJson = if (isMeasureSubDoc) null else consumeBootJson(url.toString())
                    val injected = injectBridgeIntoEpubHtml(
                        rawHtml = bytes.toString(Charsets.UTF_8),
                        bgHex = bgHex,
                        fgHex = fgHex,
                        inlineBridgeCss = inlineCss,
                        bootJson = bootJson,
                    )
                    localResponse("text/html", injected.toByteArray(Charsets.UTF_8))
                } else {
                    localResponse(mimeType, bytes)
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

private val PAGE_TURN_EASING = TimeInterpolator { t ->
    (1.0 - (1.0 - t.toDouble()).pow(3.5)).toFloat()
}

private class WebViewSlot(val webView: ReaderWebView) {
    var sectionIndex: Int = -1
    var loadedUrl: String = ""
    var isReady: Boolean = false
    var isPainted: Boolean = false
    var pageCur: Int = 1
    var pageTotal: Int = 1
    var fraction: Double = 0.0
    var locator: String = "char:0"
    var initialAnchor: String = "char:0"
    var appliedConfig: String = ""
    var appliedNotesJson: String = ""
    var bootedConfig: String = ""
    var bootedNotesJson: String = ""
}

@SuppressLint("SetJavaScriptEnabled", "ClickableViewAccessibility")
internal class ReflowPagerContainer(
    context: Context,
    private val controller: ReflowWebController,
    private val mainHandler: Handler,
    private val bookId: String,
    private val bookTitle: String,
    private val format: String,
    initialBgHex: String,
) : FrameLayout(context) {
    private val touchSlopPx = ViewConfiguration.get(context).scaledTouchSlop.toFloat().coerceAtLeast(8f)
    private val density = context.resources.displayMetrics.density.coerceAtLeast(1f)

    // Dynamic state pushed from Compose
    private var epubSpine: List<String> = emptyList()
    private var totalSections: Int = 1
    private var chineseConversion: String = "none"
    private var contentRevision: Int = 0
    private var bgHex: String = initialBgHex
    private var fgHex: String = "#3A2E21"
    private var configJson: String = "{}"
    private var notes: List<BookNoteDto> = emptyList()
    private var pendingAnchor: String? = null
    private var pendingSearchQuery: String? = null
    private var activeTtsText: String? = null
    private var ttsAutoFollow: Boolean = true
    private var hasTextSelection: Boolean = false
    private var isHorizontalPaginated: Boolean = true
    private var animatePageTurn: Boolean = true

    // Callbacks pushed from Compose
    private var onAnchorApplied: () -> Unit = {}
    private var onSearchHighlightApplied: () -> Unit = {}
    private var onTap: (Float, Float) -> Unit = { _, _ -> }
    private var onChapterBoundary: (Int) -> Unit = {}
    private var onSeamlessChapterTransition: (Int, Int, Int, Double, String) -> Unit = { _, _, _, _, _ -> }
    private var onPositionChanged: (Int, Int, Double, String) -> Unit = { _, _, _, _ -> }
    private var onSelectionChanged: (Boolean, Float, Float, Float) -> Unit = { _, _, _, _ -> }
    private var onSelectionState: ((Boolean, Boolean, Float, Float, Float) -> Unit)? = null
    private var onHighlightTap: (String) -> Unit = {}
    private var onImageTap: (String) -> Unit = {}
    private var onFootnoteTap: (String, String, Float, Float, Float) -> Unit = { _, _, _, _, _ -> }
    private var onInternalLink: (String) -> Unit = {}
    private var onRequestReload: () -> Unit = {}
    private var onExactPaginationPending: (String) -> Unit = {}
    private var onExactPaginationReady: (String, List<Int>) -> Unit = { _, _ -> }
    private var onUserNavigate: () -> Unit = {}
    private var onTtsMarkVisible: () -> Unit = {}

    private var prevSlot: WebViewSlot? = null
    private var activeSlot: WebViewSlot
    private var nextSlot: WebViewSlot? = null
    private var measurerWebView: WebView? = null
    private var lastActivePageCur: Int = 1
    private var activePageMovingBackward: Boolean = false
    private var measurerLoaded: Boolean = false
    private var measurerReady: Boolean = false
    private var activePaginationLayoutKey: String = ""
    private var paginationJobCounter: Int = 0
    private var pendingMeasureRunnable: Runnable? = null
    private var queuedMeasureJob: Triple<Int, String, String>? = null // (jobId, layoutKey, urlsJson)
    private val pendingBootByUrl = ConcurrentHashMap<String, String>()
    private val ioScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var pendingCacheLookupJob: Job? = null
    private var destroyed = false

    // Cross-chapter drag & animation state
    private var pointerDown = false
    private var activePointerId = MotionEvent.INVALID_POINTER_ID
    private var downX = 0f
    private var downY = 0f
    private var downTimeMs = 0L
    private var lastMoveX = 0f
    private var lastMoveTimeMs = 0L
    private var dragVelocityDpPerMs = 0f
    private var childClaimedDrag = false
    private var isDraggingBoundary = false
    private var dragDir = 0
    private var interceptOriginX = 0f
    private var currentTransitionTx = 0f
    private var transitionAnimator: ValueAnimator? = null
    private var lastChapterCommitMs = 0L
    private var pendingPreloadRunnable: Runnable? = null

    init {
        clipChildren = true
        clipToPadding = true
        activeSlot = createSlot()
        addView(activeSlot.webView)
        controller.attachPager(this)
        controller.attach(activeSlot.webView)
        setIdleLayout()
    }

    private fun ensureMeasurerWebView(): WebView {
        measurerWebView?.let { return it }
        val mwv = createMeasurerWebView()
        addView(mwv, 0)
        measurerWebView = mwv
        return mwv
    }

    private fun teardownMeasurerWebView() {
        val mwv = measurerWebView ?: run {
            measurerLoaded = false
            measurerReady = false
            return
        }
        measurerWebView = null
        measurerLoaded = false
        measurerReady = false
        runCatching {
            mwv.stopLoading()
            mwv.loadUrl("about:blank")
            mwv.removeJavascriptInterface("AndroidReaderMeasurer")
            removeView(mwv)
            mwv.destroy()
        }
    }

    private fun ensureNeighborSlot(dir: Int): WebViewSlot {
        if (dir > 0) {
            nextSlot?.let { return it }
        } else {
            prevSlot?.let { return it }
        }
        val slot = createSlot()
        slot.webView.translationX = 0f
        slot.webView.alpha = 0f
        slot.webView.visibility = View.INVISIBLE
        slot.webView.isFocusable = false
        slot.webView.isFocusableInTouchMode = false
        slot.webView.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        val activeIdx = indexOfChild(activeSlot.webView).coerceAtLeast(0)
        addView(slot.webView, activeIdx)
        if (dir > 0) {
            nextSlot = slot
        } else {
            prevSlot = slot
        }
        return slot
    }

    private fun destroySlot(slot: WebViewSlot?) {
        slot ?: return
        if (slot.loadedUrl.isNotEmpty()) {
            pendingBootByUrl.remove(slot.loadedUrl)
        }
        slot.sectionIndex = -1
        slot.loadedUrl = ""
        slot.isReady = false
        slot.isPainted = false
        slot.appliedConfig = ""
        slot.appliedNotesJson = ""
        slot.bootedConfig = ""
        slot.bootedNotesJson = ""
        runCatching {
            slot.webView.stopLoading()
            slot.webView.loadUrl("about:blank")
            slot.webView.removeJavascriptInterface("AndroidReaderBridge")
            removeView(slot.webView)
            slot.webView.destroy()
        }
    }

    private fun createMeasurerWebView(): WebView = WebView(context).apply {
        layoutParams = LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        )
        alpha = 0f
        isFocusable = false
        isFocusableInTouchMode = false
        isClickable = false
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        isVerticalScrollBarEnabled = false
        isHorizontalScrollBarEnabled = false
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
        addJavascriptInterface(
            NativeMeasurerCallbacks(
                mainHandler = mainHandler,
                onReadyCallback = {
                    if (destroyed) return@NativeMeasurerCallbacks
                    measurerReady = true
                    dispatchQueuedMeasureIfReady()
                },
                onMeasuredCallback = { jobId, layoutKey, pagesJson ->
                    handleBookPaginationMeasured(jobId, layoutKey, pagesJson)
                },
            ),
            "AndroidReaderMeasurer",
        )
        webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(
                view: WebView?,
                request: WebResourceRequest,
            ): WebResourceResponse? = interceptLocalRequest(
                context = context,
                request = request,
                bookId = bookId,
                bookTitle = bookTitle,
                chineseModeProvider = { chineseConversion },
                paletteProvider = { bgHex to fgHex },
            )
        }
    }

    private fun createSlot(): WebViewSlot {
        lateinit var slot: WebViewSlot
        val wv = ReaderWebView(context).apply {
            layoutParams = LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            setBackgroundColor(Color.TRANSPARENT)
            isVerticalScrollBarEnabled = false
            isHorizontalScrollBarEnabled = false
            bridgeReadyProvider = { !destroyed && slot === activeSlot && slot.isReady }
            fallbackTapHandler = { nx, ny ->
                if (!destroyed && slot === activeSlot) onTap(nx, ny)
            }
            requestReloadHandler = {
                if (!destroyed && slot === activeSlot) onRequestReload()
            }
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
                onReadyCallback = { handleSlotBridgeReady(slot) },
                onTapCallback = { x, y ->
                    if (!destroyed && slot === activeSlot) onTap(x, y)
                },
                onChapterBoundaryCallback = { dir ->
                    if (!destroyed && slot === activeSlot) handleActiveChapterBoundary(dir)
                },
                onPositionChangedCallback = { c, t, f, l ->
                    handleSlotPositionChanged(slot, c, t, f, l)
                },
                onSelectionChangedCallback = { has, ax, ty, by ->
                    if (!destroyed && slot === activeSlot) onSelectionChanged(has, ax, ty, by)
                },
                onHighlightTapCallback = { id ->
                    if (!destroyed && slot === activeSlot) onHighlightTap(id)
                },
                onImageTapCallback = { src ->
                    if (!destroyed && slot === activeSlot) onImageTap(src)
                },
                onFootnoteTapCallback = { lbl, txt, nx, nt, nb ->
                    if (!destroyed && slot === activeSlot) onFootnoteTap(lbl, txt, nx, nt, nb)
                },
                onInternalLinkCallback = { href ->
                    if (!destroyed && slot === activeSlot) onInternalLink(href)
                },
                onTouchHeartbeatCallback = {
                    if (!destroyed && slot === activeSlot) slot.webView.markJsTouchHeartbeat()
                },
                onUserNavigateCallback = {
                    if (!destroyed && slot === activeSlot) onUserNavigate()
                },
                onTtsMarkVisibleCallback = {
                    if (!destroyed && slot === activeSlot) onTtsMarkVisible()
                },
                onBridgeBootedCallback = { handleSlotBridgeBooted(slot) },
                onFirstPaintReadyCallback = { handleSlotFirstPaintReady(slot) },
                onSelectionStateCallback = { has, show, ax, ty, by ->
                    if (!destroyed && slot === activeSlot) {
                        onSelectionState?.invoke(has, show, ax, ty, by) ?: onSelectionChanged(has, ax, ty, by)
                    }
                },
            )
            addJavascriptInterface(bridgeObj, "AndroidReaderBridge")
            webViewClient = object : WebViewClient() {
                override fun shouldInterceptRequest(
                    view: WebView?,
                    request: WebResourceRequest,
                ): WebResourceResponse? = interceptLocalRequest(
                    context = context,
                    request = request,
                    bookId = bookId,
                    bookTitle = bookTitle,
                    chineseModeProvider = { chineseConversion },
                    paletteProvider = { bgHex to fgHex },
                    consumeBootJson = { u -> pendingBootByUrl.remove(u) },
                    usePrefetch = true,
                )

                override fun onPageFinished(view: WebView?, url: String?) {
                    if (destroyed || url.isNullOrBlank() || url == "about:blank") return
                    mainHandler.postDelayed(
                        {
                            if (!destroyed && !slot.isReady && slot.loadedUrl.isNotEmpty() && slot.loadedUrl == url) {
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
        }
        slot = WebViewSlot(wv)
        return slot
    }

    private fun allSlots(): List<WebViewSlot> = listOfNotNull(prevSlot, activeSlot, nextSlot)

    private fun notesForSection(sec: Int): List<BookNoteDto> =
        notes.filter { it.sectionIndex.toInt() == sec }

    private fun configForSection(sec: Int): String =
        patchBridgeConfigChapterFlags(
            baseJson = configJson,
            hasPrev = sec > 0,
            hasNext = sec + 1 < totalSections,
        )

    private fun schedulePaintFallbackIfNeeded(slot: WebViewSlot, expectedUrl: String) {
        mainHandler.postDelayed(
            {
                if (!destroyed && slot === activeSlot && slot.loadedUrl == expectedUrl && !slot.isPainted) {
                    slot.isPainted = true
                    controller.firstPaintReadyTick += 1
                    refreshExactPaginationIfNeeded()
                }
            },
            500L,
        )
    }

    private fun handleSlotBridgeBooted(slot: WebViewSlot) {
        if (destroyed || slot.loadedUrl.isEmpty() || slot.sectionIndex < 0) return
        val liveConfig = configForSection(slot.sectionIndex)
        val liveNotes = notesForSection(slot.sectionIndex)
        val liveNotesJson = controller.encodeNotesJson(liveNotes)
        slot.isReady = true
        slot.appliedConfig = slot.bootedConfig
        slot.appliedNotesJson = slot.bootedNotesJson

        if (liveConfig != slot.appliedConfig) {
            slot.appliedConfig = liveConfig
            controller.applySettingsJsonOn(slot.webView, liveConfig)
        }
        if (liveNotesJson != slot.appliedNotesJson) {
            slot.appliedNotesJson = liveNotesJson
            controller.renderHighlightsOn(slot.webView, liveNotes)
        }

        if (slot === activeSlot) {
            controller.bridgeReady = true
            controller.bridgeReadyTick += 1
            if (!pendingAnchor.isNullOrEmpty()) {
                pendingAnchor = null
                onAnchorApplied()
            }
            if (!pendingSearchQuery.isNullOrBlank()) {
                pendingSearchQuery = null
                onSearchHighlightApplied()
            }
            scheduleAdjacentPreload()
            schedulePaintFallbackIfNeeded(slot, slot.loadedUrl)
        }
    }

    private fun handleSlotFirstPaintReady(slot: WebViewSlot) {
        if (destroyed || slot.loadedUrl.isEmpty() || slot.sectionIndex < 0) return
        slot.isPainted = true
        if (slot === activeSlot) {
            controller.firstPaintReadyTick += 1
            refreshExactPaginationIfNeeded()
        }
    }

    private fun handleSlotBridgeReady(slot: WebViewSlot) {
        if (destroyed || slot.loadedUrl.isEmpty() || slot.sectionIndex < 0) return
        val slotConfig = configForSection(slot.sectionIndex)
        val slotNotes = notesForSection(slot.sectionIndex)
        slot.isReady = true
        slot.appliedConfig = slotConfig
        slot.appliedNotesJson = controller.encodeNotesJson(slotNotes)

        if (slot === activeSlot) {
            controller.bridgeReady = true
            controller.bridgeReadyTick += 1
            val anchor = pendingAnchor?.takeIf { it.isNotEmpty() } ?: slot.initialAnchor
            val search = pendingSearchQuery
            controller.initChapterOn(
                webView = slot.webView,
                configJson = slotConfig,
                notes = slotNotes,
                anchor = anchor,
                searchQuery = search,
                ttsSnippet = activeTtsText,
                ttsAutoFollow = ttsAutoFollow,
            )
            if (!pendingAnchor.isNullOrEmpty()) {
                pendingAnchor = null
                onAnchorApplied()
            }
            if (!pendingSearchQuery.isNullOrBlank()) {
                pendingSearchQuery = null
                onSearchHighlightApplied()
            }
            scheduleAdjacentPreload()
            schedulePaintFallbackIfNeeded(slot, slot.loadedUrl)
        } else {
            val anchor = if (slot === prevSlot) "__LAST__" else "char:0"
            slot.initialAnchor = anchor
            controller.initChapterOn(
                webView = slot.webView,
                configJson = slotConfig,
                notes = slotNotes,
                anchor = anchor,
                searchQuery = null,
                ttsSnippet = null,
                ttsAutoFollow = false,
            )
        }
    }

    private fun handleSlotPositionChanged(
        slot: WebViewSlot,
        pageCur: Int,
        pageTotal: Int,
        fraction: Double,
        locator: String,
    ) {
        if (destroyed) return
        val safeTotal = pageTotal.coerceAtLeast(1)
        val safeCur = pageCur.coerceIn(1, safeTotal)
        val layoutChanged = slot.pageCur != safeCur || slot.pageTotal != safeTotal
        slot.pageCur = safeCur
        slot.pageTotal = safeTotal
        slot.fraction = fraction
        slot.locator = locator.ifBlank { "char:0" }
        if (slot === activeSlot) {
            val prevCur = lastActivePageCur
            lastActivePageCur = safeCur
            if (prevCur == Int.MAX_VALUE) {
                activePageMovingBackward = safeCur < safeTotal
            } else if (safeCur != prevCur) {
                activePageMovingBackward = safeCur < prevCur
            }
            onPositionChanged(safeCur, safeTotal, fraction, slot.locator)
            if (layoutChanged && isHorizontalPaginated && activeSlot.isReady) {
                scheduleAdjacentPreload()
            }
        }
    }

    private fun handleActiveChapterBoundary(dir: Int) {
        if (destroyed) return
        if (isDraggingBoundary || transitionAnimator != null || (SystemClock.uptimeMillis() - lastChapterCommitMs) < 350L) {
            return
        }
        val targetSec = activeSlot.sectionIndex + dir
        if (isHorizontalPaginated && targetSec in 0 until totalSections) {
            animateTurnToAdjacent(dir)
        } else {
            onChapterBoundary(dir)
        }
    }

    fun requestPageTurn(dir: Int): Boolean {
        if (destroyed || !isHorizontalPaginated || !activeSlot.isReady) return false
        if (transitionAnimator != null) {
            finishTransitionImmediately()
        }
        val atBoundary = if (dir > 0) {
            activeSlot.pageCur >= activeSlot.pageTotal
        } else {
            activeSlot.pageCur <= 1
        }
        if (!atBoundary) return false
        val targetSec = activeSlot.sectionIndex + dir
        if (targetSec !in 0 until totalSections) {
            onChapterBoundary(dir)
            return true
        }
        animateTurnToAdjacent(dir)
        return true
    }

    fun syncFromCompose(
        sectionIndex: Int,
        epubSpine: List<String>,
        totalSections: Int,
        chineseConversion: String,
        contentRevision: Int,
        bgHex: String,
        fgHex: String,
        configJson: String,
        notes: List<BookNoteDto>,
        pendingAnchor: String?,
        pendingSearchQuery: String?,
        activeTtsText: String?,
        ttsAutoFollow: Boolean,
        hasTextSelection: Boolean,
        isHorizontalPaginated: Boolean,
        animatePageTurn: Boolean,
        onAnchorApplied: () -> Unit,
        onSearchHighlightApplied: () -> Unit,
        onTap: (Float, Float) -> Unit,
        onChapterBoundary: (Int) -> Unit,
        onSeamlessChapterTransition: (Int, Int, Int, Double, String) -> Unit,
        onPositionChanged: (Int, Int, Double, String) -> Unit,
        onSelectionChanged: (Boolean, Float, Float, Float) -> Unit,
        onSelectionState: ((Boolean, Boolean, Float, Float, Float) -> Unit)? = null,
        onHighlightTap: (String) -> Unit,
        onImageTap: (String) -> Unit,
        onFootnoteTap: (String, String, Float, Float, Float) -> Unit,
        onInternalLink: (String) -> Unit,
        onRequestReload: () -> Unit,
        onExactPaginationPending: (String) -> Unit,
        onExactPaginationReady: (String, List<Int>) -> Unit,
        onUserNavigate: () -> Unit = {},
        onTtsMarkVisible: () -> Unit = {},
    ) {
        if (destroyed) return
        val wasPaginated = this.isHorizontalPaginated
        val bgChanged = this.bgHex != bgHex

        this.epubSpine = epubSpine
        this.totalSections = totalSections.coerceAtLeast(1)
        this.chineseConversion = chineseConversion
        this.contentRevision = contentRevision
        this.bgHex = bgHex
        this.fgHex = fgHex
        this.configJson = configJson
        this.notes = notes
        this.pendingAnchor = pendingAnchor
        this.pendingSearchQuery = pendingSearchQuery
        this.activeTtsText = activeTtsText
        this.ttsAutoFollow = ttsAutoFollow
        this.hasTextSelection = hasTextSelection
        this.isHorizontalPaginated = isHorizontalPaginated
        this.animatePageTurn = animatePageTurn
        this.onAnchorApplied = onAnchorApplied
        this.onSearchHighlightApplied = onSearchHighlightApplied
        this.onTap = onTap
        this.onChapterBoundary = onChapterBoundary
        this.onSeamlessChapterTransition = onSeamlessChapterTransition
        this.onPositionChanged = onPositionChanged
        this.onSelectionChanged = onSelectionChanged
        this.onSelectionState = onSelectionState
        this.onHighlightTap = onHighlightTap
        this.onImageTap = onImageTap
        this.onFootnoteTap = onFootnoteTap
        this.onInternalLink = onInternalLink
        this.onRequestReload = onRequestReload
        this.onExactPaginationPending = onExactPaginationPending
        this.onExactPaginationReady = onExactPaginationReady
        this.onUserNavigate = onUserNavigate
        this.onTtsMarkVisible = onTtsMarkVisible

        if (bgChanged) {
            setBackgroundColor(Color.TRANSPARENT)
            allSlots().forEach { it.webView.setBackgroundColor(Color.TRANSPARENT) }
        }

        val targetUrl = buildChapterUrl(
            bookId = bookId,
            format = format,
            sectionIndex = sectionIndex,
            epubSpine = epubSpine,
            totalSections = this.totalSections,
            chineseConversion = chineseConversion,
            contentRevision = contentRevision,
        )

        if (targetUrl != null && (activeSlot.sectionIndex != sectionIndex || activeSlot.loadedUrl != targetUrl)) {
            cancelTransitionOnly()
            val canPromoteNext = isHorizontalPaginated &&
                nextSlot?.sectionIndex == sectionIndex &&
                nextSlot?.loadedUrl == targetUrl &&
                nextSlot?.isReady == true &&
                (pendingAnchor.isNullOrEmpty() || pendingAnchor == "char:0") &&
                pendingSearchQuery.isNullOrBlank()
            val canPromotePrev = isHorizontalPaginated &&
                prevSlot?.sectionIndex == sectionIndex &&
                prevSlot?.loadedUrl == targetUrl &&
                prevSlot?.isReady == true &&
                pendingAnchor == "__LAST__" &&
                pendingSearchQuery.isNullOrBlank()

            when {
                canPromoteNext -> promoteSlotFromExternal(1)
                canPromotePrev -> promoteSlotFromExternal(-1)
                else -> {
                    activeSlot.initialAnchor = pendingAnchor?.takeIf { it.isNotEmpty() } ?: "char:0"
                    loadSlot(activeSlot, sectionIndex, targetUrl, isActive = true)
                    setIdleLayout()
                }
            }
        }

        // Propagate updated view settings and section notes to all ready slots.
        allSlots().forEach { slot ->
            if (slot.isReady && slot.sectionIndex >= 0) {
                val slotConfig = configForSection(slot.sectionIndex)
                if (slot.appliedConfig != slotConfig) {
                    slot.appliedConfig = slotConfig
                    controller.applySettingsJsonOn(slot.webView, slotConfig)
                }
                val slotNotes = notesForSection(slot.sectionIndex)
                val notesJson = controller.encodeNotesJson(slotNotes)
                if (slot.appliedNotesJson != notesJson) {
                    slot.appliedNotesJson = notesJson
                    controller.renderHighlightsOn(slot.webView, slotNotes)
                }
            }
        }

        if (!isHorizontalPaginated) {
            if (wasPaginated) {
                cancelTransitionOnly()
                setIdleLayout()
            }
            destroySlot(prevSlot)
            prevSlot = null
            destroySlot(nextSlot)
            nextSlot = null
        } else if (activeSlot.isReady) {
            ensureAdjacentPreloaded()
        }

        refreshExactPaginationIfNeeded()
    }

    private fun refreshExactPaginationIfNeeded() {
        if (destroyed || width <= 0 || height <= 0 || totalSections <= 1 || !activeSlot.isPainted) return
        val viewportW = (width / density).toInt().coerceAtLeast(300)
        val viewportH = (height / density).toInt().coerceAtLeast(200)
        val layoutKey = computePaginationLayoutKey(
            bookId = bookId,
            contentRevision = contentRevision,
            chineseConversion = chineseConversion,
            viewportWidthPx = viewportW,
            viewportHeightPx = viewportH,
            bridgeConfigJson = configJson,
        )
        if (layoutKey == activePaginationLayoutKey) return
        activePaginationLayoutKey = layoutKey

        pendingCacheLookupJob?.cancel()
        pendingCacheLookupJob = null
        pendingMeasureRunnable?.let { mainHandler.removeCallbacks(it) }
        pendingMeasureRunnable = null
        queuedMeasureJob = null
        if (measurerReady) {
            measurerWebView?.evaluateJavascript("window.ReaderMeasurer && window.ReaderMeasurer.cancel()", null)
        }

        val expectedSections = totalSections
        val snapshotBookId = bookId
        val snapshotFormat = format
        val snapshotSpine = epubSpine
        val snapshotConv = chineseConversion
        val snapshotRev = contentRevision
        pendingCacheLookupJob = ioScope.launch {
            val cached = PaginationCacheStore.load(context, snapshotBookId, layoutKey, expectedSections)
            mainHandler.post {
                if (destroyed || layoutKey != activePaginationLayoutKey) return@post
                if (cached != null) {
                    teardownMeasurerWebView()
                    onExactPaginationReady(layoutKey, cached)
                    return@post
                }

                onExactPaginationPending(layoutKey)
                val jobId = ++paginationJobCounter
                val urls = (0 until expectedSections).mapNotNull { sec ->
                    buildChapterUrl(
                        bookId = snapshotBookId,
                        format = snapshotFormat,
                        sectionIndex = sec,
                        epubSpine = snapshotSpine,
                        totalSections = expectedSections,
                        chineseConversion = snapshotConv,
                        contentRevision = snapshotRev,
                    )
                }
                if (urls.size != expectedSections) return@post
                val urlsJson = JSONArray(urls).toString()

                val runnable = Runnable {
                    pendingMeasureRunnable = null
                    if (destroyed || layoutKey != activePaginationLayoutKey) return@Runnable
                    queuedMeasureJob = Triple(jobId, layoutKey, urlsJson)
                    val mwv = ensureMeasurerWebView()
                    if (!measurerLoaded) {
                        measurerLoaded = true
                        mwv.loadUrl("https://$LOCAL_HOST/bridge/measure.html")
                    } else if (measurerReady) {
                        dispatchQueuedMeasureIfReady()
                    }
                }
                pendingMeasureRunnable = runnable
                mainHandler.postDelayed(runnable, 400L)
            }
        }
    }

    private fun dispatchQueuedMeasureIfReady() {
        val mwv = measurerWebView ?: return
        if (destroyed || !measurerReady) return
        val job = queuedMeasureJob ?: return
        val (jobId, layoutKey, urlsJson) = job
        if (layoutKey != activePaginationLayoutKey) {
            queuedMeasureJob = null
            return
        }
        queuedMeasureJob = null
        val qLayout = JSONObject.quote(layoutKey)
        val qFormat = JSONObject.quote(format)
        val qCfg = JSONObject.quote(configJson)
        val qUrls = JSONObject.quote(urlsJson)
        mwv.evaluateJavascript(
            "window.ReaderMeasurer && window.ReaderMeasurer.start($jobId, $qLayout, $qFormat, $qCfg, $qUrls)",
            null,
        )
    }

    private fun handleBookPaginationMeasured(jobId: Int, layoutKey: String, pagesJson: String) {
        if (destroyed || layoutKey != activePaginationLayoutKey || jobId != paginationJobCounter) return
        val pages = runCatching {
            val arr = JSONArray(pagesJson)
            List(arr.length()) { i -> arr.optInt(i, 1).coerceAtLeast(1) }
        }.getOrNull() ?: return
        if (pages.size != totalSections) return
        val snapshotBookId = bookId
        ioScope.launch {
            PaginationCacheStore.save(context, snapshotBookId, layoutKey, pages)
        }
        teardownMeasurerWebView()
        onExactPaginationReady(layoutKey, pages)
    }

    private fun loadSlot(slot: WebViewSlot, sectionIndex: Int, url: String, isActive: Boolean) {
        if (slot.loadedUrl.isNotEmpty() && slot.loadedUrl != url) {
            pendingBootByUrl.remove(slot.loadedUrl)
        }
        slot.sectionIndex = sectionIndex
        slot.loadedUrl = url
        slot.isReady = false
        slot.isPainted = false
        slot.pageCur = 1
        slot.pageTotal = 1
        slot.fraction = 0.0
        slot.locator = if (slot.initialAnchor == "__LAST__") "__LAST__" else "char:0"
        slot.appliedConfig = ""
        slot.appliedNotesJson = ""

        val slotConfig = configForSection(sectionIndex)
        val slotNotes = notesForSection(sectionIndex)
        val slotNotesJson = controller.encodeNotesJson(slotNotes)
        val anchor = if (isActive) {
            pendingAnchor?.takeIf { it.isNotEmpty() } ?: slot.initialAnchor
        } else {
            slot.initialAnchor
        }
        val search = if (isActive) pendingSearchQuery else null
        val tts = if (isActive) activeTtsText else null
        val follow = isActive && ttsAutoFollow
        slot.bootedConfig = slotConfig
        slot.bootedNotesJson = slotNotesJson
        val bootJson = JSONObject().apply {
            put("configJson", slotConfig)
            put("notesJson", slotNotesJson)
            put("anchor", anchor)
            put("searchQuery", search.orEmpty())
            put("ttsSnippet", tts.orEmpty())
            put("ttsAutoFollow", follow)
        }.toString()
        pendingBootByUrl[url] = bootJson

        if (isActive) {
            controller.bridgeReady = false
            lastActivePageCur = if (slot.initialAnchor == "__LAST__") Int.MAX_VALUE else 1
            activePageMovingBackward = false
        }
        slot.webView.loadUrl(url)
    }

    private fun scheduleAdjacentPreload() {
        pendingPreloadRunnable?.let { mainHandler.removeCallbacks(it) }
        val r = Runnable {
            pendingPreloadRunnable = null
            if (!destroyed && isHorizontalPaginated && activeSlot.isReady) {
                ensureAdjacentPreloaded()
            }
        }
        pendingPreloadRunnable = r
        mainHandler.post(r)
    }

    private fun ensureAdjacentPreloaded() {
        if (destroyed || isDraggingBoundary || transitionAnimator != null || activeSlot.sectionIndex < 0) return
        if (!isHorizontalPaginated || totalSections <= 1) {
            destroySlot(prevSlot)
            prevSlot = null
            destroySlot(nextSlot)
            nextSlot = null
            return
        }

        val nextSec = activeSlot.sectionIndex + 1
        val nearEnd = (activeSlot.pageTotal - activeSlot.pageCur) <= 1
        val nextUrl = if (nearEnd) {
            buildChapterUrl(
                bookId = bookId,
                format = format,
                sectionIndex = nextSec,
                epubSpine = epubSpine,
                totalSections = totalSections,
                chineseConversion = chineseConversion,
                contentRevision = contentRevision,
            )
        } else {
            null
        }
        if (nextUrl != null) {
            val ns = ensureNeighborSlot(1)
            if (ns.sectionIndex != nextSec || ns.loadedUrl != nextUrl) {
                ns.initialAnchor = "char:0"
                loadSlot(ns, nextSec, nextUrl, isActive = false)
            }
        } else {
            destroySlot(nextSlot)
            nextSlot = null
        }

        val prevSec = activeSlot.sectionIndex - 1
        val shouldPreloadPrev = activeSlot.sectionIndex > 0 && (
            (prevSlot != null && activeSlot.pageCur <= 2) ||
                (activeSlot.pageCur <= 1 && activePageMovingBackward)
            )
        val prevUrl = if (shouldPreloadPrev) {
            buildChapterUrl(
                bookId = bookId,
                format = format,
                sectionIndex = prevSec,
                epubSpine = epubSpine,
                totalSections = totalSections,
                chineseConversion = chineseConversion,
                contentRevision = contentRevision,
            )
        } else {
            null
        }
        if (prevUrl != null) {
            val ps = ensureNeighborSlot(-1)
            if (ps.sectionIndex != prevSec || ps.loadedUrl != prevUrl) {
                ps.initialAnchor = "__LAST__"
                loadSlot(ps, prevSec, prevUrl, isActive = false)
            }
        } else {
            destroySlot(prevSlot)
            prevSlot = null
        }
    }

    private fun setIdleLayout() {
        currentTransitionTx = 0f
        prevSlot?.webView?.apply {
            translationX = 0f
            alpha = 0f
            visibility = View.INVISIBLE
            isFocusable = false
            isFocusableInTouchMode = false
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        nextSlot?.webView?.apply {
            translationX = 0f
            alpha = 0f
            visibility = View.INVISIBLE
            isFocusable = false
            isFocusableInTouchMode = false
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        activeSlot.webView.apply {
            translationX = 0f
            alpha = 1f
            visibility = View.VISIBLE
            isFocusable = true
            isFocusableInTouchMode = true
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
        }

        bringChildToFront(activeSlot.webView)
    }

    private fun prepareTransitionStack(dir: Int) {
        val adj = ensureNeighborSlot(dir)
        val other = if (dir > 0) prevSlot else nextSlot
        val targetSec = activeSlot.sectionIndex + dir
        val targetUrl = buildChapterUrl(
            bookId = bookId,
            format = format,
            sectionIndex = targetSec,
            epubSpine = epubSpine,
            totalSections = totalSections,
            chineseConversion = chineseConversion,
            contentRevision = contentRevision,
        )
        if (targetUrl != null && (adj.sectionIndex != targetSec || adj.loadedUrl != targetUrl)) {
            adj.initialAnchor = if (dir < 0) "__LAST__" else "char:0"
            loadSlot(adj, targetSec, targetUrl, isActive = false)
        }
        val w = width.toFloat().coerceAtLeast(1f)
        other?.webView?.apply {
            translationX = 0f
            alpha = 0f
            visibility = View.INVISIBLE
        }
        adj.webView.translationX = (if (dir > 0) w else -w) + currentTransitionTx
        adj.webView.alpha = 1f
        adj.webView.visibility = View.VISIBLE
        bringChildToFront(adj.webView)
        bringChildToFront(activeSlot.webView)
    }

    private fun updateTransitionTranslations(dir: Int, tx: Float) {
        val w = width.toFloat().coerceAtLeast(1f)
        currentTransitionTx = tx
        activeSlot.webView.translationX = tx
        val adj = if (dir > 0) nextSlot else prevSlot
        adj?.webView?.translationX = (if (dir > 0) w else -w) + tx
    }

    private fun cancelTransitionOnly() {
        transitionAnimator?.let { anim ->
            transitionAnimator = null
            anim.removeAllListeners()
            anim.cancel()
        }
        isDraggingBoundary = false
        pointerDown = false
        currentTransitionTx = 0f
    }

    private fun finishTransitionImmediately() {
        val anim = transitionAnimator ?: return
        anim.end()
    }

    private fun animateTurnToAdjacent(dir: Int) {
        val targetSec = activeSlot.sectionIndex + dir
        if (targetSec !in 0 until totalSections) {
            onChapterBoundary(dir)
            return
        }
        if (transitionAnimator != null) {
            finishTransitionImmediately()
        }
        if (!animatePageTurn || width <= 0) {
            prepareTransitionStack(dir)
            commitSlotSwap(dir)
            return
        }
        prepareTransitionStack(dir)
        updateTransitionTranslations(dir, 0f)
        animateSettleTransition(dir = dir, committed = true, fromTx = 0f, isTap = true)
    }

    private fun animateSettleTransition(
        dir: Int,
        committed: Boolean,
        fromTx: Float,
        isTap: Boolean,
    ) {
        cancelTransitionOnly()
        val w = width.toFloat().coerceAtLeast(1f)
        val toTx = if (committed) -dir * w else 0f
        val remainingFrac = min(1f, abs(toTx - fromTx) / w)
        val dur = computePageTurnDurationMs(
            widthDp = w / density,
            remainingFraction = remainingFrac,
            isTap = isTap,
        )
        if (abs(toTx - fromTx) <= 1f || dur <= 0L) {
            if (committed) {
                commitSlotSwap(dir)
            } else {
                setIdleLayout()
            }
            return
        }

        val anim = ValueAnimator.ofFloat(fromTx, toTx).apply {
            duration = dur
            interpolator = PAGE_TURN_EASING
            addUpdateListener { va ->
                val v = va.animatedValue as Float
                updateTransitionTranslations(dir, v)
            }
            addListener(
                object : AnimatorListenerAdapter() {
                    private var handled = false
                    override fun onAnimationEnd(animation: Animator) {
                        if (handled || destroyed) return
                        handled = true
                        if (transitionAnimator === animation) {
                            transitionAnimator = null
                        }
                        if (committed) {
                            commitSlotSwap(dir)
                        } else {
                            setIdleLayout()
                        }
                    }
                },
            )
        }
        transitionAnimator = anim
        anim.start()
    }

    private fun rotateSlots(dir: Int) {
        val oldActive = activeSlot

        if (dir > 0) {
            val oldNext = nextSlot ?: run {
                setIdleLayout()
                return
            }
            val stalePrev = prevSlot
            prevSlot = oldActive
            activeSlot = oldNext
            nextSlot = null
            destroySlot(stalePrev)

            oldActive.initialAnchor = "__LAST__"
            oldActive.pageCur = oldActive.pageTotal
            oldActive.fraction = if (oldActive.pageTotal <= 1) 0.0 else 1.0
            if (oldActive.isReady) {
                controller.evalOn(
                    oldActive.webView,
                    "window.ReaderBridge && window.ReaderBridge.prepareForBackgroundSlot(true)",
                )
            }
        } else {
            val oldPrev = prevSlot ?: run {
                setIdleLayout()
                return
            }
            val staleNext = nextSlot
            nextSlot = oldActive
            activeSlot = oldPrev
            prevSlot = null
            destroySlot(staleNext)

            oldActive.initialAnchor = "char:0"
            oldActive.pageCur = 1
            oldActive.fraction = 0.0
            if (oldActive.isReady) {
                controller.evalOn(
                    oldActive.webView,
                    "window.ReaderBridge && window.ReaderBridge.prepareForBackgroundSlot(false)",
                )
            }
        }
        lastActivePageCur = activeSlot.pageCur
        activePageMovingBackward = dir < 0

        if (activeSlot.isReady) {
            controller.evalOn(
                activeSlot.webView,
                "window.ReaderBridge && window.ReaderBridge.setPinnedToLast(false)",
            )
        }
        setIdleLayout()
        controller.attach(activeSlot.webView)
        controller.bridgeReady = activeSlot.isReady
        if (activeSlot.isReady) {
            activeSlot.isPainted = true
            controller.bridgeReadyTick += 1
            controller.firstPaintReadyTick += 1
        }
    }

    private fun commitSlotSwap(dir: Int) {
        lastChapterCommitMs = SystemClock.uptimeMillis()
        rotateSlots(dir)
        val promoted = activeSlot
        onSeamlessChapterTransition(
            promoted.sectionIndex,
            promoted.pageCur,
            promoted.pageTotal,
            promoted.fraction,
            promoted.locator,
        )
        if (promoted.isReady) {
            scheduleAdjacentPreload()
        }
    }

    private fun promoteSlotFromExternal(dir: Int) {
        rotateSlots(dir)
        val promoted = activeSlot
        if (!pendingAnchor.isNullOrEmpty()) {
            pendingAnchor = null
            onAnchorApplied()
        }
        if (!pendingSearchQuery.isNullOrBlank()) {
            pendingSearchQuery = null
            onSearchHighlightApplied()
        }
        onPositionChanged(
            promoted.pageCur,
            promoted.pageTotal,
            promoted.fraction,
            promoted.locator,
        )
        scheduleAdjacentPreload()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        if (w != oldw || h != oldh) {
            if (transitionAnimator != null) {
                finishTransitionImmediately()
            } else if (isDraggingBoundary) {
                isDraggingBoundary = false
                pointerDown = false
                setIdleLayout()
            }
            if (w > 0 && h > 0) {
                refreshExactPaginationIfNeeded()
            }
        }
    }

    override fun onInterceptTouchEvent(ev: MotionEvent): Boolean {
        if (destroyed || !isHorizontalPaginated || !animatePageTurn || width <= 0) {
            return false
        }
        when (ev.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                if (transitionAnimator != null) {
                    finishTransitionImmediately()
                }
                pointerDown = true
                activePointerId = ev.getPointerId(0)
                downX = ev.x
                downY = ev.y
                downTimeMs = ev.eventTime
                lastMoveX = ev.x
                lastMoveTimeMs = ev.eventTime
                dragVelocityDpPerMs = 0f
                childClaimedDrag = false
                isDraggingBoundary = false
                dragDir = 0
                interceptOriginX = ev.x
                return false
            }
            MotionEvent.ACTION_POINTER_DOWN -> {
                pointerDown = false
                childClaimedDrag = true
                return false
            }
            MotionEvent.ACTION_MOVE -> {
                if (!pointerDown || childClaimedDrag || !activeSlot.isReady) return false
                val idx = ev.findPointerIndex(activePointerId)
                if (idx < 0) return false
                val curX = ev.getX(idx)
                val curY = ev.getY(idx)
                val dx = curX - downX
                val dy = curY - downY
                val dtMove = ev.eventTime - lastMoveTimeMs
                if (dtMove in 1..119) {
                    dragVelocityDpPerMs = ((curX - lastMoveX) / density) / dtMove.toFloat()
                }
                lastMoveX = curX
                lastMoveTimeMs = ev.eventTime

                val minDx = if (hasTextSelection) 48f * density else touchSlopPx
                val ratio = if (hasTextSelection) 1.3f else 1.1f
                if (abs(dx) < minDx && abs(dy) < touchSlopPx) {
                    return false
                }
                if (abs(dx) <= abs(dy) * ratio) {
                    if (abs(dy) >= touchSlopPx) {
                        childClaimedDrag = true
                    }
                    return false
                }
                if (abs(dx) < minDx) return false

                val dir = if (dx < 0f) 1 else -1
                val atBoundary = if (dir > 0) {
                    activeSlot.pageCur >= activeSlot.pageTotal
                } else {
                    activeSlot.pageCur <= 1
                }
                val hasAdjacent = if (dir > 0) {
                    activeSlot.sectionIndex + 1 < totalSections
                } else {
                    activeSlot.sectionIndex > 0
                }
                if (!atBoundary || !hasAdjacent) {
                    childClaimedDrag = true
                    return false
                }

                if (hasTextSelection) {
                    controller.evalOn(
                        activeSlot.webView,
                        "window.ReaderBridge && window.ReaderBridge.clearSelection()",
                    )
                }
                isDraggingBoundary = true
                dragDir = dir
                interceptOriginX = curX
                prepareTransitionStack(dir)
                parent?.requestDisallowInterceptTouchEvent(true)
                return true
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                pointerDown = false
                childClaimedDrag = false
                return false
            }
        }
        return false
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (destroyed || !isDraggingBoundary) return super.onTouchEvent(event)
        val w = width.toFloat().coerceAtLeast(1f)
        when (event.actionMasked) {
            MotionEvent.ACTION_POINTER_DOWN -> {
                isDraggingBoundary = false
                pointerDown = false
                animateSettleTransition(dragDir, committed = false, fromTx = currentTransitionTx, isTap = false)
                return true
            }
            MotionEvent.ACTION_MOVE -> {
                val idx = event.findPointerIndex(activePointerId)
                if (idx < 0) return true
                val curX = event.getX(idx)
                val dtMove = event.eventTime - lastMoveTimeMs
                if (dtMove in 1..119) {
                    dragVelocityDpPerMs = ((curX - lastMoveX) / density) / dtMove.toFloat()
                }
                lastMoveX = curX
                lastMoveTimeMs = event.eventTime

                val rawDx = curX - interceptOriginX
                val isSinglePageChapter = activeSlot.pageTotal <= 1
                val canCrossNext = activeSlot.sectionIndex + 1 < totalSections
                val canCrossPrev = activeSlot.sectionIndex > 0

                if (isSinglePageChapter && rawDx != 0f) {
                    val desiredDir = if (rawDx < 0f) 1 else -1
                    val canCrossDesired = if (desiredDir > 0) canCrossNext else canCrossPrev
                    if (desiredDir != dragDir && canCrossDesired) {
                        val oldAdj = if (dragDir > 0) nextSlot else prevSlot
                        oldAdj?.webView?.translationX = 0f
                        dragDir = desiredDir
                        prepareTransitionStack(dragDir)
                    }
                    val tx = computeCrossChapterDragTranslation(
                        rawDxPx = rawDx,
                        widthPx = w,
                        density = density,
                        canCrossPrev = canCrossPrev,
                        canCrossNext = canCrossNext,
                    )
                    if ((dragDir > 0 && tx <= 0f) || (dragDir < 0 && tx >= 0f)) {
                        updateTransitionTranslations(dragDir, tx)
                    } else {
                        currentTransitionTx = tx
                        activeSlot.webView.translationX = tx
                        val adj = if (dragDir > 0) nextSlot else prevSlot
                        adj?.webView?.translationX = if (dragDir > 0) w else -w
                    }
                } else {
                    val tx = if (dragDir > 0) {
                        rawDx.coerceIn(-w, 0f)
                    } else {
                        rawDx.coerceIn(0f, w)
                    }
                    updateTransitionTranslations(dragDir, tx)
                }
                return true
            }
            MotionEvent.ACTION_UP -> {
                val idx = event.findPointerIndex(activePointerId)
                val curX = if (idx >= 0) event.getX(idx) else lastMoveX
                val totalDx = curX - downX
                val dt = (event.eventTime - downTimeMs).coerceAtLeast(1L)
                val dir = dragDir
                val tx = currentTransitionTx
                isDraggingBoundary = false
                pointerDown = false
                val validDirection = (dir > 0 && tx < 0f) || (dir < 0 && tx > 0f)
                val committed = validDirection && shouldCommitHorizontalPageTurn(
                    dir = dir,
                    totalDxDp = totalDx / density,
                    velocityDpPerMs = dragVelocityDpPerMs,
                    widthDp = w / density,
                    durationMs = dt,
                )
                animateSettleTransition(dir = dir, committed = committed, fromTx = tx, isTap = false)
                return true
            }
            MotionEvent.ACTION_CANCEL -> {
                val dir = dragDir
                val tx = currentTransitionTx
                isDraggingBoundary = false
                pointerDown = false
                animateSettleTransition(dir = dir, committed = false, fromTx = tx, isTap = false)
                return true
            }
        }
        return true
    }

    fun destroyAll() {
        if (destroyed) return
        destroyed = true
        pendingCacheLookupJob?.cancel()
        pendingCacheLookupJob = null
        ioScope.cancel()
        pendingBootByUrl.clear()
        pendingPreloadRunnable?.let { mainHandler.removeCallbacks(it) }
        pendingPreloadRunnable = null
        pendingMeasureRunnable?.let { mainHandler.removeCallbacks(it) }
        pendingMeasureRunnable = null
        queuedMeasureJob = null
        cancelTransitionOnly()
        controller.detach()
        teardownMeasurerWebView()
        allSlots().forEach { destroySlot(it) }
        prevSlot = null
        nextSlot = null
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
    epubSpine: List<String>,
    totalSections: Int,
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
    hasTextSelection: Boolean = false,
    isHorizontalPaginated: Boolean = true,
    animatePageTurn: Boolean = true,
    onAnchorApplied: () -> Unit,
    onSearchHighlightApplied: () -> Unit,
    onTap: (Float, Float) -> Unit,
    onChapterBoundary: (Int) -> Unit,
    onSeamlessChapterTransition: (Int, Int, Int, Double, String) -> Unit,
    onPositionChanged: (Int, Int, Double, String) -> Unit,
    onSelectionChanged: (Boolean, Float, Float, Float) -> Unit,
    onSelectionState: ((Boolean, Boolean, Float, Float, Float) -> Unit)? = null,
    onHighlightTap: (String) -> Unit,
    onImageTap: (String) -> Unit,
    onFootnoteTap: (String, String, Float, Float, Float) -> Unit,
    onInternalLink: (String) -> Unit,
    onRequestReload: () -> Unit = {},
    onExactPaginationPending: (String) -> Unit = {},
    onExactPaginationReady: (String, List<Int>) -> Unit = { _, _ -> },
    onUserNavigate: () -> Unit = {},
    onTtsMarkVisible: () -> Unit = {},
) {
    val latestOnTap by rememberUpdatedState(onTap)
    val latestOnBoundary by rememberUpdatedState(onChapterBoundary)
    val latestOnSeamlessTransition by rememberUpdatedState(onSeamlessChapterTransition)
    val latestOnPosition by rememberUpdatedState(onPositionChanged)
    val latestOnSelection by rememberUpdatedState(onSelectionChanged)
    val latestOnSelectionState by rememberUpdatedState(onSelectionState)
    val latestOnHighlightTap by rememberUpdatedState(onHighlightTap)
    val latestOnImageTap by rememberUpdatedState(onImageTap)
    val latestOnFootnoteTap by rememberUpdatedState(onFootnoteTap)
    val latestOnInternalLink by rememberUpdatedState(onInternalLink)
    val latestOnAnchorApplied by rememberUpdatedState(onAnchorApplied)
    val latestOnSearchApplied by rememberUpdatedState(onSearchHighlightApplied)
    val latestOnRequestReload by rememberUpdatedState(onRequestReload)
    val latestOnExactPaginationPending by rememberUpdatedState(onExactPaginationPending)
    val latestOnExactPaginationReady by rememberUpdatedState(onExactPaginationReady)
    val latestOnUserNavigate by rememberUpdatedState(onUserNavigate)
    val latestOnTtsMarkVisible by rememberUpdatedState(onTtsMarkVisible)

    val mainHandler = remember { Handler(Looper.getMainLooper()) }
    val pagerContainerHolder = remember { arrayOfNulls<ReflowPagerContainer>(1) }

    val targetUrl = remember(bookId, format, sectionIndex, epubSpine, totalSections, chineseConversion, contentRevision) {
        buildChapterUrl(
            bookId = bookId,
            format = format,
            sectionIndex = sectionIndex,
            epubSpine = epubSpine,
            totalSections = totalSections,
            chineseConversion = chineseConversion,
            contentRevision = contentRevision,
        ).orEmpty()
    }

    LaunchedEffect(pendingAnchor, pendingSearchQuery, targetUrl, controller.bridgeReadyTick) {
        if (!controller.bridgeReady || targetUrl.isEmpty()) return@LaunchedEffect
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

    DisposableEffect(bookId) {
        onDispose {
            pagerContainerHolder[0]?.destroyAll()
            pagerContainerHolder[0] = null
            controller.detach()
        }
    }

    AndroidView(
        modifier = modifier,
        factory = { ctx ->
            ReflowPagerContainer(
                context = ctx,
                controller = controller,
                mainHandler = mainHandler,
                bookId = bookId,
                bookTitle = bookTitle,
                format = format,
                initialBgHex = bgHex,
            ).also { container ->
                container.layoutParams = ViewGroup.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT,
                )
                container.setBackgroundColor(Color.TRANSPARENT)
                pagerContainerHolder[0] = container
            }
        },
        update = { container ->
            container.syncFromCompose(
                sectionIndex = sectionIndex,
                epubSpine = epubSpine,
                totalSections = totalSections,
                chineseConversion = chineseConversion,
                contentRevision = contentRevision,
                bgHex = bgHex,
                fgHex = fgHex,
                configJson = configJson,
                notes = notes,
                pendingAnchor = pendingAnchor,
                pendingSearchQuery = pendingSearchQuery,
                activeTtsText = activeTtsText,
                ttsAutoFollow = ttsAutoFollow,
                hasTextSelection = hasTextSelection,
                isHorizontalPaginated = isHorizontalPaginated,
                animatePageTurn = animatePageTurn,
                onAnchorApplied = latestOnAnchorApplied,
                onSearchHighlightApplied = latestOnSearchApplied,
                onTap = latestOnTap,
                onChapterBoundary = latestOnBoundary,
                onSeamlessChapterTransition = latestOnSeamlessTransition,
                onPositionChanged = latestOnPosition,
                onSelectionChanged = latestOnSelection,
                onSelectionState = latestOnSelectionState,
                onHighlightTap = latestOnHighlightTap,
                onImageTap = latestOnImageTap,
                onFootnoteTap = latestOnFootnoteTap,
                onInternalLink = latestOnInternalLink,
                onRequestReload = latestOnRequestReload,
                onExactPaginationPending = latestOnExactPaginationPending,
                onExactPaginationReady = latestOnExactPaginationReady,
                onUserNavigate = latestOnUserNavigate,
                onTtsMarkVisible = latestOnTtsMarkVisible,
            )
        },
    )
}
