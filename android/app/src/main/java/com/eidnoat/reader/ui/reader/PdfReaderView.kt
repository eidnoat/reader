package com.eidnoat.reader.ui.reader

import android.graphics.Bitmap
import android.os.SystemClock
import android.util.LruCache
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.ColorMatrix
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.eidnoat.reader.R
import com.eidnoat.reader.core.ReaderCoreHolder
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.BookNoteDto
import uniffi.reader_ffi.PdfCharRangeDto
import uniffi.reader_ffi.PdfVocabMarkDto
import uniffi.reader_ffi.PdfTextSelectionDto
import uniffi.reader_ffi.PdfTextSegmentDto
import java.nio.ByteBuffer
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.roundToInt

private const val FALLBACK_DARK_FG_R = 0xD4 / 255f
private const val FALLBACK_DARK_FG_G = 0xD7 / 255f
private const val FALLBACK_DARK_FG_B = 0xDC / 255f

/**
 * Maps PDF paper white (255,255,255) to the active dark palette background so PDF pages
 * blend seamlessly with the status bar, while mapping black ink (0,0,0) to dark foreground text.
 */
fun buildPdfNightInvertMatrixValues(
    bgR: Float,
    bgG: Float,
    bgB: Float,
    fgR: Float,
    fgG: Float,
    fgB: Float,
): FloatArray {
    val br = bgR.coerceIn(0f, 1f)
    val bg = bgG.coerceIn(0f, 1f)
    val bb = bgB.coerceIn(0f, 1f)
    val rawFr = fgR.coerceIn(0f, 1f)
    val rawFg = fgG.coerceIn(0f, 1f)
    val rawFb = fgB.coerceIn(0f, 1f)

    val bgLum = 0.2126f * br + 0.7152f * bg + 0.0722f * bb
    val fgLum = 0.2126f * rawFr + 0.7152f * rawFg + 0.0722f * rawFb
    val useFallbackFg = fgLum <= bgLum + 0.15f
    val fr = if (useFallbackFg) FALLBACK_DARK_FG_R else rawFr
    val fg = if (useFallbackFg) FALLBACK_DARK_FG_G else rawFg
    val fb = if (useFallbackFg) FALLBACK_DARK_FG_B else rawFb

    return floatArrayOf(
        br - fr, 0f, 0f, 0f, fr * 255f,
        0f, bg - fg, 0f, 0f, fg * 255f,
        0f, 0f, bb - fb, 0f, fb * 255f,
        0f, 0f, 0f, 1f, 0f,
    )
}

data class PdfSpread(
    val leftPage: Int,
    val rightPage: Int?,
)

fun buildPdfSpreads(pageCount: Int, twoPage: Boolean, keepCoverSolo: Boolean): List<PdfSpread> {
    if (pageCount <= 0) return emptyList()
    if (!twoPage) return List(pageCount) { PdfSpread(it, null) }
    val out = mutableListOf<PdfSpread>()
    var i = 0
    if (keepCoverSolo) {
        out.add(PdfSpread(0, null))
        i = 1
    }
    while (i < pageCount) {
        val right = if (i + 1 < pageCount) i + 1 else null
        out.add(PdfSpread(i, right))
        i += 2
    }
    return out
}

internal fun resolvePdfSpreadPageChange(spread: PdfSpread?, currentPage: Int): Int? {
    if (spread == null) return null
    return if (spread.leftPage != currentPage && spread.rightPage != currentPage) {
        spread.leftPage
    } else {
        null
    }
}

fun snapRenderWidthBucket(desiredWidthPx: Int): Int = when {
    desiredWidthPx <= 960 -> 960
    desiredWidthPx <= 1280 -> 1280
    desiredWidthPx <= 1600 -> 1600
    desiredWidthPx <= 1920 -> 1920
    desiredWidthPx <= 2400 -> 2400
    else -> 3072
}

data class PdfCropInsets(
    val top: Float = 0f,
    val bottom: Float = 0f,
    val left: Float = 0f,
    val right: Float = 0f,
) {
    val isEmpty: Boolean
        get() = top <= 0.001f && bottom <= 0.001f && left <= 0.001f && right <= 0.001f

    val visibleWidthFraction: Float
        get() = (1f - left - right).coerceAtLeast(MIN_VISIBLE_FRACTION)

    val visibleHeightFraction: Float
        get() = (1f - top - bottom).coerceAtLeast(MIN_VISIBLE_FRACTION)

    fun clamped(): PdfCropInsets {
        val t = top.coerceIn(0f, 0.85f)
        val b = bottom.coerceIn(0f, (1f - MIN_VISIBLE_FRACTION - t).coerceAtLeast(0f))
        val l = left.coerceIn(0f, 0.85f)
        val r = right.coerceIn(0f, (1f - MIN_VISIBLE_FRACTION - l).coerceAtLeast(0f))
        return PdfCropInsets(top = t, bottom = b, left = l, right = r)
    }

    companion object {
        const val MIN_VISIBLE_FRACTION = 0.15f
        val Zero = PdfCropInsets()
    }
}

object PdfCropStore {
    private const val PREFS_NAME = "pdf_crop_prefs"

    private fun key(bookId: String, isScrolled: Boolean): String =
        "pdf_crop_v1_${if (isScrolled) "scrolled" else "paginated"}_$bookId"

    fun load(context: android.content.Context, bookId: String, isScrolled: Boolean): PdfCropInsets {
        if (bookId.isBlank()) return PdfCropInsets.Zero
        val prefs = context.getSharedPreferences(PREFS_NAME, android.content.Context.MODE_PRIVATE)
        val raw = prefs.getString(key(bookId, isScrolled), null) ?: return PdfCropInsets.Zero
        val parts = raw.split(",")
        if (parts.size != 4) return PdfCropInsets.Zero
        val t = parts[0].toFloatOrNull() ?: return PdfCropInsets.Zero
        val b = parts[1].toFloatOrNull() ?: return PdfCropInsets.Zero
        val l = parts[2].toFloatOrNull() ?: return PdfCropInsets.Zero
        val r = parts[3].toFloatOrNull() ?: return PdfCropInsets.Zero
        return PdfCropInsets(top = t, bottom = b, left = l, right = r).clamped()
    }

    fun save(context: android.content.Context, bookId: String, isScrolled: Boolean, crop: PdfCropInsets) {
        if (bookId.isBlank()) return
        val prefs = context.getSharedPreferences(PREFS_NAME, android.content.Context.MODE_PRIVATE)
        val normalized = crop.clamped()
        val k = key(bookId, isScrolled)
        if (normalized.isEmpty) {
            prefs.edit().remove(k).apply()
        } else {
            val serialized = "${normalized.top},${normalized.bottom},${normalized.left},${normalized.right}"
            prefs.edit().putString(k, serialized).apply()
        }
    }
}

data class PdfNormRect(
    val left: Float,
    val top: Float,
    val right: Float,
    val bottom: Float,
)

data class PdfActiveSelection(
    val pageIndex: Int,
    val startChar: Int,
    val endChar: Int,
    val text: String,
    val rects: List<PdfNormRect>,
    val anchorNormX: Float,
    val topNormY: Float,
    val bottomNormY: Float,
) {
    fun toSelectionPayload(): SelectionPayload = SelectionPayload(
        quote = text,
        startChar = startChar,
        endChar = endChar,
        readSnippet = text,
        sectionIndex = pageIndex,
    )
}

data class PdfRenderedHighlight(
    val noteId: String,
    val color: String,
    val style: String,
    val rects: List<PdfNormRect>,
)

internal fun parseNoteCharRange(locator: String): Pair<Int, Int>? {
    if (!locator.startsWith("range:")) return null
    val parts = locator.removePrefix("range:").split(':')
    val s = parts.getOrNull(0)?.toIntOrNull() ?: return null
    val e = parts.getOrNull(1)?.toIntOrNull() ?: return null
    if (s < 0 || e <= s) return null
    return s to e
}

internal fun mapCroppedViewPointToPdfNorm(
    viewX: Float,
    viewY: Float,
    viewW: Float,
    viewH: Float,
    crop: PdfCropInsets,
): Pair<Float, Float> {
    val c = crop.clamped()
    val vx = (viewX / viewW.coerceAtLeast(1f)).coerceIn(0f, 1f)
    val vy = (viewY / viewH.coerceAtLeast(1f)).coerceIn(0f, 1f)
    val visW = c.visibleWidthFraction.coerceAtLeast(PdfCropInsets.MIN_VISIBLE_FRACTION)
    val visH = c.visibleHeightFraction.coerceAtLeast(PdfCropInsets.MIN_VISIBLE_FRACTION)
    val nx = (c.left + vx * visW).coerceIn(0f, 1f)
    val ny = (c.top + vy * visH).coerceIn(0f, 1f)
    return nx to ny
}

internal fun mapPdfRectToCroppedView(rect: PdfNormRect, crop: PdfCropInsets): PdfNormRect? {
    val c = crop.clamped()
    val visW = c.visibleWidthFraction.coerceAtLeast(PdfCropInsets.MIN_VISIBLE_FRACTION)
    val visH = c.visibleHeightFraction.coerceAtLeast(PdfCropInsets.MIN_VISIBLE_FRACTION)
    val nl = ((rect.left - c.left) / visW).coerceIn(0f, 1f)
    val nt = ((rect.top - c.top) / visH).coerceIn(0f, 1f)
    val nr = ((rect.right - c.left) / visW).coerceIn(0f, 1f)
    val nb = ((rect.bottom - c.top) / visH).coerceIn(0f, 1f)
    if (nr <= nl || nb <= nt) return null
    return PdfNormRect(left = nl, top = nt, right = nr, bottom = nb)
}

internal fun computePdfSelectionViewportAnchor(
    rects: List<PdfNormRect>,
    crop: PdfCropInsets,
    pageLeft: Float,
    pageTop: Float,
    pageW: Float,
    pageH: Float,
    viewportLeft: Float,
    viewportTop: Float,
    viewportW: Float,
    viewportH: Float,
): Triple<Float, Float, Float> {
    val mapped = rects.mapNotNull { mapPdfRectToCroppedView(it, crop) }
    val first = mapped.firstOrNull() ?: return Triple(0.5f, 0.4f, 0.5f)
    var minL = first.left
    var minT = first.top
    var maxR = first.right
    var maxB = first.bottom
    for (i in 1 until mapped.size) {
        val r = mapped[i]
        minL = minOf(minL, r.left)
        minT = minOf(minT, r.top)
        maxR = maxOf(maxR, r.right)
        maxB = maxOf(maxB, r.bottom)
    }
    val vw = viewportW.coerceAtLeast(1f)
    val vh = viewportH.coerceAtLeast(1f)
    val pw = pageW.coerceAtLeast(1f)
    val ph = pageH.coerceAtLeast(1f)
    val midX = pageLeft + ((minL + maxR) * 0.5f) * pw - viewportLeft
    val topPx = pageTop + minT * ph - viewportTop
    val botPx = pageTop + maxB * ph - viewportTop
    return Triple(
        (midX / vw).coerceIn(0f, 1f),
        (topPx / vh).coerceIn(0f, 1f),
        (botPx / vh).coerceIn(0f, 1f),
    )
}

internal fun pdfHighlightHitTest(
    pointXInPage: Float,
    pointYInPage: Float,
    pageW: Float,
    pageH: Float,
    crop: PdfCropInsets,
    highlights: List<PdfRenderedHighlight>,
    verticalPadNorm: Float = 0.008f,
): String? {
    val vx = pointXInPage / pageW.coerceAtLeast(1f)
    val vy = pointYInPage / pageH.coerceAtLeast(1f)
    if (vx !in -0.01f..1.01f || vy !in -0.01f..1.01f) return null
    val hPad = 0.008f
    for (hl in highlights.asReversed()) {
        for (r in hl.rects) {
            val mapped = mapPdfRectToCroppedView(r, crop) ?: continue
            if (vx in (mapped.left - hPad)..(mapped.right + hPad) &&
                vy in (mapped.top - verticalPadNorm)..(mapped.bottom + verticalPadNorm)
            ) {
                return hl.noteId
            }
        }
    }
    return null
}

private class PdfSelectionCoalescer(private val scope: CoroutineScope) {
    var generation: Int = 0
        private set
    private var inFlightJob: Job? = null
    private var pendingWork: (suspend (Int) -> Unit)? = null

    fun reset() {
        generation++
        pendingWork = null
        inFlightJob?.cancel()
        inFlightJob = null
    }

    fun submit(work: suspend (Int) -> Unit) {
        val gen = generation
        if (inFlightJob?.isActive == true) {
            pendingWork = work
            return
        }
        inFlightJob = scope.launch {
            var next: (suspend (Int) -> Unit)? = work
            while (next != null && gen == generation) {
                next(gen)
                next = pendingWork
                pendingWork = null
            }
            if (gen == generation) {
                inFlightJob = null
            }
        }
    }
}

private fun pdfHighlightComposeColor(id: String): Color =
    HIGHLIGHT_COLORS.firstOrNull { it.first == id }?.second ?: Color(0xFFFFD54F)

@Composable
fun PdfReaderView(
    modifier: Modifier = Modifier,
    bookId: String,
    pageCount: Int,
    currentPage: Int,
    animatePageTurn: Boolean = true,
    isTwoPageSpread: Boolean,
    keepCoverSolo: Boolean,
    fitWidth: Boolean,
    isDarkInvert: Boolean,
    darkBgColor: Color = Color(0xFF1D1F21),
    darkFgColor: Color = Color(0xFFD4D7DC),
    highlightQuery: String?,
    cropInsets: PdfCropInsets = PdfCropInsets.Zero,
    notes: List<BookNoteDto> = emptyList(),
    /// Current vocabulary lexicon JSON; changing it invalidates cached page marks.
    vocabLexiconJson: String = "",
    activeSelection: PdfActiveSelection? = null,
    onSelectionChanged: (PdfActiveSelection?) -> Unit = {},
    onSelectionMenuRequested: (Float, Float, Float) -> Unit = { _, _, _ -> },
    onSelectionMenuDismissed: () -> Unit = {},
    onHighlightTap: (String) -> Unit = {},
    /// Fired when a vocabulary underline is tapped.
    onVocabTap: (String) -> Unit = {},
    onPageSelected: (Int) -> Unit,
    onPrevPage: () -> Unit = {},
    onNextPage: () -> Unit = {},
    onTap: (Float, Float) -> Unit,
) {
    val bitmapCache = remember(bookId) {
        val maxKb = (Runtime.getRuntime().maxMemory() / 1024L / 5L)
            .toInt()
            .coerceIn(32 * 1024, 128 * 1024)
        object : LruCache<String, Bitmap>(maxKb) {
            override fun sizeOf(key: String, value: Bitmap): Int =
                (value.allocationByteCount / 1024).coerceAtLeast(1)
        }
    }
    DisposableEffect(bookId) {
        onDispose {
            bitmapCache.evictAll()
        }
    }

    var scale by remember(bookId) { mutableFloatStateOf(1f) }
    var offset by remember(bookId) { mutableStateOf(Offset.Zero) }
    var isSelecting by remember(bookId) { mutableStateOf(false) }
    var lastSelectionGestureEndMs by remember(bookId) { mutableLongStateOf(0L) }
    var viewportBounds by remember { mutableStateOf(Rect.Zero) }
    val pageBoundsMap = remember(bookId) { mutableStateMapOf<Int, Rect>() }
    val pageHighlightsMap = remember(bookId) { mutableStateMapOf<Int, List<PdfRenderedHighlight>>() }
    // Per-page vocabulary marks keyed by pageIndex -> (lexiconJson, marks).
    // Keeping the lexicon tag with each entry lets adjacent offscreen pages in
    // HorizontalPager load their own marks before sliding into view, and keeps
    // existing marks visible until refreshed ones arrive.
    val vocabMarksCache = remember(bookId) {
        mutableStateMapOf<Int, Pair<String, List<PdfVocabMarkDto>>>()
    }
    val latestCurrentPage by rememberUpdatedState(currentPage)
    val latestActiveSelection by rememberUpdatedState(activeSelection)
    val latestIsSelecting by rememberUpdatedState(isSelecting)
    val latestOnSelectionChanged by rememberUpdatedState(onSelectionChanged)
    val latestOnSelectionMenuRequested by rememberUpdatedState(onSelectionMenuRequested)
    val latestOnHighlightTap by rememberUpdatedState(onHighlightTap)
    val latestOnVocabTap by rememberUpdatedState(onVocabTap)
    val latestCrop by rememberUpdatedState(cropInsets)

    val colorFilter = remember(isDarkInvert, darkBgColor, darkFgColor) {
        if (isDarkInvert) {
            ColorFilter.colorMatrix(
                ColorMatrix(
                    buildPdfNightInvertMatrixValues(
                        bgR = darkBgColor.red,
                        bgG = darkBgColor.green,
                        bgB = darkBgColor.blue,
                        fgR = darkFgColor.red,
                        fgG = darkFgColor.green,
                        fgB = darkFgColor.blue,
                    ),
                ),
            )
        } else {
            null
        }
    }
    val containerBg = darkBgColor

    BoxWithConstraints(
        modifier = modifier
            .fillMaxSize()
            .background(containerBg)
            .clipToBounds()
            .onGloballyPositioned { coords ->
                viewportBounds = coords.boundsInRoot()
            },
    ) {
        val density = LocalDensity.current
        val viewportWidthPx = with(density) { maxWidth.roundToPx() }.coerceAtLeast(360)
        val perPageWidthPx = if (isTwoPageSpread) viewportWidthPx / 2 else viewportWidthPx
        val cropBoost = 1f / cropInsets.visibleWidthFraction.coerceAtLeast(0.35f)
        val baseRenderBucketPx = snapRenderWidthBucket((perPageWidthPx * cropBoost).roundToInt())
        val activeRenderBucketPx = snapRenderWidthBucket((perPageWidthPx * maxOf(scale, 1.0f) * cropBoost).roundToInt())

        if (true) {
            val spreads = remember(pageCount, isTwoPageSpread, keepCoverSolo) {
                buildPdfSpreads(pageCount, isTwoPageSpread, keepCoverSolo)
            }
            val spreadCount = spreads.size.coerceAtLeast(1)
            val spreadIndex = remember(spreads, currentPage) {
                spreads.indexOfFirst { it.leftPage == currentPage || it.rightPage == currentPage }
                    .coerceIn(0, spreadCount - 1)
            }
            val pagerState = rememberPagerState(initialPage = spreadIndex, pageCount = { spreadCount })

            LaunchedEffect(spreadIndex) {
                scale = 1f
                offset = Offset.Zero
                isSelecting = false
                if (latestActiveSelection != null) {
                    latestOnSelectionChanged(null)
                }
                val clamped = spreadIndex.coerceIn(0, spreadCount - 1)
                if (pagerState.targetPage != clamped && pagerState.currentPage != clamped) {
                    if (animatePageTurn && abs(clamped - pagerState.currentPage) == 1) {
                        pagerState.animateScrollToPage(
                            clamped,
                            animationSpec = tween(durationMillis = 220, easing = FastOutSlowInEasing),
                        )
                    } else {
                        pagerState.scrollToPage(clamped)
                    }
                }
            }

            LaunchedEffect(pagerState, spreads) {
                snapshotFlow { pagerState.settledPage to pagerState.isScrollInProgress }
                    .distinctUntilChanged()
                    .collect { (settled, scrolling) ->
                        if (!scrolling) {
                            val page = resolvePdfSpreadPageChange(
                                spread = spreads.getOrNull(settled),
                                currentPage = latestCurrentPage,
                            )
                            if (page != null) {
                                onPageSelected(page)
                            }
                        }
                    }
            }

            LaunchedEffect(spreadIndex, baseRenderBucketPx, spreads, vocabLexiconJson) {
                val active = spreads.getOrNull(spreadIndex) ?: return@LaunchedEffect
                val nextPage = (active.rightPage ?: active.leftPage) + 1
                val prevPage = active.leftPage - 1
                listOf(nextPage, prevPage).filter { it in 0 until pageCount }.forEach { prefetchIdx ->
                    launch(Dispatchers.IO) {
                        loadOrRenderPdfBitmap(bookId, prefetchIdx, baseRenderBucketPx, bitmapCache)
                    }
                }
                val markPages = listOfNotNull(
                    active.leftPage,
                    active.rightPage,
                    nextPage,
                    nextPage + 1,
                    prevPage,
                    prevPage - 1,
                ).distinct().filter { it in 0 until pageCount }
                for (pIdx in markPages) {
                    if (vocabMarksCache[pIdx]?.first == vocabLexiconJson) continue
                    launch {
                        val marks = withContext(Dispatchers.IO) {
                            runCatching {
                                ReaderCoreHolder.engine().vocabPdfMarks(bookId, pIdx.toUInt())
                            }.getOrDefault(emptyList())
                        }
                        vocabMarksCache[pIdx] = vocabLexiconJson to marks
                    }
                }
                if (vocabMarksCache.size > 96) {
                    val anchor = active.leftPage
                    vocabMarksCache.keys
                        .filter { abs(it - anchor) > 48 }
                        .forEach(vocabMarksCache::remove)
                }
            }

            HorizontalPager(
                state = pagerState,
                beyondViewportPageCount = 1,
                userScrollEnabled = animatePageTurn && scale <= 1.05f && activeSelection == null && !isSelecting,
                modifier = Modifier.fillMaxSize(),
            ) { pageIdx ->
                val pageSpread = spreads.getOrNull(pageIdx)
                LaunchedEffect(bookId, pageSpread, vocabLexiconJson) {
                    if (pageSpread == null) return@LaunchedEffect
                    val pages = listOfNotNull(pageSpread.leftPage, pageSpread.rightPage)
                    for (pIdx in pages) {
                        if (vocabMarksCache[pIdx]?.first == vocabLexiconJson) continue
                        val marks = withContext(Dispatchers.IO) {
                            runCatching {
                                ReaderCoreHolder.engine().vocabPdfMarks(bookId, pIdx.toUInt())
                            }.getOrDefault(emptyList())
                        }
                        vocabMarksCache[pIdx] = vocabLexiconJson to marks
                    }
                }
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .pointerInput(pageIdx, animatePageTurn) {
                            awaitEachGesture {
                                awaitFirstDown(requireUnconsumed = false)
                                var totalDx = 0f
                                var totalDy = 0f
                                var multiTouch = false
                                var zoomedPanSlopPassed = false
                                val touchSlop = viewConfiguration.touchSlop
                                do {
                                    val event = awaitPointerEvent()
                                    val pressedCount = event.changes.count { it.pressed }
                                    if (pressedCount >= 2) {
                                        multiTouch = true
                                        totalDx = 0f
                                        totalDy = 0f
                                        zoomedPanSlopPassed = false
                                        if (latestActiveSelection != null) {
                                            latestOnSelectionChanged(null)
                                        }
                                        val nextScale = (scale * event.calculateZoom()).coerceIn(1f, 4f)
                                        val pan = event.calculatePan()
                                        scale = nextScale
                                        if (nextScale <= 1.05f) {
                                            offset = Offset.Zero
                                        } else {
                                            val maxX = size.width * (nextScale - 1f) / 2f
                                            val maxY = size.height * (nextScale - 1f) / 2f
                                            offset = Offset(
                                                (offset.x + pan.x).coerceIn(-maxX, maxX),
                                                (offset.y + pan.y).coerceIn(-maxY, maxY),
                                            )
                                        }
                                        event.changes.forEach { it.consume() }
                                    } else if (scale > 1.05f && !latestIsSelecting && event.changes.none { it.isConsumed }) {
                                        val pan = event.calculatePan()
                                        totalDx += pan.x
                                        totalDy += pan.y
                                        if (!zoomedPanSlopPassed &&
                                            hypot(totalDx.toDouble(), totalDy.toDouble()) > touchSlop.toDouble()
                                        ) {
                                            zoomedPanSlopPassed = true
                                        }
                                        if (zoomedPanSlopPassed) {
                                            val maxX = size.width * (scale - 1f) / 2f
                                            val maxY = size.height * (scale - 1f) / 2f
                                            offset = Offset(
                                                (offset.x + pan.x).coerceIn(-maxX, maxX),
                                                (offset.y + pan.y).coerceIn(-maxY, maxY),
                                            )
                                            event.changes.forEach { it.consume() }
                                        }
                                    } else if (!animatePageTurn && pressedCount == 1 && !latestIsSelecting && event.changes.none { it.isConsumed }) {
                                        event.changes.firstOrNull { it.pressed }?.let { ch ->
                                            val delta = ch.positionChange()
                                            totalDx += delta.x
                                            totalDy += delta.y
                                        }
                                    }
                                } while (event.changes.any { it.pressed })

                                if (!animatePageTurn && !multiTouch && !latestIsSelecting && scale <= 1.05f &&
                                    abs(totalDx) > 48f && abs(totalDx) > abs(totalDy) * 1.3f
                                ) {
                                    if (totalDx < 0f) onNextPage() else onPrevPage()
                                }
                            }
                        }
                        .pointerInput(currentPage, pageCount, pageSpread) {
                            detectTapGestures(
                                onDoubleTap = {
                                    if (latestIsSelecting) return@detectTapGestures
                                    if (latestActiveSelection != null) {
                                        latestOnSelectionChanged(null)
                                    }
                                    scale = if (scale > 1.2f) 1f else 2f
                                    offset = Offset.Zero
                                },
                                onTap = { pos ->
                                    val now = SystemClock.uptimeMillis()
                                    if (latestIsSelecting || now - lastSelectionGestureEndMs < 180L) {
                                        return@detectTapGestures
                                    }
                                    val activeSel = latestActiveSelection
                                    if (activeSel != null) {
                                        val rootPt = Offset(viewportBounds.left + pos.x, viewportBounds.top + pos.y)
                                        val pRect = pageBoundsMap[activeSel.pageIndex]
                                        if (pRect != null && pRect.width > 1f && pRect.height > 1f) {
                                            val localX = rootPt.x - pRect.left
                                            val localY = rootPt.y - pRect.top
                                            val padPx = 14.dp.toPx()
                                            val hitSelection = activeSel.rects.any { rawRect ->
                                                val mapped = mapPdfRectToCroppedView(rawRect, latestCrop) ?: return@any false
                                                val left = mapped.left * pRect.width - padPx
                                                val top = mapped.top * pRect.height - padPx
                                                val right = mapped.right * pRect.width + padPx
                                                val bottom = mapped.bottom * pRect.height + padPx
                                                localX in left..right && localY in top..bottom
                                            }
                                            if (hitSelection) {
                                                latestOnSelectionMenuRequested(
                                                    activeSel.anchorNormX,
                                                    activeSel.topNormY,
                                                    activeSel.bottomNormY,
                                                )
                                                return@detectTapGestures
                                            }
                                        }
                                    }
                                    // Vocabulary words take priority over large
                                    // highlight blocks; they are smaller and more
                                    // specific. Tested on the page under the tap.
                                    run {
                                        val rootPt = Offset(viewportBounds.left + pos.x, viewportBounds.top + pos.y)
                                        val visiblePages = buildList {
                                            pageSpread?.let { add(it.leftPage); add(it.rightPage) }
                                            add(currentPage)
                                        }
                                        for (pIdx in visiblePages) {
                                            val pRect = pageBoundsMap[pIdx] ?: continue
                                            if (!pRect.contains(rootPt)) continue
                                            val localX = rootPt.x - pRect.left
                                            val localY = rootPt.y - pRect.top
                                            val pageMarks = vocabMarksCache[pIdx]?.second.orEmpty()
                                            val hit = pageMarks.firstOrNull { mark ->
                                                mark.rects.any { rawRect ->
                                                    val mapped = mapPdfRectToCroppedView(
                                                        PdfNormRect(rawRect.left, rawRect.top, rawRect.right, rawRect.bottom),
                                                        latestCrop,
                                                    ) ?: return@any false
                                                    val left = mapped.left * pRect.width
                                                    val top = mapped.top * pRect.height
                                                    // A few px of slack makes thin underlines tappable.
                                                    val bottom = mapped.bottom * pRect.height + 10.dp.toPx()
                                                    val right = mapped.right * pRect.width
                                                    localX in left..right && localY in top..bottom
                                                }
                                            }
                                            if (hit != null) {
                                                val payload = org.json.JSONObject().apply {
                                                    put("lemma", hit.lemma)
                                                    put("sectionIndex", pIdx)
                                                    put("startChar", hit.startChar.toInt())
                                                    put("endChar", hit.endChar.toInt())
                                                }.toString()
                                                latestOnVocabTap(payload)
                                                return@detectTapGestures
                                            }
                                        }
                                    }

                                    if (activeSel == null && pageSpread != null) {
                                        val rootPt = Offset(viewportBounds.left + pos.x, viewportBounds.top + pos.y)
                                        val visiblePages = listOfNotNull(pageSpread.leftPage, pageSpread.rightPage)
                                        for (pIdx in visiblePages) {
                                            val pRect = pageBoundsMap[pIdx] ?: continue
                                            if (pRect.contains(rootPt)) {
                                                val highlights = pageHighlightsMap[pIdx].orEmpty()
                                                val hitNoteId = pdfHighlightHitTest(
                                                    pointXInPage = rootPt.x - pRect.left,
                                                    pointYInPage = rootPt.y - pRect.top,
                                                    pageW = pRect.width,
                                                    pageH = pRect.height,
                                                    crop = latestCrop,
                                                    highlights = highlights,
                                                )
                                                if (hitNoteId != null) {
                                                    latestOnHighlightTap(hitNoteId)
                                                    return@detectTapGestures
                                                }
                                            }
                                        }
                                    }
                                    val nx = pos.x / size.width.coerceAtLeast(1).toFloat()
                                    val ny = pos.y / size.height.coerceAtLeast(1).toFloat()
                                    if (scale <= 1.05f) {
                                        onTap(nx, ny)
                                    } else {
                                        onTap(0.5f, ny)
                                    }
                                },
                            )
                        }
                        .clipToBounds()
                        .graphicsLayer(
                            scaleX = if (pageIdx == pagerState.currentPage) scale else 1f,
                            scaleY = if (pageIdx == pagerState.currentPage) scale else 1f,
                            translationX = if (pageIdx == pagerState.currentPage) offset.x else 0f,
                            translationY = if (pageIdx == pagerState.currentPage) offset.y else 0f,
                        ),
                    contentAlignment = Alignment.Center,
                ) {
                    if (pageSpread == null) {
                        Text(stringResource(R.string.reader_pdf_no_pages), style = MaterialTheme.typography.bodyMedium)
                    } else if (pageSpread.rightPage != null) {
                        val isActiveSpread = pageIdx == pagerState.currentPage
                        val activeZoom = if (isActiveSpread) scale else 1f
                        val activePan = if (isActiveSpread) offset else Offset.Zero
                        val activeBucketPx = if (isActiveSpread) activeRenderBucketPx else baseRenderBucketPx
                        Row(
                            modifier = Modifier.fillMaxSize(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            PdfSinglePageCanvas(
                                bookId = bookId,
                                pageIndex = pageSpread.leftPage,
                                renderWidthPx = activeBucketPx,
                                bitmapCache = bitmapCache,
                                fitWidth = fitWidth,
                                colorFilter = colorFilter,
                                highlightQuery = highlightQuery,
                                cropInsets = cropInsets,
                                notes = notes,
                                vocabMarks = vocabMarksCache[pageSpread.leftPage]?.second.orEmpty(),
                                activeSelection = activeSelection,
                                viewportBounds = viewportBounds,
                                isInteractive = isActiveSpread,
                                zoomScale = activeZoom,
                                panOffset = activePan,
                                onSelectionChanged = onSelectionChanged,
                                onSelectionMenuRequested = onSelectionMenuRequested,
                                onSelectionMenuDismissed = onSelectionMenuDismissed,
                                onSelectingStateChanged = { isSelecting = it },
                                onSelectionGestureFinished = { lastSelectionGestureEndMs = SystemClock.uptimeMillis() },
                                onPageBoundsChanged = { pIdx, b -> pageBoundsMap[pIdx] = b },
                                onHighlightsLoaded = { pIdx, h -> pageHighlightsMap[pIdx] = h },
                                modifier = Modifier
                                    .weight(1f)
                                    .fillMaxHeight(),
                            )
                            PdfSinglePageCanvas(
                                bookId = bookId,
                                pageIndex = pageSpread.rightPage,
                                renderWidthPx = activeBucketPx,
                                bitmapCache = bitmapCache,
                                fitWidth = fitWidth,
                                colorFilter = colorFilter,
                                highlightQuery = highlightQuery,
                                cropInsets = cropInsets,
                                notes = notes,
                                vocabMarks = vocabMarksCache[pageSpread.rightPage]?.second.orEmpty(),
                                activeSelection = activeSelection,
                                viewportBounds = viewportBounds,
                                isInteractive = isActiveSpread,
                                zoomScale = activeZoom,
                                panOffset = activePan,
                                onSelectionChanged = onSelectionChanged,
                                onSelectionMenuRequested = onSelectionMenuRequested,
                                onSelectionMenuDismissed = onSelectionMenuDismissed,
                                onSelectingStateChanged = { isSelecting = it },
                                onSelectionGestureFinished = { lastSelectionGestureEndMs = SystemClock.uptimeMillis() },
                                onPageBoundsChanged = { pIdx, b -> pageBoundsMap[pIdx] = b },
                                onHighlightsLoaded = { pIdx, h -> pageHighlightsMap[pIdx] = h },
                                modifier = Modifier
                                    .weight(1f)
                                    .fillMaxHeight(),
                            )
                        }
                    } else {
                        val isActiveSpread = pageIdx == pagerState.currentPage
                        val activeBucketPx = if (isActiveSpread) activeRenderBucketPx else baseRenderBucketPx
                        PdfSinglePageCanvas(
                            bookId = bookId,
                            pageIndex = pageSpread.leftPage,
                            renderWidthPx = activeBucketPx,
                            bitmapCache = bitmapCache,
                            fitWidth = fitWidth,
                            colorFilter = colorFilter,
                            highlightQuery = highlightQuery,
                            cropInsets = cropInsets,
                            notes = notes,
                            vocabMarks = vocabMarksCache[pageSpread.leftPage]?.second.orEmpty(),
                            activeSelection = activeSelection,
                            viewportBounds = viewportBounds,
                            isInteractive = isActiveSpread,
                            zoomScale = if (isActiveSpread) scale else 1f,
                            panOffset = if (isActiveSpread) offset else Offset.Zero,
                            onSelectionChanged = onSelectionChanged,
                            onSelectionMenuRequested = onSelectionMenuRequested,
                            onSelectionMenuDismissed = onSelectionMenuDismissed,
                            onSelectingStateChanged = { isSelecting = it },
                            onSelectionGestureFinished = { lastSelectionGestureEndMs = SystemClock.uptimeMillis() },
                            onPageBoundsChanged = { pIdx, b -> pageBoundsMap[pIdx] = b },
                            onHighlightsLoaded = { pIdx, h -> pageHighlightsMap[pIdx] = h },
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
            }
        }
        PdfViewportEdgeFadeOverlay(
            backdropColor = containerBg,
            showHorizontal = scale > 1.05f,
        )
    }
}

@Composable
private fun PdfViewportEdgeFadeOverlay(
    backdropColor: Color,
    showHorizontal: Boolean,
    modifier: Modifier = Modifier,
) {
    Canvas(modifier = modifier.fillMaxSize()) {
        if (size.width <= 0f || size.height <= 0f) return@Canvas
        val transparent = backdropColor.copy(alpha = 0f)
        val fadeV = 18.dp.toPx().coerceAtMost(size.height * 0.25f)
        if (fadeV > 0f) {
            drawRect(
                brush = Brush.verticalGradient(
                    colors = listOf(backdropColor, transparent),
                    startY = 0f,
                    endY = fadeV,
                ),
                topLeft = Offset.Zero,
                size = Size(size.width, fadeV),
            )
            val botStartY = size.height - fadeV
            drawRect(
                brush = Brush.verticalGradient(
                    colors = listOf(transparent, backdropColor),
                    startY = botStartY,
                    endY = size.height,
                ),
                topLeft = Offset(0f, botStartY),
                size = Size(size.width, fadeV),
            )
        }
        if (showHorizontal) {
            val fadeH = 14.dp.toPx().coerceAtMost(size.width * 0.25f)
            if (fadeH > 0f) {
                drawRect(
                    brush = Brush.horizontalGradient(
                        colors = listOf(backdropColor, transparent),
                        startX = 0f,
                        endX = fadeH,
                    ),
                    topLeft = Offset.Zero,
                    size = Size(fadeH, size.height),
                )
                val rightStartX = size.width - fadeH
                drawRect(
                    brush = Brush.horizontalGradient(
                        colors = listOf(transparent, backdropColor),
                        startX = rightStartX,
                        endX = size.width,
                    ),
                    topLeft = Offset(rightStartX, 0f),
                    size = Size(fadeH, size.height),
                )
            }
        }
    }
}

@Composable
private fun PdfSinglePageCanvas(
    bookId: String,
    pageIndex: Int,
    renderWidthPx: Int,
    bitmapCache: LruCache<String, Bitmap>,
    fitWidth: Boolean,
    colorFilter: ColorFilter?,
    highlightQuery: String?,
    cropInsets: PdfCropInsets = PdfCropInsets.Zero,
    notes: List<BookNoteDto> = emptyList(),
    /// Vocabulary underlines for this page (already resolved by the core).
    vocabMarks: List<PdfVocabMarkDto> = emptyList(),
    activeSelection: PdfActiveSelection? = null,
    viewportBounds: Rect = Rect.Zero,
    isInteractive: Boolean = true,
    zoomScale: Float = 1f,
    panOffset: Offset = Offset.Zero,
    onSelectionChanged: (PdfActiveSelection?) -> Unit = {},
    onSelectionMenuRequested: (Float, Float, Float) -> Unit = { _, _, _ -> },
    onSelectionMenuDismissed: () -> Unit = {},
    onSelectingStateChanged: (Boolean) -> Unit = {},
    onSelectionGestureFinished: () -> Unit = {},
    onPageBoundsChanged: (Int, Rect) -> Unit = { _, _ -> },
    onHighlightsLoaded: (Int, List<PdfRenderedHighlight>) -> Unit = { _, _ -> },
    modifier: Modifier = Modifier,
) {
    var bitmap by remember(bookId, pageIndex) {
        mutableStateOf(bitmapCache.get("$pageIndex@$renderWidthPx"))
    }
    LaunchedEffect(bookId, pageIndex, renderWidthPx) {
        val cached = bitmapCache.get("$pageIndex@$renderWidthPx")
        if (cached != null) {
            bitmap = cached
            return@LaunchedEffect
        }
        if (bitmap != null) {
            delay(120L)
        }
        val rendered = loadOrRenderPdfBitmap(bookId, pageIndex, renderWidthPx, bitmapCache)
        if (rendered != null) {
            bitmap = rendered
        }
    }
    val displayBitmap = remember(bitmap, cropInsets) {
        bitmap?.let { cropPdfBitmap(it, cropInsets) }
    }

    val searchSegments by produceState<List<PdfTextSegmentDto>>(initialValue = emptyList(), bookId, pageIndex, highlightQuery) {
        val q = highlightQuery?.trim().orEmpty()
        value = if (q.isEmpty()) {
            emptyList()
        } else {
            withContext(Dispatchers.IO) {
                runCatching {
                    ReaderCoreHolder.engine()
                        .extractPdfPageText(bookId, pageIndex.toUInt())
                        .segments
                        .filter { it.text.contains(q, ignoreCase = true) }
                }.getOrDefault(emptyList())
            }
        }
    }

    val pageNotes = remember(notes, pageIndex) {
        val targetSec = pageIndex.coerceAtLeast(0).toUInt()
        notes.filter { it.sectionIndex == targetSec && parseNoteCharRange(it.locator) != null }
    }
    val pageNotesKey = remember(pageNotes) {
        pageNotes.joinToString("|") { "${it.noteId}:${it.locator}:${it.color}:${it.style}" }
    }
    var renderedHighlights by remember(bookId, pageIndex) { mutableStateOf<List<PdfRenderedHighlight>>(emptyList()) }
    LaunchedEffect(bookId, pageIndex, pageNotesKey) {
        if (pageNotes.isEmpty()) {
            renderedHighlights = emptyList()
            onHighlightsLoaded(pageIndex, emptyList())
            return@LaunchedEffect
        }
        val ranges = pageNotes.mapNotNull { note ->
            parseNoteCharRange(note.locator)?.let { (s, e) ->
                PdfCharRangeDto(startChar = s.toUInt(), endChar = e.toUInt())
            }
        }
        val rectResults = withContext(Dispatchers.IO) {
            runCatching {
                ReaderCoreHolder.engine().pdfHighlightRects(bookId, pageIndex.toUInt(), ranges)
            }.getOrNull()
        } ?: return@LaunchedEffect
        val built = pageNotes.zip(rectResults).map { (note, res) ->
            PdfRenderedHighlight(
                noteId = note.noteId,
                color = note.color,
                style = note.style,
                rects = res.rects.map { PdfNormRect(it.left, it.top, it.right, it.bottom) },
            )
        }
        renderedHighlights = built
        onHighlightsLoaded(pageIndex, built)
    }

    val scope = rememberCoroutineScope()
    val coalescer = remember(bookId, pageIndex) { PdfSelectionCoalescer(scope) }
    val haptic = LocalHapticFeedback.current
    val density = LocalDensity.current
    var pageCoords by remember { mutableStateOf<LayoutCoordinates?>(null) }
    var pageBoundsInRoot by remember { mutableStateOf(Rect.Zero) }
    var pageSizePx by remember { mutableStateOf(IntSize.Zero) }
    var dragAnchorRange by remember(bookId, pageIndex) { mutableStateOf<Pair<Int, Int>?>(null) }

    val latestCrop by rememberUpdatedState(cropInsets)
    val latestViewportBounds by rememberUpdatedState(viewportBounds)
    val latestPageBounds by rememberUpdatedState(pageBoundsInRoot)
    val latestPageSize by rememberUpdatedState(pageSizePx)
    val latestOnSelectionChanged by rememberUpdatedState(onSelectionChanged)
    val latestOnSelectionMenuRequested by rememberUpdatedState(onSelectionMenuRequested)
    val latestOnSelectionMenuDismissed by rememberUpdatedState(onSelectionMenuDismissed)
    val pageSel = activeSelection?.takeIf { it.pageIndex == pageIndex }
    val latestPageSel by rememberUpdatedState(pageSel)

    LaunchedEffect(pageBoundsInRoot, viewportBounds, cropInsets, zoomScale, panOffset) {
        fun syncBoundsAndAnchor() {
            val freshBounds = pageCoords?.takeIf { it.isAttached }?.boundsInRoot() ?: pageBoundsInRoot
            if (freshBounds != pageBoundsInRoot && freshBounds.width > 1f) {
                pageBoundsInRoot = freshBounds
                onPageBoundsChanged(pageIndex, freshBounds)
            }
            val sel = latestPageSel ?: return
            if (freshBounds.width <= 1f || viewportBounds.width <= 1f) return
            val (ax, topY, botY) = computePdfSelectionViewportAnchor(
                rects = sel.rects,
                crop = latestCrop,
                pageLeft = freshBounds.left,
                pageTop = freshBounds.top,
                pageW = freshBounds.width,
                pageH = freshBounds.height,
                viewportLeft = viewportBounds.left,
                viewportTop = viewportBounds.top,
                viewportW = viewportBounds.width,
                viewportH = viewportBounds.height,
            )
            if (abs(ax - sel.anchorNormX) > 0.002f ||
                abs(topY - sel.topNormY) > 0.002f ||
                abs(botY - sel.bottomNormY) > 0.002f
            ) {
                latestOnSelectionChanged(
                    sel.copy(
                        anchorNormX = ax,
                        topNormY = topY,
                        bottomNormY = botY,
                    ),
                )
            }
        }
        syncBoundsAndAnchor()
        withFrameNanos { }
        syncBoundsAndAnchor()
    }

    fun publishSelectionDto(dto: PdfTextSelectionDto, sizePx: IntSize) {
        val rects = dto.rects.map { PdfNormRect(it.left, it.top, it.right, it.bottom) }
        if (rects.isEmpty()) return
        val pw = sizePx.width.coerceAtLeast(1).toFloat()
        val ph = sizePx.height.coerceAtLeast(1).toFloat()
        val pb = latestPageBounds
        val vb = latestViewportBounds
        val useRoot = pb.width > 1f && vb.width > 1f
        val (ax, topY, botY) = computePdfSelectionViewportAnchor(
            rects = rects,
            crop = latestCrop,
            pageLeft = if (useRoot) pb.left else 0f,
            pageTop = if (useRoot) pb.top else 0f,
            pageW = if (useRoot) pb.width else pw,
            pageH = if (useRoot) pb.height else ph,
            viewportLeft = if (useRoot) vb.left else 0f,
            viewportTop = if (useRoot) vb.top else 0f,
            viewportW = if (useRoot) vb.width else pw,
            viewportH = if (useRoot) vb.height else ph,
        )
        latestOnSelectionChanged(
            PdfActiveSelection(
                pageIndex = pageIndex,
                startChar = dto.startChar.toInt(),
                endChar = dto.endChar.toInt(),
                text = dto.text,
                rects = rects,
                anchorNormX = ax,
                topNormY = topY,
                bottomNormY = botY,
            ),
        )
    }

    suspend fun startWordSelection(pointInPage: Offset, sizePx: IntSize, gen: Int) {
        val (nx, ny) = mapCroppedViewPointToPdfNorm(
            viewX = pointInPage.x,
            viewY = pointInPage.y,
            viewW = sizePx.width.toFloat(),
            viewH = sizePx.height.toFloat(),
            crop = latestCrop,
        )
        val dto = withContext(Dispatchers.IO) {
            runCatching {
                ReaderCoreHolder.engine().pdfWordRangeAt(bookId, pageIndex.toUInt(), nx, ny)
            }.getOrNull()
        } ?: return
        if (gen != coalescer.generation) return
        dragAnchorRange = dto.startChar.toInt() to dto.endChar.toInt()
        publishSelectionDto(dto, sizePx)
    }

    suspend fun extendDragSelection(pointInPage: Offset, sizePx: IntSize, gen: Int) {
        val anchor = dragAnchorRange
        if (anchor == null) {
            startWordSelection(pointInPage, sizePx, gen)
            return
        }
        val (nx, ny) = mapCroppedViewPointToPdfNorm(
            viewX = pointInPage.x,
            viewY = pointInPage.y,
            viewW = sizePx.width.toFloat(),
            viewH = sizePx.height.toFloat(),
            crop = latestCrop,
        )
        val dto = withContext(Dispatchers.IO) {
            runCatching {
                ReaderCoreHolder.engine().pdfDragSelection(
                    bookId,
                    pageIndex.toUInt(),
                    anchor.first.toUInt(),
                    anchor.second.toUInt(),
                    nx,
                    ny,
                )
            }.getOrNull()
        } ?: return
        if (gen != coalescer.generation) return
        publishSelectionDto(dto, sizePx)
    }

    suspend fun updateHandleRange(
        pointInPage: Offset,
        sizePx: IntSize,
        fixedChar: Int,
        gen: Int,
    ) {
        val (nx, ny) = mapCroppedViewPointToPdfNorm(
            viewX = pointInPage.x,
            viewY = pointInPage.y,
            viewW = sizePx.width.toFloat(),
            viewH = sizePx.height.toFloat(),
            crop = latestCrop,
        )
        val fixed = fixedChar.coerceAtLeast(0).toUInt()
        val dto = withContext(Dispatchers.IO) {
            runCatching {
                ReaderCoreHolder.engine().pdfDragSelection(
                    bookId,
                    pageIndex.toUInt(),
                    fixed,
                    fixed,
                    nx,
                    ny,
                )
            }.getOrNull()
        } ?: return
        if (gen != coalescer.generation) return
        publishSelectionDto(dto, sizePx)
    }

    val aspect = displayBitmap?.let { if (it.height > 0) it.width.toFloat() / it.height.toFloat() else 0.7f } ?: 0.7f
    val selectionAccentColor = MaterialTheme.colorScheme.primary
    Box(
        modifier = modifier,
        contentAlignment = Alignment.Center,
    ) {
        val bmp = displayBitmap
        if (bmp == null) {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                CircularProgressIndicator()
                Text(
                    text = stringResource(R.string.reader_pdf_rendering_page_fmt, pageIndex + 1),
                    style = MaterialTheme.typography.labelSmall,
                )
            }
        } else {
            Box(
                modifier = Modifier
                    .aspectRatio(aspect)
                    .onGloballyPositioned { coords ->
                        pageCoords = coords
                        pageSizePx = coords.size
                        val b = coords.boundsInRoot()
                        pageBoundsInRoot = b
                        onPageBoundsChanged(pageIndex, b)
                    }
                    .pointerInput(bookId, pageIndex, cropInsets, isInteractive) {
                        if (!isInteractive) return@pointerInput
                        detectDragGesturesAfterLongPress(
                            onDragStart = { startOffset ->
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                onSelectingStateChanged(true)
                                dragAnchorRange = null
                                coalescer.reset()
                                val sz = latestPageSize
                                coalescer.submit { gen ->
                                    startWordSelection(startOffset, sz, gen)
                                }
                            },
                            onDrag = { change, _ ->
                                change.consume()
                                val pos = change.position
                                val sz = latestPageSize
                                coalescer.submit { gen ->
                                    extendDragSelection(pos, sz, gen)
                                }
                            },
                            onDragEnd = {
                                onSelectingStateChanged(false)
                                onSelectionGestureFinished()
                                dragAnchorRange = null
                            },
                            onDragCancel = {
                                onSelectingStateChanged(false)
                                onSelectionGestureFinished()
                                dragAnchorRange = null
                            },
                        )
                    },
            ) {
                Image(
                    bitmap = bmp.asImageBitmap(),
                    contentDescription = stringResource(R.string.reader_pdf_page_cd_fmt, pageIndex + 1),
                    contentScale = ContentScale.Fit,
                    filterQuality = FilterQuality.High,
                    colorFilter = colorFilter,
                    modifier = Modifier.fillMaxSize(),
                )

                val mappedActiveRects = remember(pageSel, cropInsets) {
                    pageSel?.rects?.mapNotNull { mapPdfRectToCroppedView(it, cropInsets) }.orEmpty()
                }
                if (renderedHighlights.isNotEmpty() ||
                    searchSegments.isNotEmpty() ||
                    mappedActiveRects.isNotEmpty() ||
                    vocabMarks.isNotEmpty()
                ) {
                    val cornerRadiusPx = with(density) { 2.dp.toPx() }
                    val underlineStrokePx = with(density) { 2.5.dp.toPx() }
                    Canvas(modifier = Modifier.fillMaxSize()) {
                        renderedHighlights.forEach { hl ->
                            val baseColor = pdfHighlightComposeColor(hl.color)
                            hl.rects.forEach { rawRect ->
                                val mapped = mapPdfRectToCroppedView(rawRect, cropInsets) ?: return@forEach
                                val left = mapped.left * size.width
                                val top = mapped.top * size.height
                                val w = (mapped.right - mapped.left) * size.width
                                val h = (mapped.bottom - mapped.top) * size.height
                                if (w > 0f && h > 0f) {
                                    if (hl.style == "underline") {
                                        drawRect(
                                            color = baseColor.copy(alpha = 0.08f),
                                            topLeft = Offset(left, top),
                                            size = Size(w, h),
                                        )
                                        val lineY = (top + h - underlineStrokePx * 0.5f).coerceAtLeast(top)
                                        drawLine(
                                            color = baseColor.copy(alpha = 0.88f),
                                            start = Offset(left, lineY),
                                            end = Offset(left + w, lineY),
                                            strokeWidth = underlineStrokePx,
                                        )
                                    } else {
                                        drawRoundRect(
                                            color = baseColor.copy(alpha = if (colorFilter != null) 0.36f else 0.30f),
                                            topLeft = Offset(left, top),
                                            size = Size(w, h),
                                            cornerRadius = CornerRadius(cornerRadiusPx, cornerRadiusPx),
                                        )
                                    }
                                }
                            }
                        }

                        // Same three tints the reflow renderer uses, brightened
                        // for dark pages so the line stays legible.
                        // A colour filter inverts the page image, so the marks
                        // need the brighter tint in that mode.
                        val onDarkPage = colorFilter != null
                        val vocabBase = if (onDarkPage) Color(0xFFF87171) else Color(0xFFDC2626)
                        val barHeight = 2.4.dp.toPx()
                        val barGap = 2.6.dp.toPx()
                        val maxBarWidth = 8.dp.toPx()
                        val minBarWidth = 2.dp.toPx()
                        val barCorner = CornerRadius(barHeight / 2f, barHeight / 2f)
                        vocabMarks.forEach { mark ->
                            val barCount = mark.depth.toInt().coerceIn(1, 3)
                            val color = if (barCount >= 3) {
                                vocabBase
                            } else {
                                vocabBase.copy(alpha = if (onDarkPage) 0.92f else 0.88f)
                            }
                            mark.rects.forEach { rect ->
                                val mapped = mapPdfRectToCroppedView(
                                    PdfNormRect(rect.left, rect.top, rect.right, rect.bottom),
                                    cropInsets,
                                ) ?: return@forEach
                                val left = mapped.left * size.width
                                val top = mapped.top * size.height
                                val w = (mapped.right - mapped.left) * size.width
                                val h = (mapped.bottom - mapped.top) * size.height
                                if (w > 0f && h > 0f) {
                                    val available = (w - (barCount - 1) * barGap).coerceAtLeast(barCount * minBarWidth)
                                    val barW = minOf(maxBarWidth, available / barCount)
                                    val totalSpan = barCount * barW + (barCount - 1) * barGap
                                    val startX = left + (w - totalSpan) / 2f
                                    val barY = (top + h + 0.5.dp.toPx()).coerceAtMost(size.height - barHeight)
                                    for (i in 0 until barCount) {
                                        val bx = startX + i * (barW + barGap)
                                        drawRoundRect(
                                            color = color,
                                            topLeft = Offset(bx, barY),
                                            size = Size(barW, barHeight),
                                            cornerRadius = barCorner,
                                        )
                                    }
                                }
                            }
                        }

                        searchSegments.forEach { seg ->
                            val mapped = mapPdfRectToCroppedView(
                                PdfNormRect(seg.left, seg.top, seg.right, seg.bottom),
                                cropInsets,
                            ) ?: return@forEach
                            val left = mapped.left * size.width
                            val top = mapped.top * size.height
                            val w = (mapped.right - mapped.left) * size.width
                            val h = (mapped.bottom - mapped.top) * size.height
                            if (w > 0f && h > 0f) {
                                drawRect(
                                    color = if (colorFilter != null) Color(0x4DFFFFFF) else Color(0x331F1F1F),
                                    topLeft = Offset(left, top),
                                    size = Size(w, h),
                                )
                            }
                        }

                        mappedActiveRects.forEach { r ->
                            val left = r.left * size.width
                            val top = r.top * size.height
                            val w = (r.right - r.left) * size.width
                            val h = (r.bottom - r.top) * size.height
                            if (w > 0f && h > 0f) {
                                drawRect(
                                    color = selectionAccentColor.copy(alpha = 0.28f),
                                    topLeft = Offset(left, top),
                                    size = Size(w, h),
                                )
                            }
                        }
                    }
                }

                if (isInteractive && mappedActiveRects.isNotEmpty() && pageSizePx.width > 0 && pageSizePx.height > 0) {
                    val first = mappedActiveRects.first()
                    val last = mappedActiveRects.last()
                    val pw = pageSizePx.width.toFloat()
                    val ph = pageSizePx.height.toFloat()
                    val touchHalfWPx = with(density) { 20.dp.toPx() }
                    val knobSizePx = with(density) { 12.dp.toPx() }
                    val padPx = with(density) { 8.dp.toPx() }

                    val startX = first.left * pw
                    val startTopY = first.top * ph
                    val startLineHPx = ((first.bottom - first.top) * ph).coerceAtLeast(with(density) { 12.dp.toPx() })
                    val startLineHDp = with(density) { startLineHPx.toDp() }
                    val startBoxX = startX - touchHalfWPx
                    val startBoxY = startTopY - knobSizePx - padPx
                    val latestStartBoxX by rememberUpdatedState(startBoxX)
                    val latestStartBoxY by rememberUpdatedState(startBoxY)
                    val latestStartLineHPx by rememberUpdatedState(startLineHPx)

                    Box(
                        modifier = Modifier
                            .align(Alignment.TopStart)
                            .offset { IntOffset(startBoxX.roundToInt(), startBoxY.roundToInt()) }
                            .width(40.dp)
                            .height(startLineHDp + 24.dp)
                            .pointerInput(bookId, pageIndex, cropInsets) {
                                var fixedEnd: Int? = null
                                var dragYOffset = 0f
                                detectDragGestures(
                                    onDragStart = { startOffset ->
                                        latestOnSelectionMenuDismissed()
                                        coalescer.reset()
                                        onSelectingStateChanged(true)
                                        fixedEnd = latestPageSel?.endChar
                                        val lineCenterInBox = padPx + knobSizePx + latestStartLineHPx * 0.5f
                                        dragYOffset = (lineCenterInBox - startOffset.y)
                                            .coerceIn(-knobSizePx * 1.5f, knobSizePx * 1.5f)
                                    },
                                    onDrag = { change, _ ->
                                        change.consume()
                                        val endChar = fixedEnd ?: return@detectDragGestures
                                        val posSnapshot = Offset(
                                            latestStartBoxX + change.position.x,
                                            latestStartBoxY + change.position.y + dragYOffset,
                                        )
                                        val sz = latestPageSize
                                        coalescer.submit { gen ->
                                            updateHandleRange(
                                                pointInPage = posSnapshot,
                                                sizePx = sz,
                                                fixedChar = endChar,
                                                gen = gen,
                                            )
                                        }
                                    },
                                    onDragEnd = {
                                        fixedEnd = null
                                        dragYOffset = 0f
                                        onSelectingStateChanged(false)
                                        onSelectionGestureFinished()
                                        latestPageSel?.let { sel ->
                                            latestOnSelectionMenuRequested(sel.anchorNormX, sel.topNormY, sel.bottomNormY)
                                        }
                                    },
                                    onDragCancel = {
                                        fixedEnd = null
                                        dragYOffset = 0f
                                        onSelectingStateChanged(false)
                                        onSelectionGestureFinished()
                                    },
                                )
                            },
                        contentAlignment = Alignment.TopCenter,
                    ) {
                        Column(
                            modifier = Modifier.padding(top = 8.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(12.dp)
                                    .background(selectionAccentColor, CircleShape),
                            )
                            Box(
                                modifier = Modifier
                                    .width(2.dp)
                                    .height(startLineHDp)
                                    .background(selectionAccentColor),
                            )
                        }
                    }

                    val endX = last.right * pw
                    val endTopY = last.top * ph
                    val endLineHPx = ((last.bottom - last.top) * ph).coerceAtLeast(with(density) { 12.dp.toPx() })
                    val endLineHDp = with(density) { endLineHPx.toDp() }
                    val endBoxX = endX - touchHalfWPx
                    val endBoxY = endTopY - padPx
                    val latestEndBoxX by rememberUpdatedState(endBoxX)
                    val latestEndBoxY by rememberUpdatedState(endBoxY)
                    val latestEndLineHPx by rememberUpdatedState(endLineHPx)

                    Box(
                        modifier = Modifier
                            .align(Alignment.TopStart)
                            .offset { IntOffset(endBoxX.roundToInt(), endBoxY.roundToInt()) }
                            .width(40.dp)
                            .height(endLineHDp + 24.dp)
                            .pointerInput(bookId, pageIndex, cropInsets) {
                                var fixedStart: Int? = null
                                var dragYOffset = 0f
                                detectDragGestures(
                                    onDragStart = { startOffset ->
                                        latestOnSelectionMenuDismissed()
                                        coalescer.reset()
                                        onSelectingStateChanged(true)
                                        fixedStart = latestPageSel?.startChar
                                        val lineCenterInBox = padPx + latestEndLineHPx * 0.5f
                                        dragYOffset = (lineCenterInBox - startOffset.y)
                                            .coerceIn(-knobSizePx * 1.5f, knobSizePx * 1.5f)
                                    },
                                    onDrag = { change, _ ->
                                        change.consume()
                                        val startChar = fixedStart ?: return@detectDragGestures
                                        val posSnapshot = Offset(
                                            latestEndBoxX + change.position.x,
                                            latestEndBoxY + change.position.y + dragYOffset,
                                        )
                                        val sz = latestPageSize
                                        coalescer.submit { gen ->
                                            updateHandleRange(
                                                pointInPage = posSnapshot,
                                                sizePx = sz,
                                                fixedChar = startChar,
                                                gen = gen,
                                            )
                                        }
                                    },
                                    onDragEnd = {
                                        fixedStart = null
                                        dragYOffset = 0f
                                        onSelectingStateChanged(false)
                                        onSelectionGestureFinished()
                                        latestPageSel?.let { sel ->
                                            latestOnSelectionMenuRequested(sel.anchorNormX, sel.topNormY, sel.bottomNormY)
                                        }
                                    },
                                    onDragCancel = {
                                        fixedStart = null
                                        dragYOffset = 0f
                                        onSelectingStateChanged(false)
                                        onSelectionGestureFinished()
                                    },
                                )
                            },
                        contentAlignment = Alignment.TopCenter,
                    ) {
                        Column(
                            modifier = Modifier.padding(top = 8.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                        ) {
                            Box(
                                modifier = Modifier
                                    .width(2.dp)
                                    .height(endLineHDp)
                                    .background(selectionAccentColor),
                            )
                            Box(
                                modifier = Modifier
                                    .size(12.dp)
                                    .background(selectionAccentColor, CircleShape),
                            )
                        }
                    }
                }
            }
        }
    }
}

private fun cropPdfBitmap(source: Bitmap, crop: PdfCropInsets): Bitmap {
    val c = crop.clamped()
    if (c.isEmpty || source.width <= 16 || source.height <= 16) return source
    val x = (c.left * source.width).roundToInt().coerceIn(0, source.width - 1)
    val y = (c.top * source.height).roundToInt().coerceIn(0, source.height - 1)
    val cw = (c.visibleWidthFraction * source.width).roundToInt().coerceIn(1, source.width - x)
    val ch = (c.visibleHeightFraction * source.height).roundToInt().coerceIn(1, source.height - y)
    return Bitmap.createBitmap(source, x, y, cw, ch)
}

private enum class AndroidCropHandle {
    Top, Bottom, Left, Right,
    TopLeft, TopRight, BottomLeft, BottomRight,
}

@Composable
fun PdfCropEditorDialog(
    bookId: String,
    pageIndex: Int,
    isDarkInvert: Boolean,
    darkBgColor: Color,
    darkFgColor: Color,
    initialCrop: PdfCropInsets,
    onApply: (PdfCropInsets) -> Unit,
    onDismiss: () -> Unit,
) {
    var draftCrop by remember(initialCrop) { mutableStateOf(initialCrop.clamped()) }
    val previewCache = remember(bookId) { object : LruCache<String, Bitmap>(2) {} }
    val previewBitmap by produceState<Bitmap?>(initialValue = null, bookId, pageIndex) {
        value = loadOrRenderPdfBitmap(bookId, pageIndex, 1080, previewCache)
    }
    val colorFilter = remember(isDarkInvert, darkBgColor, darkFgColor) {
        if (isDarkInvert) {
            ColorFilter.colorMatrix(
                ColorMatrix(
                    buildPdfNightInvertMatrixValues(
                        bgR = darkBgColor.red,
                        bgG = darkBgColor.green,
                        bgB = darkBgColor.blue,
                        fgR = darkFgColor.red,
                        fgG = darkFgColor.green,
                        fgB = darkFgColor.blue,
                    ),
                ),
            )
        } else {
            null
        }
    }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Surface(
            modifier = Modifier
                .fillMaxWidth(0.94f)
                .fillMaxHeight(0.86f),
            shape = RoundedCornerShape(16.dp),
            tonalElevation = 6.dp,
        ) {
            Column(modifier = Modifier.fillMaxSize()) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 12.dp),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = stringResource(R.string.reader_pdf_crop_title),
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            text = stringResource(R.string.reader_pdf_crop_mode_paginated),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    TextButton(
                        onClick = { draftCrop = PdfCropInsets.Zero },
                        enabled = !draftCrop.isEmpty,
                    ) {
                        Text(stringResource(R.string.reader_pdf_crop_reset))
                    }
                }

                HorizontalDivider()

                BoxWithConstraints(
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth()
                        .background(darkBgColor.copy(alpha = 0.35f))
                        .padding(16.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    val density = LocalDensity.current
                    val maxW = with(density) { maxWidth.toPx() }.coerceAtLeast(120f)
                    val maxH = with(density) { maxHeight.toPx() }.coerceAtLeast(120f)
                    val imgAspect = previewBitmap?.let {
                        if (it.height > 0) it.width.toFloat() / it.height.toFloat() else 0.72f
                    } ?: 0.72f
                    val fitW = minOf(maxW, maxH * imgAspect)
                    val fitH = fitW / imgAspect.coerceAtLeast(0.1f)
                    val fitWdp = with(density) { fitW.toDp() }
                    val fitHdp = with(density) { fitH.toDp() }

                    Box(
                        modifier = Modifier
                            .width(fitWdp)
                            .height(fitHdp),
                        contentAlignment = Alignment.Center,
                    ) {
                        val bmp = previewBitmap
                        if (bmp != null) {
                            Image(
                                bitmap = bmp.asImageBitmap(),
                                contentDescription = null,
                                contentScale = ContentScale.Fit,
                                filterQuality = FilterQuality.High,
                                colorFilter = colorFilter,
                                modifier = Modifier.fillMaxSize(),
                            )
                        } else {
                            CircularProgressIndicator()
                        }

                        val leftPx = draftCrop.left * fitW
                        val rightPx = (1f - draftCrop.right) * fitW
                        val topPx = draftCrop.top * fitH
                        val bottomPx = (1f - draftCrop.bottom) * fitH
                        val cropWPx = (rightPx - leftPx).coerceAtLeast(1f)
                        val cropHPx = (bottomPx - topPx).coerceAtLeast(1f)
                        val accentColor = MaterialTheme.colorScheme.primary

                        Canvas(modifier = Modifier.fillMaxSize()) {
                            val dim = Color.Black.copy(alpha = 0.48f)
                            if (topPx > 0f) drawRect(dim, Offset.Zero, Size(fitW, topPx))
                            if (fitH - bottomPx > 0f) drawRect(dim, Offset(0f, bottomPx), Size(fitW, fitH - bottomPx))
                            if (leftPx > 0f) drawRect(dim, Offset(0f, topPx), Size(leftPx, cropHPx))
                            if (fitW - rightPx > 0f) drawRect(dim, Offset(rightPx, topPx), Size(fitW - rightPx, cropHPx))
                            drawRect(
                                color = accentColor,
                                topLeft = Offset(leftPx, topPx),
                                size = Size(cropWPx, cropHPx),
                                style = androidx.compose.ui.graphics.drawscope.Stroke(width = 2.dp.toPx()),
                            )
                        }

                        val latestCrop by rememberUpdatedState(draftCrop)
                        fun applyHandleDrag(handle: AndroidCropHandle, dxPx: Float, dyPx: Float) {
                            val dx = dxPx / fitW.coerceAtLeast(1f)
                            val dy = dyPx / fitH.coerceAtLeast(1f)
                            val cur = latestCrop
                            val minVis = PdfCropInsets.MIN_VISIBLE_FRACTION
                            val next = when (handle) {
                                AndroidCropHandle.Top -> cur.copy(top = (cur.top + dy).coerceIn(0f, 1f - minVis - cur.bottom))
                                AndroidCropHandle.Bottom -> cur.copy(bottom = (cur.bottom - dy).coerceIn(0f, 1f - minVis - cur.top))
                                AndroidCropHandle.Left -> cur.copy(left = (cur.left + dx).coerceIn(0f, 1f - minVis - cur.right))
                                AndroidCropHandle.Right -> cur.copy(right = (cur.right - dx).coerceIn(0f, 1f - minVis - cur.left))
                                AndroidCropHandle.TopLeft -> cur.copy(
                                    top = (cur.top + dy).coerceIn(0f, 1f - minVis - cur.bottom),
                                    left = (cur.left + dx).coerceIn(0f, 1f - minVis - cur.right),
                                )
                                AndroidCropHandle.TopRight -> cur.copy(
                                    top = (cur.top + dy).coerceIn(0f, 1f - minVis - cur.bottom),
                                    right = (cur.right - dx).coerceIn(0f, 1f - minVis - cur.left),
                                )
                                AndroidCropHandle.BottomLeft -> cur.copy(
                                    bottom = (cur.bottom - dy).coerceIn(0f, 1f - minVis - cur.top),
                                    left = (cur.left + dx).coerceIn(0f, 1f - minVis - cur.right),
                                )
                                AndroidCropHandle.BottomRight -> cur.copy(
                                    bottom = (cur.bottom - dy).coerceIn(0f, 1f - minVis - cur.top),
                                    right = (cur.right - dx).coerceIn(0f, 1f - minVis - cur.left),
                                )
                            }
                            draftCrop = next.clamped()
                        }

                        val touchPadPx = with(density) { 14.dp.toPx() }
                        val cornerRadiusPx = with(density) { 15.dp.toPx() }

                        // Edge handles
                        CropEdgeHandle(
                            widthDp = 34.dp,
                            heightDp = 6.dp,
                            accentColor = accentColor,
                            modifier = Modifier
                                .align(Alignment.TopStart)
                                .offset { IntOffset((leftPx + cropWPx / 2f - with(density) { 17.dp.toPx() } - touchPadPx).roundToInt(), (topPx - with(density) { 3.dp.toPx() } - touchPadPx).roundToInt()) }
                                .pointerInput(fitW, fitH) {
                                    detectDragGestures { change, dragAmount ->
                                        change.consume()
                                        applyHandleDrag(AndroidCropHandle.Top, dragAmount.x, dragAmount.y)
                                    }
                                },
                        )
                        CropEdgeHandle(
                            widthDp = 34.dp,
                            heightDp = 6.dp,
                            accentColor = accentColor,
                            modifier = Modifier
                                .align(Alignment.TopStart)
                                .offset { IntOffset((leftPx + cropWPx / 2f - with(density) { 17.dp.toPx() } - touchPadPx).roundToInt(), (bottomPx - with(density) { 3.dp.toPx() } - touchPadPx).roundToInt()) }
                                .pointerInput(fitW, fitH) {
                                    detectDragGestures { change, dragAmount ->
                                        change.consume()
                                        applyHandleDrag(AndroidCropHandle.Bottom, dragAmount.x, dragAmount.y)
                                    }
                                },
                        )
                        CropEdgeHandle(
                            widthDp = 6.dp,
                            heightDp = 34.dp,
                            accentColor = accentColor,
                            modifier = Modifier
                                .align(Alignment.TopStart)
                                .offset { IntOffset((leftPx - with(density) { 3.dp.toPx() } - touchPadPx).roundToInt(), (topPx + cropHPx / 2f - with(density) { 17.dp.toPx() } - touchPadPx).roundToInt()) }
                                .pointerInput(fitW, fitH) {
                                    detectDragGestures { change, dragAmount ->
                                        change.consume()
                                        applyHandleDrag(AndroidCropHandle.Left, dragAmount.x, dragAmount.y)
                                    }
                                },
                        )
                        CropEdgeHandle(
                            widthDp = 6.dp,
                            heightDp = 34.dp,
                            accentColor = accentColor,
                            modifier = Modifier
                                .align(Alignment.TopStart)
                                .offset { IntOffset((rightPx - with(density) { 3.dp.toPx() } - touchPadPx).roundToInt(), (topPx + cropHPx / 2f - with(density) { 17.dp.toPx() } - touchPadPx).roundToInt()) }
                                .pointerInput(fitW, fitH) {
                                    detectDragGestures { change, dragAmount ->
                                        change.consume()
                                        applyHandleDrag(AndroidCropHandle.Right, dragAmount.x, dragAmount.y)
                                    }
                                },
                        )

                        // Corner handles
                        listOf(
                            AndroidCropHandle.TopLeft to Offset(leftPx, topPx),
                            AndroidCropHandle.TopRight to Offset(rightPx, topPx),
                            AndroidCropHandle.BottomLeft to Offset(leftPx, bottomPx),
                            AndroidCropHandle.BottomRight to Offset(rightPx, bottomPx),
                        ).forEach { (handle, pt) ->
                            Box(
                                modifier = Modifier
                                    .align(Alignment.TopStart)
                                    .offset { IntOffset((pt.x - cornerRadiusPx).roundToInt(), (pt.y - cornerRadiusPx).roundToInt()) }
                                    .size(30.dp)
                                    .pointerInput(handle, fitW, fitH) {
                                        detectDragGestures { change, dragAmount ->
                                            change.consume()
                                            applyHandleDrag(handle, dragAmount.x, dragAmount.y)
                                        }
                                    },
                                contentAlignment = Alignment.Center,
                            ) {
                                Box(
                                    modifier = Modifier
                                        .size(14.dp)
                                        .background(Color.White, CircleShape)
                                        .border(2.dp, accentColor, CircleShape),
                                )
                            }
                        }
                    }
                }

                HorizontalDivider()

                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = stringResource(
                            R.string.reader_pdf_crop_summary_fmt,
                            (draftCrop.top * 100f).roundToInt(),
                            (draftCrop.bottom * 100f).roundToInt(),
                            (draftCrop.left * 100f).roundToInt(),
                            (draftCrop.right * 100f).roundToInt(),
                        ),
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.weight(1f),
                    )
                    OutlinedButton(onClick = onDismiss) {
                        Text(stringResource(R.string.action_cancel))
                    }
                    Spacer(Modifier.width(8.dp))
                    Button(onClick = { onApply(draftCrop.clamped()) }) {
                        Text(stringResource(R.string.reader_pdf_crop_apply))
                    }
                }
            }
        }
    }
}

@Composable
private fun CropEdgeHandle(
    widthDp: androidx.compose.ui.unit.Dp,
    heightDp: androidx.compose.ui.unit.Dp,
    accentColor: Color,
    modifier: Modifier = Modifier,
) {
    Box(
        modifier = modifier.padding(14.dp),
        contentAlignment = Alignment.Center,
    ) {
        Surface(
            modifier = Modifier
                .width(widthDp)
                .height(heightDp),
            shape = CircleShape,
            color = Color.White,
            border = BorderStroke(1.5.dp, accentColor),
        ) {}
    }
}

private suspend fun loadOrRenderPdfBitmap(
    bookId: String,
    pageIndex: Int,
    widthPx: Int,
    cache: LruCache<String, Bitmap>,
): Bitmap? {
    val key = "$pageIndex@$widthPx"
    cache.get(key)?.let { return it }
    return withContext(Dispatchers.IO) {
        runCatching {
            val dto = ReaderCoreHolder.engine().renderPdfPage(bookId, pageIndex.toUInt(), widthPx.toUInt())
            val w = dto.width.toInt()
            val h = dto.height.toInt()
            if (w <= 0 || h <= 0 || dto.rgbaBytes.size < w * h * 4) return@runCatching null
            Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888).apply {
                copyPixelsFromBuffer(ByteBuffer.wrap(dto.rgbaBytes, 0, w * h * 4))
            }.also { cache.put(key, it) }
        }.getOrNull()
    }
}
