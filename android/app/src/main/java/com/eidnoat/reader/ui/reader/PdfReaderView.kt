package com.eidnoat.reader.ui.reader

import android.graphics.Bitmap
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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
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
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.ColorMatrix
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.eidnoat.reader.R
import com.eidnoat.reader.core.ReaderCoreHolder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.PdfTextSegmentDto
import java.nio.ByteBuffer
import kotlin.math.abs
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

fun snapRenderWidthBucket(desiredWidthPx: Int): Int = when {
    desiredWidthPx <= 720 -> 720
    desiredWidthPx <= 1150 -> 1080
    desiredWidthPx <= 1650 -> 1600
    else -> 2200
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

@Composable
fun PdfReaderView(
    modifier: Modifier = Modifier,
    bookId: String,
    pageCount: Int,
    currentPage: Int,
    isContinuousScroll: Boolean,
    animatePageTurn: Boolean = true,
    isTwoPageSpread: Boolean,
    keepCoverSolo: Boolean,
    fitWidth: Boolean,
    isDarkInvert: Boolean,
    darkBgColor: Color = Color(0xFF1D1F21),
    darkFgColor: Color = Color(0xFFD4D7DC),
    highlightQuery: String?,
    cropInsets: PdfCropInsets = PdfCropInsets.Zero,
    onPageSelected: (Int) -> Unit,
    onPrevPage: () -> Unit = {},
    onNextPage: () -> Unit = {},
    onTap: (Float, Float) -> Unit,
) {
    val bitmapCache = remember(bookId) {
        object : LruCache<String, Bitmap>(10) {}
    }

    var scale by remember(bookId) { mutableFloatStateOf(1f) }
    var offset by remember(bookId) { mutableStateOf(Offset.Zero) }
    val latestCurrentPage by rememberUpdatedState(currentPage)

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
            .clipToBounds(),
    ) {
        val density = LocalDensity.current
        val viewportWidthPx = with(density) { maxWidth.roundToPx() }.coerceAtLeast(360)
        val perPageWidthPx = if (isTwoPageSpread && !isContinuousScroll) viewportWidthPx / 2 else viewportWidthPx
        val cropBoost = 1f / cropInsets.visibleWidthFraction.coerceAtLeast(0.35f)
        val renderBucketPx = snapRenderWidthBucket((perPageWidthPx * scale * cropBoost).roundToInt())

        if (isContinuousScroll) {
            val listState = rememberLazyListState(initialFirstVisibleItemIndex = currentPage.coerceIn(0, (pageCount - 1).coerceAtLeast(0)))

            LaunchedEffect(currentPage) {
                if (currentPage in 0 until pageCount && listState.firstVisibleItemIndex != currentPage) {
                    listState.scrollToItem(currentPage)
                }
            }

            LaunchedEffect(listState) {
                snapshotFlow { listState.firstVisibleItemIndex }
                    .distinctUntilChanged()
                    .collect { visiblePage ->
                        if (visiblePage in 0 until pageCount) {
                            onPageSelected(visiblePage)
                        }
                    }
            }

            LazyColumn(
                state = listState,
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier
                    .fillMaxSize()
                    .pointerInput(bookId) {
                        // Two-finger pinch zoom only; leave 1-finger vertical scroll untouched for LazyColumn.
                        awaitEachGesture {
                            awaitFirstDown(requireUnconsumed = false)
                            do {
                                val event = awaitPointerEvent()
                                val pressedCount = event.changes.count { it.pressed }
                                if (pressedCount >= 2 || scale > 1.05f) {
                                    val zoomChange = if (pressedCount >= 2) event.calculateZoom() else 1f
                                    val panChange = event.calculatePan()
                                    if (zoomChange != 1f || scale > 1.05f) {
                                        val nextScale = (scale * zoomChange).coerceIn(0.45f, 3.5f)
                                        scale = nextScale
                                        if (nextScale <= 1.02f) {
                                            offset = Offset.Zero
                                        } else {
                                            val maxX = size.width * (nextScale - 1f) / 2f
                                            val maxY = size.height * (nextScale - 1f) / 2f
                                            offset = Offset(
                                                (offset.x + panChange.x).coerceIn(-maxX, maxX),
                                                (offset.y + panChange.y).coerceIn(-maxY, maxY),
                                            )
                                        }
                                        if (pressedCount >= 2 || nextScale > 1.05f) {
                                            event.changes.forEach { it.consume() }
                                        }
                                    }
                                }
                            } while (event.changes.any { it.pressed })
                        }
                    }
                    .pointerInput(bookId) {
                        detectTapGestures(
                            onDoubleTap = {
                                scale = if (scale < 0.95f || scale > 1.2f) 1f else 2f
                                offset = Offset.Zero
                            },
                            onTap = { pos ->
                                onTap(
                                    pos.x / size.width.coerceAtLeast(1).toFloat(),
                                    pos.y / size.height.coerceAtLeast(1).toFloat(),
                                )
                            },
                        )
                    }
                    .let { base ->
                        if (scale > 1.01f) {
                            base.graphicsLayer(
                                scaleX = scale,
                                scaleY = scale,
                                translationX = offset.x,
                                translationY = offset.y,
                            )
                        } else {
                            base
                        }
                    },
            ) {
                val pageWidthFraction = if (scale < 1f) scale.coerceIn(0.45f, 1f) else 1f
                items(pageCount.coerceAtLeast(0), key = { it }) { pageIdx ->
                    PdfSinglePageCanvas(
                        bookId = bookId,
                        pageIndex = pageIdx,
                        renderWidthPx = renderBucketPx,
                        bitmapCache = bitmapCache,
                        fitWidth = fitWidth,
                        colorFilter = colorFilter,
                        highlightQuery = highlightQuery,
                        cropInsets = cropInsets,
                        modifier = Modifier
                            .fillMaxWidth(pageWidthFraction)
                            .padding(horizontal = 4.dp),
                    )
                }
            }
        } else {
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
                            val page = spreads.getOrNull(settled)?.leftPage
                            if (page != null && page != latestCurrentPage) {
                                onPageSelected(page)
                            }
                        }
                    }
            }

            LaunchedEffect(spreadIndex, renderBucketPx, spreads) {
                val active = spreads.getOrNull(spreadIndex) ?: return@LaunchedEffect
                val nextPage = (active.rightPage ?: active.leftPage) + 1
                val prevPage = active.leftPage - 1
                listOf(nextPage, prevPage).filter { it in 0 until pageCount }.forEach { prefetchIdx ->
                    launch(Dispatchers.IO) {
                        loadOrRenderPdfBitmap(bookId, prefetchIdx, renderBucketPx, bitmapCache)
                    }
                }
            }

            HorizontalPager(
                state = pagerState,
                beyondViewportPageCount = 1,
                userScrollEnabled = animatePageTurn && scale <= 1.05f,
                modifier = Modifier.fillMaxSize(),
            ) { pageIdx ->
                val pageSpread = spreads.getOrNull(pageIdx)
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .pointerInput(pageIdx, animatePageTurn) {
                            awaitEachGesture {
                                awaitFirstDown(requireUnconsumed = false)
                                var totalDx = 0f
                                var totalDy = 0f
                                var multiTouch = false
                                do {
                                    val event = awaitPointerEvent()
                                    val pressedCount = event.changes.count { it.pressed }
                                    if (pressedCount >= 2) {
                                        multiTouch = true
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
                                    } else if (scale > 1.05f) {
                                        val pan = event.calculatePan()
                                        val maxX = size.width * (scale - 1f) / 2f
                                        val maxY = size.height * (scale - 1f) / 2f
                                        offset = Offset(
                                            (offset.x + pan.x).coerceIn(-maxX, maxX),
                                            (offset.y + pan.y).coerceIn(-maxY, maxY),
                                        )
                                        event.changes.forEach { it.consume() }
                                    } else if (!animatePageTurn && pressedCount == 1) {
                                        event.changes.firstOrNull { it.pressed }?.let { ch ->
                                            val delta = ch.positionChange()
                                            totalDx += delta.x
                                            totalDy += delta.y
                                        }
                                    }
                                } while (event.changes.any { it.pressed })

                                if (!animatePageTurn && !multiTouch && scale <= 1.05f &&
                                    abs(totalDx) > 48f && abs(totalDx) > abs(totalDy) * 1.3f
                                ) {
                                    if (totalDx < 0f) onNextPage() else onPrevPage()
                                }
                            }
                        }
                        .pointerInput(currentPage, pageCount) {
                            detectTapGestures(
                                onDoubleTap = {
                                    scale = if (scale > 1.2f) 1f else 2f
                                    offset = Offset.Zero
                                },
                                onTap = { pos ->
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
                        Row(
                            modifier = Modifier.fillMaxSize(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            PdfSinglePageCanvas(
                                bookId = bookId,
                                pageIndex = pageSpread.leftPage,
                                renderWidthPx = renderBucketPx,
                                bitmapCache = bitmapCache,
                                fitWidth = fitWidth,
                                colorFilter = colorFilter,
                                highlightQuery = highlightQuery,
                                cropInsets = cropInsets,
                                modifier = Modifier
                                    .weight(1f)
                                    .fillMaxHeight(),
                            )
                            PdfSinglePageCanvas(
                                bookId = bookId,
                                pageIndex = pageSpread.rightPage,
                                renderWidthPx = renderBucketPx,
                                bitmapCache = bitmapCache,
                                fitWidth = fitWidth,
                                colorFilter = colorFilter,
                                highlightQuery = highlightQuery,
                                cropInsets = cropInsets,
                                modifier = Modifier
                                    .weight(1f)
                                    .fillMaxHeight(),
                            )
                        }
                    } else {
                        PdfSinglePageCanvas(
                            bookId = bookId,
                            pageIndex = pageSpread.leftPage,
                            renderWidthPx = renderBucketPx,
                            bitmapCache = bitmapCache,
                            fitWidth = fitWidth,
                            colorFilter = colorFilter,
                            highlightQuery = highlightQuery,
                            cropInsets = cropInsets,
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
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
    modifier: Modifier = Modifier,
) {
    val bitmap by produceState<Bitmap?>(initialValue = bitmapCache.get("$pageIndex@$renderWidthPx"), bookId, pageIndex, renderWidthPx) {
        value = loadOrRenderPdfBitmap(bookId, pageIndex, renderWidthPx, bitmapCache)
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

    val aspect = displayBitmap?.let { if (it.height > 0) it.width.toFloat() / it.height.toFloat() else 0.7f } ?: 0.7f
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
            Box(modifier = Modifier.aspectRatio(aspect)) {
                Image(
                    bitmap = bmp.asImageBitmap(),
                    contentDescription = stringResource(R.string.reader_pdf_page_cd_fmt, pageIndex + 1),
                    contentScale = ContentScale.Fit,
                    colorFilter = colorFilter,
                    modifier = Modifier.fillMaxSize(),
                )
                if (searchSegments.isNotEmpty()) {
                    val c = cropInsets.clamped()
                    val visW = c.visibleWidthFraction.coerceAtLeast(0.15f)
                    val visH = c.visibleHeightFraction.coerceAtLeast(0.15f)
                    Canvas(modifier = Modifier.fillMaxSize()) {
                        searchSegments.forEach { seg ->
                            val nl = ((seg.left - c.left) / visW).coerceIn(0f, 1f)
                            val nt = ((seg.top - c.top) / visH).coerceIn(0f, 1f)
                            val nr = ((seg.right - c.left) / visW).coerceIn(0f, 1f)
                            val nb = ((seg.bottom - c.top) / visH).coerceIn(0f, 1f)
                            val left = nl * size.width
                            val top = nt * size.height
                            val right = nr * size.width
                            val bottom = nb * size.height
                            if (right > left && bottom > top) {
                                drawRect(
                                    color = if (colorFilter != null) Color(0x4DFFFFFF) else Color(0x331F1F1F),
                                    topLeft = Offset(left, top),
                                    size = Size(right - left, bottom - top),
                                )
                            }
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
    isScrolled: Boolean,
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
                            text = stringResource(
                                if (isScrolled) R.string.reader_pdf_crop_mode_scrolled else R.string.reader_pdf_crop_mode_paginated,
                            ),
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
