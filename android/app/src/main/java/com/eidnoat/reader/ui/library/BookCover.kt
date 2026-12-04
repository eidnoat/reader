package com.eidnoat.reader.ui.library

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CloudDone
import androidx.compose.material.icons.outlined.CloudDownload
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.eidnoat.reader.R
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.BookSummaryDto
import java.io.File
import kotlin.math.max
import kotlin.math.roundToInt

private const val COVER_ASPECT_RATIO = 0.70f

private object BookCoverBitmapCache {
    private val cache = LruCache<String, ImageBitmap>(48)

    fun get(path: String): ImageBitmap? = synchronized(cache) { cache.get(path) }

    fun put(path: String, bitmap: ImageBitmap) {
        synchronized(cache) { cache.put(path, bitmap) }
    }
}

private fun decodeCroppedCoverBitmap(path: String): ImageBitmap? {
    val file = File(path)
    if (!file.exists()) return null
    return runCatching {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, bounds)
        val rawW = bounds.outWidth
        val rawH = bounds.outHeight
        if (rawW <= 0 || rawH <= 0) return null

        var sample = 1
        val maxDim = max(rawW, rawH)
        while (maxDim / (sample * 2) >= 720) {
            sample *= 2
        }
        val opts = BitmapFactory.Options().apply { inSampleSize = sample }
        val decoded = BitmapFactory.decodeFile(path, opts) ?: return null

        // Center-crop to the exact bookshelf cover aspect ratio (0.70) once so the shelf card
        // and the hero transition surface match pixel-for-pixel with zero distortion or bars.
        val bw = decoded.width
        val bh = decoded.height
        val srcRatio = bw.toFloat() / bh.toFloat()
        val finalBitmap = if (kotlin.math.abs(srcRatio - COVER_ASPECT_RATIO) > 0.015f) {
            val (cropX, cropY, cropW, cropH) = if (srcRatio > COVER_ASPECT_RATIO) {
                val targetW = (bh * COVER_ASPECT_RATIO).roundToInt().coerceIn(1, bw)
                Quad((bw - targetW) / 2, 0, targetW, bh)
            } else {
                val targetH = (bw / COVER_ASPECT_RATIO).roundToInt().coerceIn(1, bh)
                Quad(0, (bh - targetH) / 2, bw, targetH)
            }
            val cropped = Bitmap.createBitmap(decoded, cropX, cropY, cropW, cropH)
            if (cropped !== decoded) decoded.recycle()
            cropped
        } else {
            decoded
        }
        finalBitmap.asImageBitmap()
    }.getOrNull()
}

private data class Quad(val a: Int, val b: Int, val c: Int, val d: Int)

@Composable
private fun rememberCoverBitmap(
    coverPath: String?,
    syncFallback: Boolean = false,
): ImageBitmap? {
    var bitmap by remember(coverPath) {
        val initial = if (!coverPath.isNullOrEmpty()) {
            BookCoverBitmapCache.get(coverPath) ?: if (syncFallback) {
                decodeCroppedCoverBitmap(coverPath)?.also { BookCoverBitmapCache.put(coverPath, it) }
            } else {
                null
            }
        } else {
            null
        }
        mutableStateOf(initial)
    }

    LaunchedEffect(coverPath) {
        if (coverPath.isNullOrEmpty() || bitmap != null) return@LaunchedEffect
        val loaded = withContext(Dispatchers.IO) {
            BookCoverBitmapCache.get(coverPath)
                ?: decodeCroppedCoverBitmap(coverPath)?.also { BookCoverBitmapCache.put(coverPath, it) }
        }
        if (loaded != null) {
            bitmap = loaded
        }
    }

    return bitmap
}

private data class CoverPalette(
    val top: Color,
    val bottom: Color,
    val accent: Color,
)

private val FALLBACK_PALETTES = listOf(
    CoverPalette(Color(0xFF4A6B5D), Color(0xFF2D443A), Color(0xFFDCEBE3)),
    CoverPalette(Color(0xFF8A5A44), Color(0xFF563425), Color(0xFFF6E3D7)),
    CoverPalette(Color(0xFF435B7D), Color(0xFF283952), Color(0xFFDCE7F7)),
    CoverPalette(Color(0xFF7B5770), Color(0xFF4D3346), Color(0xFFF4E1EE)),
    CoverPalette(Color(0xFF7E6B3E), Color(0xFF4D4021), Color(0xFFF5ECD6)),
    CoverPalette(Color(0xFF55606E), Color(0xFF313944), Color(0xFFE1E7EE)),
)

@Composable
private fun FallbackCoverSurface(
    book: BookSummaryDto,
    modifier: Modifier = Modifier,
) {
    val palette = FALLBACK_PALETTES[coverPaletteIndex(book.bookId, FALLBACK_PALETTES.size)]
    Column(
        modifier = modifier
            .fillMaxSize()
            .background(Brush.verticalGradient(listOf(palette.top, palette.bottom)))
            .padding(10.dp),
        verticalArrangement = Arrangement.Bottom,
    ) {
        Text(
            text = book.title,
            color = Color.White,
            fontSize = 13.sp,
            lineHeight = 17.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 3,
            overflow = TextOverflow.Ellipsis,
        )
        Text(
            text = book.author,
            color = palette.accent,
            fontSize = 11.sp,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
fun BookCoverCard(
    book: BookSummaryDto,
    modifier: Modifier = Modifier,
) {
    val bitmap = rememberCoverBitmap(book.coverPath, syncFallback = false)
    val isDark = isSystemInDarkTheme()
    val pageEdgeDp = remember(book.pageCount, book.fileSize) {
        val pages = book.pageCount?.toInt()
        when {
            pages != null && pages < 80 -> 3.5.dp
            pages != null && pages < 250 -> 4.5.dp
            pages != null -> 5.5.dp
            book.fileSize.toDouble() / (1024.0 * 1024.0) < 0.8 -> 3.5.dp
            book.fileSize.toDouble() / (1024.0 * 1024.0) < 5.0 -> 4.5.dp
            else -> 5.5.dp
        }
    }
    val pageEdgeShape = RoundedCornerShape(topStart = 3.dp, bottomStart = 3.dp, topEnd = 9.dp, bottomEnd = 9.dp)
    val coverShape = RoundedCornerShape(10.dp)

    Box(
        modifier = modifier.aspectRatio(COVER_ASPECT_RATIO),
    ) {
        // Physical page-stack block peeking out on the right edge behind the front cover
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(top = 1.5.dp, bottom = 1.5.dp, start = 3.dp)
                .clip(pageEdgeShape)
                .background(
                    Brush.horizontalGradient(
                        colors = if (isDark) {
                            listOf(Color(0xFFB5ACA0), Color(0xFF8E8579), Color(0xFF675F56))
                        } else {
                            listOf(Color(0xFFFAF7F0), Color(0xFFEAE3D5), Color(0xFFD7CFC0))
                        },
                    ),
                )
                .border(
                    width = 0.5.dp,
                    color = if (isDark) Color.White.copy(alpha = 0.20f) else Color.Black.copy(alpha = 0.10f),
                    shape = pageEdgeShape,
                ),
        ) {
            Row(
                modifier = Modifier
                    .align(Alignment.CenterEnd)
                    .fillMaxHeight()
                    .padding(end = 1.5.dp),
                horizontalArrangement = Arrangement.spacedBy(1.dp),
            ) {
                val grainAlpha1 = if (isDark) 0.28f else 0.08f
                val grainAlpha2 = if (isDark) 0.22f else 0.06f
                Box(modifier = Modifier.width(0.5.dp).fillMaxHeight().background(Color.Black.copy(alpha = grainAlpha1)))
                Box(modifier = Modifier.width(0.5.dp).fillMaxHeight().background(Color.Black.copy(alpha = grainAlpha2)))
            }
        }

        // Front cover
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(end = pageEdgeDp)
                .shadow(
                    elevation = if (isDark) 3.dp else 2.dp,
                    shape = coverShape,
                    ambientColor = Color.Black.copy(alpha = if (isDark) 0.62f else 0.18f),
                    spotColor = Color.Black.copy(alpha = if (isDark) 0.62f else 0.18f),
                )
                .clip(coverShape)
                .border(
                    BorderStroke(
                        if (isDark) 0.75.dp else 0.5.dp,
                        if (isDark) {
                            Brush.linearGradient(
                                colors = listOf(
                                    Color.White.copy(alpha = 0.28f),
                                    Color.White.copy(alpha = 0.10f),
                                ),
                            )
                        } else {
                            Brush.linearGradient(
                                colors = listOf(
                                    Color.Black.copy(alpha = 0.08f),
                                    Color.Black.copy(alpha = 0.08f),
                                ),
                            )
                        },
                    ),
                    shape = coverShape,
                ),
        ) {
            if (bitmap != null) {
                Image(
                    bitmap = bitmap,
                    contentDescription = book.title,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize(),
                )
            } else {
                FallbackCoverSurface(book = book)
            }

            // Left spine crease
            Box(
                modifier = Modifier
                    .align(Alignment.CenterStart)
                    .fillMaxHeight()
                    .width(8.dp)
                    .background(
                        Brush.horizontalGradient(
                            0.0f to Color.Black.copy(alpha = if (isDark) 0.36f else 0.22f),
                            0.28f to Color.White.copy(alpha = if (isDark) 0.26f else 0.28f),
                            0.55f to Color.Black.copy(alpha = if (isDark) 0.36f else 0.22f),
                            0.78f to Color.White.copy(alpha = if (isDark) 0.14f else 0.12f),
                            1.0f to Color.Transparent,
                        ),
                    ),
            )

            // Subtle diagonal cover sheen
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(
                        Brush.linearGradient(
                            colors = listOf(
                                Color.White.copy(alpha = if (isDark) 0.11f else 0.12f),
                                Color.White.copy(alpha = 0.01f),
                                Color.Black.copy(alpha = if (isDark) 0.18f else 0.06f),
                            ),
                            start = Offset.Zero,
                            end = Offset(Float.POSITIVE_INFINITY, Float.POSITIVE_INFINITY),
                        ),
                    ),
            )

            if (book.hasFileOnRemote) {
                CloudStatusBadge(
                    remoteOnly = !book.hasLocalFile,
                    modifier = Modifier
                        .align(Alignment.TopStart)
                        .padding(6.dp),
                )
            }
        }
    }
}

/**
 * Full-bleed cover surface used during the open/close hero transition.
 * Intentionally omits `.aspectRatio(...)` and badges, and uses a synchronous memory cache hit
 * with `ContentScale.FillBounds` so that when scaled to the shelf cover's exact rect at p = 0,
 * it renders pixel-for-pixel identically on frame 0 with zero sidebars or async reload flicker.
 */
@Composable
fun BookCoverHeroSurface(
    book: BookSummaryDto,
    modifier: Modifier = Modifier,
) {
    val bitmap = rememberCoverBitmap(book.coverPath, syncFallback = true)
    Box(modifier = modifier) {
        if (bitmap != null) {
            Image(
                bitmap = bitmap,
                contentDescription = book.title,
                contentScale = ContentScale.FillBounds,
                modifier = Modifier.fillMaxSize(),
            )
        } else {
            FallbackCoverSurface(book = book)
        }
    }
}

@Composable
fun CloudStatusBadge(
    remoteOnly: Boolean,
    modifier: Modifier = Modifier,
) {
    Surface(
        modifier = modifier,
        color = if (remoteOnly) Color(0xCC242424) else Color(0xA616120E),
        shape = RoundedCornerShape(4.dp),
        shadowElevation = 2.dp,
    ) {
        Icon(
            imageVector = if (remoteOnly) Icons.Outlined.CloudDownload else Icons.Outlined.CloudDone,
            contentDescription = stringResource(
                if (remoteOnly) R.string.cover_cloud_download_cd else R.string.cover_cloud_synced_cd,
            ),
            tint = Color.White,
            modifier = Modifier
                .padding(horizontal = 4.dp, vertical = 2.dp)
                .size(13.dp),
        )
    }
}
