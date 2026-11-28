package com.eidnoat.reader.ui.reader

import android.graphics.Bitmap
import android.util.LruCache
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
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
import androidx.compose.ui.unit.dp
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
    val containerBg = if (isDarkInvert) darkBgColor else Color(0xFFE9E4DC)

    BoxWithConstraints(
        modifier = modifier
            .fillMaxSize()
            .background(containerBg)
            .clipToBounds(),
    ) {
        val density = LocalDensity.current
        val viewportWidthPx = with(density) { maxWidth.roundToPx() }.coerceAtLeast(360)
        val perPageWidthPx = if (isTwoPageSpread && !isContinuousScroll) viewportWidthPx / 2 else viewportWidthPx
        val renderBucketPx = snapRenderWidthBucket((perPageWidthPx * scale).roundToInt())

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
                                        val nextScale = (scale * zoomChange).coerceIn(1f, 3.5f)
                                        scale = nextScale
                                        offset = if (nextScale <= 1.02f) Offset.Zero else offset + panChange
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
                                scale = if (scale > 1.2f) 1f else 2f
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
                items(pageCount.coerceAtLeast(0), key = { it }) { pageIdx ->
                    PdfSinglePageCanvas(
                        bookId = bookId,
                        pageIndex = pageIdx,
                        renderWidthPx = renderBucketPx,
                        bitmapCache = bitmapCache,
                        fitWidth = fitWidth,
                        colorFilter = colorFilter,
                        highlightQuery = highlightQuery,
                        modifier = Modifier
                            .fillMaxWidth()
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
                                        offset = if (nextScale <= 1.05f) {
                                            Offset.Zero
                                        } else {
                                            Offset(
                                                (offset.x + pan.x).coerceIn(-size.width * 1.2f, size.width * 1.2f),
                                                (offset.y + pan.y).coerceIn(-size.height * 1.2f, size.height * 1.2f),
                                            )
                                        }
                                        event.changes.forEach { it.consume() }
                                    } else if (scale > 1.05f) {
                                        val pan = event.calculatePan()
                                        offset = Offset(
                                            (offset.x + pan.x).coerceIn(-size.width * 1.2f, size.width * 1.2f),
                                            (offset.y + pan.y).coerceIn(-size.height * 1.2f, size.height * 1.2f),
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
                        .graphicsLayer(
                            scaleX = scale,
                            scaleY = scale,
                            translationX = offset.x,
                            translationY = offset.y,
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
    modifier: Modifier = Modifier,
) {
    val bitmap by produceState<Bitmap?>(initialValue = bitmapCache.get("$pageIndex@$renderWidthPx"), bookId, pageIndex, renderWidthPx) {
        value = loadOrRenderPdfBitmap(bookId, pageIndex, renderWidthPx, bitmapCache)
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

    val aspect = bitmap?.let { if (it.height > 0) it.width.toFloat() / it.height.toFloat() else 0.7f } ?: 0.7f
    Box(
        modifier = modifier.aspectRatio(aspect),
        contentAlignment = Alignment.Center,
    ) {
        val bmp = bitmap
        if (bmp == null) {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                CircularProgressIndicator()
                Text(
                    text = stringResource(R.string.reader_pdf_rendering_page_fmt, pageIndex + 1),
                    style = MaterialTheme.typography.labelSmall,
                )
            }
        } else {
            Image(
                bitmap = bmp.asImageBitmap(),
                contentDescription = stringResource(R.string.reader_pdf_page_cd_fmt, pageIndex + 1),
                contentScale = if (fitWidth) ContentScale.FillWidth else ContentScale.Fit,
                colorFilter = colorFilter,
                modifier = Modifier.fillMaxSize(),
            )
            if (searchSegments.isNotEmpty()) {
                Canvas(modifier = Modifier.fillMaxSize()) {
                    searchSegments.forEach { seg ->
                        val left = seg.left.coerceIn(0f, 1f) * size.width
                        val top = seg.top.coerceIn(0f, 1f) * size.height
                        val right = seg.right.coerceIn(0f, 1f) * size.width
                        val bottom = seg.bottom.coerceIn(0f, 1f) * size.height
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
