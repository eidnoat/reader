package com.eidnoat.reader.ui.library

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CloudDone
import androidx.compose.material.icons.outlined.CloudDownload
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil3.compose.AsyncImage
import com.eidnoat.reader.R
import uniffi.reader_ffi.BookSummaryDto
import java.io.File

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
fun BookCoverCard(
    book: BookSummaryDto,
    modifier: Modifier = Modifier,
) {
    val coverFile = remember(book.coverPath) {
        book.coverPath?.let(::File)?.takeIf { it.exists() }
    }

    Box(
        modifier = modifier
            .aspectRatio(0.70f)
            .clip(RoundedCornerShape(10.dp)),
    ) {
        if (coverFile != null) {
            AsyncImage(
                model = coverFile,
                contentDescription = book.title,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize(),
            )
        } else {
            val palette = FALLBACK_PALETTES[coverPaletteIndex(book.bookId, FALLBACK_PALETTES.size)]
            Column(
                modifier = Modifier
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

        if (book.hasFileOnRemote) {
            CloudStatusBadge(
                remoteOnly = !book.hasLocalFile,
                modifier = Modifier
                    .align(Alignment.TopStart)
                    .padding(6.dp),
            )
        }

        FormatBadge(
            format = book.format,
            modifier = Modifier
                .align(Alignment.TopEnd)
                .padding(6.dp),
        )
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

@Composable
fun FormatBadge(
    format: String,
    modifier: Modifier = Modifier,
) {
    Surface(
        modifier = modifier,
        color = Color(0xB316120E),
        shape = RoundedCornerShape(4.dp),
    ) {
        Text(
            text = format.uppercase(),
            color = Color.White,
            fontSize = 9.sp,
            fontWeight = FontWeight.Bold,
            modifier = Modifier.padding(horizontal = 5.dp, vertical = 2.dp),
        )
    }
}
