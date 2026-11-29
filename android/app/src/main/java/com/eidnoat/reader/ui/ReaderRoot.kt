package com.eidnoat.reader.ui

import android.net.Uri
import android.view.KeyEvent
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import com.eidnoat.reader.R
import com.eidnoat.reader.core.ReaderCoreHolder
import com.eidnoat.reader.ui.adaptive.rememberDeviceLayoutClass
import com.eidnoat.reader.ui.library.BookCoverCard
import com.eidnoat.reader.ui.library.LibraryScreen
import com.eidnoat.reader.ui.library.formatFileSize
import com.eidnoat.reader.ui.reader.ReaderScreen
import com.eidnoat.reader.ui.settings.DefaultReadingLayoutScreen
import com.eidnoat.reader.ui.settings.SettingsScreen
import com.eidnoat.reader.ui.webdav.WebDavActions
import com.eidnoat.reader.ui.webdav.WebDavScreen
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import uniffi.reader_ffi.BookSummaryDto
import kotlin.math.roundToInt

enum class SettingsSubPage {
    Main,
    CloudSync,
    DefaultReadingSettings,
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReaderRoot(
    incomingUri: Uri? = null,
    onIncomingUriConsumed: () -> Unit = {},
    onRegisterVolumeKeyHandler: ((KeyEvent) -> Boolean) -> Unit = {},
) {
    var showSettings by rememberSaveable { mutableStateOf(false) }
    var settingsSubPage by rememberSaveable { mutableStateOf(SettingsSubPage.Main) }
    var activeBook by remember { mutableStateOf<BookSummaryDto?>(null) }
    var activeBookOrigin by remember { mutableStateOf<Rect?>(null) }
    var isClosingBook by remember { mutableStateOf(false) }
    val readerOpenProgress = remember { Animatable(0f) }
    var rootSize by remember { mutableStateOf(IntSize.Zero) }
    var downloadingBook by remember { mutableStateOf<BookSummaryDto?>(null) }
    var downloadBytes by remember { mutableLongStateOf(0L) }
    var downloadTotalBytes by remember { mutableStateOf<Long?>(null) }
    var libraryRefreshSignal by remember { mutableIntStateOf(0) }
    val layoutClass = rememberDeviceLayoutClass()
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val density = LocalDensity.current

    fun openBookWithHero(book: BookSummaryDto, origin: Rect?) {
        activeBookOrigin = origin
        isClosingBook = false
        activeBook = book
        scope.launch {
            readerOpenProgress.snapTo(0f)
            readerOpenProgress.animateTo(
                targetValue = 1f,
                animationSpec = spring(
                    dampingRatio = 0.86f,
                    stiffness = 340f,
                ),
            )
        }
    }

    fun closeBookWithHero() {
        if (isClosingBook) return
        isClosingBook = true
        scope.launch {
            readerOpenProgress.animateTo(
                targetValue = 0f,
                animationSpec = spring(
                    dampingRatio = Spring.DampingRatioNoBouncy,
                    stiffness = 420f,
                ),
            )
            activeBook = null
            activeBookOrigin = null
            isClosingBook = false
            libraryRefreshSignal += 1
            delay(800)
            WebDavActions.syncIfEnabled(context)
            libraryRefreshSignal += 1
        }
    }

    LaunchedEffect(incomingUri) {
        if (incomingUri != null) {
            activeBook = null
            activeBookOrigin = null
            isClosingBook = false
            readerOpenProgress.snapTo(0f)
            showSettings = false
            settingsSubPage = SettingsSubPage.Main
        }
    }

    val navigateBackFromSettings = {
        if (settingsSubPage != SettingsSubPage.Main) {
            settingsSubPage = SettingsSubPage.Main
        } else {
            showSettings = false
        }
    }

    if (showSettings && activeBook == null) {
        BackHandler(onBack = navigateBackFromSettings)
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .onSizeChanged { rootSize = it },
    ) {
        Scaffold(
            topBar = {
                if (showSettings) {
                    val titleRes = when (settingsSubPage) {
                        SettingsSubPage.CloudSync -> R.string.cloud_sync_title
                        SettingsSubPage.DefaultReadingSettings -> R.string.default_reading_settings_title
                        SettingsSubPage.Main -> R.string.nav_settings
                    }
                    TopAppBar(
                        navigationIcon = {
                            IconButton(onClick = navigateBackFromSettings) {
                                Icon(
                                    Icons.AutoMirrored.Outlined.ArrowBack,
                                    contentDescription = stringResource(R.string.action_back),
                                )
                            }
                        },
                        title = {
                            Text(
                                stringResource(titleRes),
                                fontWeight = FontWeight.SemiBold,
                            )
                        },
                    )
                }
            },
        ) { innerPadding ->
            val contentModifier = Modifier
                .padding(innerPadding)
                .consumeWindowInsets(innerPadding)
            AnimatedContent(
                targetState = Pair(showSettings, settingsSubPage),
                transitionSpec = {
                    val fromDepth = when {
                        !initialState.first -> 0
                        initialState.second == SettingsSubPage.Main -> 1
                        else -> 2
                    }
                    val toDepth = when {
                        !targetState.first -> 0
                        targetState.second == SettingsSubPage.Main -> 1
                        else -> 2
                    }
                    val forward = toDepth >= fromDepth
                    val spec = tween<IntOffset>(240, easing = FastOutSlowInEasing)
                    if (forward) {
                        (slideInHorizontally(spec) { it / 4 } + fadeIn(tween(220)))
                            .togetherWith(slideOutHorizontally(spec) { -it / 6 } + fadeOut(tween(160)))
                    } else {
                        (slideInHorizontally(spec) { -it / 4 } + fadeIn(tween(220)))
                            .togetherWith(slideOutHorizontally(spec) { it / 4 } + fadeOut(tween(160)))
                    }
                },
                label = "LibrarySettingsTransition",
            ) { (inSettings, subPage) ->
                if (!inSettings) {
                    LibraryScreen(
                        modifier = contentModifier,
                        layoutClass = layoutClass,
                        incomingUri = incomingUri,
                        onIncomingUriConsumed = onIncomingUriConsumed,
                        onOpenBook = { b, bounds ->
                            if (b.hasLocalFile) {
                                openBookWithHero(b, bounds)
                            } else if (b.hasFileOnRemote && downloadingBook == null) {
                                downloadingBook = b
                                downloadBytes = 0L
                                downloadTotalBytes = b.fileSize.toLong().takeIf { it > 0L }
                                scope.launch {
                                    val pollJob = launch {
                                        while (true) {
                                            val prog = runCatching {
                                                ReaderCoreHolder.engine().getDownloadProgress(b.bookId)
                                            }.getOrNull()
                                            if (prog != null) {
                                                downloadBytes = prog.downloadedBytes.toLong()
                                                val tot = prog.totalBytes?.toLong()
                                                if (tot != null && tot > 0L) {
                                                    downloadTotalBytes = tot
                                                }
                                            }
                                            delay(150)
                                        }
                                    }
                                    try {
                                        runCatching { WebDavActions.downloadBook(context, b.bookId) }
                                            .onSuccess {
                                                libraryRefreshSignal += 1
                                                openBookWithHero(it, bounds)
                                            }
                                            .onFailure {
                                                Toast.makeText(
                                                    context,
                                                    context.getString(R.string.download_failed_fmt, it.message.orEmpty()),
                                                    Toast.LENGTH_LONG,
                                                ).show()
                                            }
                                    } finally {
                                        pollJob.cancel()
                                        downloadingBook = null
                                        downloadBytes = 0L
                                        downloadTotalBytes = null
                                    }
                                }
                            }
                        },
                        onOpenSettings = {
                            settingsSubPage = SettingsSubPage.Main
                            showSettings = true
                        },
                        refreshSignal = libraryRefreshSignal,
                    )
                } else {
                    when (subPage) {
                        SettingsSubPage.Main -> SettingsScreen(
                            modifier = contentModifier,
                            layoutClass = layoutClass,
                            onOpenCloudSync = { settingsSubPage = SettingsSubPage.CloudSync },
                            onOpenDefaultReadingLayout = { settingsSubPage = SettingsSubPage.DefaultReadingSettings },
                        )
                        SettingsSubPage.CloudSync -> WebDavScreen(
                            modifier = contentModifier,
                            layoutClass = layoutClass,
                            onLibraryChanged = { libraryRefreshSignal += 1 },
                        )
                        SettingsSubPage.DefaultReadingSettings -> DefaultReadingLayoutScreen(
                            modifier = contentModifier,
                            layoutClass = layoutClass,
                        )
                    }
                }
            }
        }

        val openingBook = activeBook
        if (openingBook != null) {
            val p = readerOpenProgress.value.coerceIn(0f, 1f)
            val fullW = rootSize.width.toFloat().coerceAtLeast(1f)
            val fullH = rootSize.height.toFloat().coerceAtLeast(1f)
            val origin = activeBookOrigin ?: Rect(
                left = fullW * 0.25f,
                top = fullH * 0.20f,
                right = fullW * 0.75f,
                bottom = fullH * 0.65f,
            )

            if (p < 0.999f) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(Color.Black.copy(alpha = 0.28f * p)),
                )
            }

            val curLeft = origin.left + (0f - origin.left) * p
            val curTop = origin.top + (0f - origin.top) * p
            val curW = origin.width + (fullW - origin.width) * p
            val curH = origin.height + (fullH - origin.height) * p
            val cornerDp = (12f * (1f - p)).dp
            val elevationDp = (14f * (1f - p)).dp

            val containerMod = if (p >= 0.999f) {
                Modifier.fillMaxSize()
            } else {
                with(density) {
                    Modifier
                        .offset { IntOffset(curLeft.roundToInt(), curTop.roundToInt()) }
                        .size(curW.toDp(), curH.toDp())
                        .shadow(elevationDp, RoundedCornerShape(cornerDp))
                        .clip(RoundedCornerShape(cornerDp))
                }
            }

            Box(modifier = containerMod) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .graphicsLayer {
                            alpha = if (p >= 0.999f) 1f else ((p - 0.08f) / 0.50f).coerceIn(0f, 1f)
                        },
                ) {
                    ReaderScreen(
                        book = openingBook,
                        layoutClass = layoutClass,
                        onRegisterVolumeKeyHandler = onRegisterVolumeKeyHandler,
                        onBack = ::closeBookWithHero,
                    )
                }

                val coverAlpha = (1f - p * 2.2f).coerceIn(0f, 1f)
                if (coverAlpha > 0.01f) {
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .graphicsLayer { alpha = coverAlpha },
                    ) {
                        BookCoverCard(
                            book = openingBook,
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
            }
        }
    }

    val dlBook = downloadingBook
    if (dlBook != null) {
        val total = downloadTotalBytes?.takeIf { it > 0L }
        val fraction = if (total != null) (downloadBytes.toFloat() / total.toFloat()).coerceIn(0f, 1f) else null
        AlertDialog(
            onDismissRequest = {},
            title = {
                Text(
                    text = dlBook.title,
                    maxLines = 2,
                    style = MaterialTheme.typography.titleMedium,
                )
            },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(
                        text = stringResource(R.string.downloading_from_cloud),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    if (fraction != null) {
                        LinearProgressIndicator(
                            progress = { fraction },
                            modifier = Modifier.fillMaxWidth(),
                        )
                    } else {
                        LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
                    }
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = if (total != null) {
                                "${formatFileSize(downloadBytes)} / ${formatFileSize(total)}"
                            } else if (downloadBytes > 0L) {
                                formatFileSize(downloadBytes)
                            } else {
                                ""
                            },
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        if (fraction != null) {
                            Text(
                                text = "${(fraction * 100).toInt()}%",
                                style = MaterialTheme.typography.labelSmall,
                                fontWeight = FontWeight.SemiBold,
                            )
                        }
                    }
                }
            },
            confirmButton = {},
        )
    }
}
