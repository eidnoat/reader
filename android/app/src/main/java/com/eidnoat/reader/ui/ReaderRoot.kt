package com.eidnoat.reader.ui

import android.net.Uri
import android.view.KeyEvent
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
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
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import androidx.core.view.WindowCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.eidnoat.reader.R
import com.eidnoat.reader.core.ReaderCoreHolder
import com.eidnoat.reader.ui.adaptive.findActivity
import com.eidnoat.reader.ui.adaptive.isTabletLike
import com.eidnoat.reader.ui.adaptive.rememberDeviceLayoutClass
import com.eidnoat.reader.ui.library.BookCoverHeroSurface
import com.eidnoat.reader.ui.library.LibraryScreen
import com.eidnoat.reader.ui.library.formatFileSize
import com.eidnoat.reader.ui.reader.ReaderScreen
import com.eidnoat.reader.ui.reader.ViewSettingsState
import com.eidnoat.reader.ui.reader.parseHexColor
import com.eidnoat.reader.ui.reader.resolveReaderPalette
import com.eidnoat.reader.ui.settings.DefaultReadingLayoutScreen
import com.eidnoat.reader.ui.settings.SettingsScreen
import com.eidnoat.reader.ui.vocab.VocabularyBookScreen
import com.eidnoat.reader.ui.settings.TranslationSettingsScreen
import com.eidnoat.reader.ui.webdav.WebDavActions
import com.eidnoat.reader.ui.webdav.WebDavScreen
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import uniffi.reader_ffi.BookSummaryDto

enum class SettingsSubPage {
    Main,
    CloudSync,
    DefaultReadingSettings,
    Translation,
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReaderRoot(
    incomingUri: Uri? = null,
    onIncomingUriConsumed: () -> Unit = {},
    onRegisterVolumeKeyHandler: ((KeyEvent) -> Boolean) -> Unit = {},
) {
    var showSettings by rememberSaveable { mutableStateOf(false) }
    var showVocabularyBook by rememberSaveable { mutableStateOf(false) }
    /// Section/locator to jump to once the next book opens (vocabulary sources).
    var pendingVocabJump: Pair<Int, String>? by remember { mutableStateOf(null) }
    /// Book to open once the current reader has finished closing.
    var bookToOpenAfterClose: BookSummaryDto? by remember { mutableStateOf(null) }
    var settingsSubPage by rememberSaveable { mutableStateOf(SettingsSubPage.Main) }
    var displayedSubPage by remember { mutableStateOf(settingsSubPage) }
    val settingsProgress = remember { Animatable(if (showSettings) 1f else 0f) }
    val subPageProgress = remember { Animatable(if (settingsSubPage != SettingsSubPage.Main) 1f else 0f) }
    var activeBook by remember { mutableStateOf<BookSummaryDto?>(null) }
    var activeBookOrigin by remember { mutableStateOf<Rect?>(null) }
    var mountReader by remember { mutableStateOf(false) }
    var readerContentReady by remember { mutableStateOf(false) }
    var isTransitioningBook by remember { mutableStateOf(false) }
    var postCloseSyncJob by remember { mutableStateOf<Job?>(null) }
    val heroProgress = remember { Animatable(0f) }
    val curtainAlpha = remember { Animatable(1f) }
    var rootSize by remember { mutableStateOf(IntSize.Zero) }
    var downloadingBook by remember { mutableStateOf<BookSummaryDto?>(null) }
    var downloadBytes by remember { mutableLongStateOf(0L) }
    var downloadTotalBytes by remember { mutableStateOf<Long?>(null) }
    var downloadJob by remember { mutableStateOf<Job?>(null) }
    var cancelledDownloadBookId by remember { mutableStateOf<String?>(null) }
    var libraryRefreshSignal by remember { mutableIntStateOf(0) }
    val layoutClass = rememberDeviceLayoutClass()
    val isSystemDark = isSystemInDarkTheme()
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val appContext = remember(context) { context.applicationContext }
    val view = LocalView.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val latestActiveBook by rememberUpdatedState(activeBook)
    val latestIsTransitioningBook by rememberUpdatedState(isTransitioningBook)
    val latestShowSettings by rememberUpdatedState(showSettings)
    val heroEasing = remember { CubicBezierEasing(0.32f, 0.72f, 0f, 1f) }
    val surfaceBg = MaterialTheme.colorScheme.background
    var readerPaperBg by remember { mutableStateOf(surfaceBg) }

    // Cold launch & foreground resume auto-sync (cooldown-throttled, skipped while reading or in settings).
    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME &&
                latestActiveBook == null &&
                !latestIsTransitioningBook &&
                !latestShowSettings
            ) {
                WebDavActions.triggerForegroundSyncIfNeeded(appContext) {
                    if (latestActiveBook == null && !latestIsTransitioningBook) {
                        libraryRefreshSignal += 1
                    }
                }
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    LaunchedEffect(isSystemDark, activeBook == null) {
        if (activeBook == null) {
            val activity = context.findActivity() ?: return@LaunchedEffect
            val controller = WindowCompat.getInsetsController(activity.window, view)
            controller.isAppearanceLightStatusBars = !isSystemDark
            controller.isAppearanceLightNavigationBars = !isSystemDark
        }
    }

    LaunchedEffect(showSettings) {
        if (showSettings) {
            settingsProgress.animateTo(
                targetValue = 1f,
                animationSpec = tween(durationMillis = 320, easing = heroEasing),
            )
        } else {
            settingsProgress.animateTo(
                targetValue = 0f,
                animationSpec = tween(durationMillis = 280, easing = heroEasing),
            )
            settingsSubPage = SettingsSubPage.Main
            subPageProgress.snapTo(0f)
        }
    }

    LaunchedEffect(settingsSubPage) {
        if (settingsSubPage != SettingsSubPage.Main) {
            displayedSubPage = settingsSubPage
            subPageProgress.animateTo(
                targetValue = 1f,
                animationSpec = tween(durationMillis = 300, easing = heroEasing),
            )
        } else {
            subPageProgress.animateTo(
                targetValue = 0f,
                animationSpec = tween(durationMillis = 260, easing = heroEasing),
            )
        }
    }

    fun resolveBookPaperBg(bookId: String): Color = runCatching {
        val settings = ViewSettingsState.fromJson(
            ReaderCoreHolder.engine().getViewSettingsJson(layoutClass.isTabletLike(), bookId),
        )
        parseHexColor(resolveReaderPalette(settings, isSystemDark).bgHex)
    }.getOrDefault(surfaceBg)

    fun openBookWithHero(book: BookSummaryDto, origin: Rect?) {
        if (isTransitioningBook || activeBook != null) return
        // Cancel any pending post-close refresh/sync so the shelf never reorders behind an open reader.
        postCloseSyncJob?.cancel()
        postCloseSyncJob = null
        isTransitioningBook = true
        activeBookOrigin = origin
        readerPaperBg = resolveBookPaperBg(book.bookId)
        mountReader = false
        readerContentReady = false
        activeBook = book
        scope.launch {
            heroProgress.snapTo(0f)
            curtainAlpha.snapTo(1f)
            // Phase 1: Pure-GPU cover expansion (420ms) with zero main-thread WebView/Reader
            // composition contention (crucial on cold start when Chromium initializes).
            heroProgress.animateTo(
                targetValue = 1f,
                animationSpec = tween(durationMillis = 420, easing = heroEasing),
            )
            // Phase 2: Mount ReaderScreen behind the opaque paper curtain and wait for first paint.
            mountReader = true
            var waitedMs = 0
            while (!readerContentReady && waitedMs < 1200) {
                delay(16)
                waitedMs += 16
            }
            // Allow 1 frame for GPU surface commit after ReaderScreen zIndex promotion before lifting curtain.
            delay(16)
            // Phase 3: Dissolve ONLY the top paper curtain away (total opacity stays 100%, zero bleed-through)
            curtainAlpha.animateTo(
                targetValue = 0f,
                animationSpec = tween(durationMillis = 200, easing = FastOutSlowInEasing),
            )
            isTransitioningBook = false
        }
    }

    fun closeBookWithHero() {
        val closingBook = activeBook ?: return
        if (isTransitioningBook) return
        isTransitioningBook = true
        readerPaperBg = resolveBookPaperBg(closingBook.bookId)
        scope.launch {
            // Phase 1: Dissolve opaque paper curtain over ReaderScreen (zero opacity dip), then unmount WebView
            heroProgress.snapTo(1f)
            curtainAlpha.animateTo(
                targetValue = 1f,
                animationSpec = tween(durationMillis = 150, easing = FastOutSlowInEasing),
            )
            mountReader = false
            readerContentReady = false
            // Phase 2: Calm, fluid pure-GPU shrink back to exact original bookshelf cover slot
            heroProgress.animateTo(
                targetValue = 0f,
                animationSpec = tween(durationMillis = 380, easing = heroEasing),
            )
            activeBook = null
            activeBookOrigin = null
            isTransitioningBook = false
            // A vocabulary jump may be waiting for this close to finish.
            bookToOpenAfterClose?.let { next ->
                bookToOpenAfterClose = null
                openBookWithHero(next, null)
                return@launch
            }
            // Phase 3: Refresh shelf strictly AFTER landing back in its original slot,
            // guarded so a later book open cancels/defers later refreshes.
            postCloseSyncJob?.cancel()
            postCloseSyncJob = scope.launch {
                delay(80)
                if (activeBook == null && !isTransitioningBook) {
                    libraryRefreshSignal += 1
                    WebDavActions.triggerForegroundSyncIfNeeded(appContext) {
                        if (latestActiveBook == null && !latestIsTransitioningBook) {
                            libraryRefreshSignal += 1
                        }
                    }
                }
            }
        }
    }

    LaunchedEffect(incomingUri) {
        if (incomingUri != null) {
            postCloseSyncJob?.cancel()
            postCloseSyncJob = null
            mountReader = false
            readerContentReady = false
            activeBook = null
            activeBookOrigin = null
            isTransitioningBook = false
            heroProgress.snapTo(0f)
            curtainAlpha.snapTo(1f)
            showSettings = false
            settingsSubPage = SettingsSubPage.Main
            settingsProgress.snapTo(0f)
            subPageProgress.snapTo(0f)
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

    if (showVocabularyBook && activeBook == null) {
        BackHandler(onBack = { showVocabularyBook = false })
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .onSizeChanged { rootSize = it },
    ) {
        val fullW = rootSize.width.toFloat().coerceAtLeast(1f)
        val settingsP = settingsProgress.value.coerceIn(0f, 1f)
        val subPageP = subPageProgress.value.coerceIn(0f, 1f)

        // Layer 0: LibraryScreen stays permanently mounted (zero TopAppBar snap or grid recreation on Settings push/pop)
        Box(
            modifier = Modifier
                .fillMaxSize()
                .zIndex(1f)
                .background(surfaceBg)
                .graphicsLayer {
                    translationX = -fullW * 0.22f * settingsP
                },
        ) {
            Scaffold(
                containerColor = Color.Transparent,
                contentColor = MaterialTheme.colorScheme.onBackground,
            ) { innerPadding ->
                LibraryScreen(
                    modifier = Modifier.consumeWindowInsets(innerPadding),
                    contentPadding = innerPadding,
                    layoutClass = layoutClass,
                    incomingUri = incomingUri,
                    onIncomingUriConsumed = onIncomingUriConsumed,
                    onOpenBook = { b, bounds ->
                        if (b.hasLocalFile) {
                            openBookWithHero(b, bounds)
                        } else if (b.hasFileOnRemote && downloadingBook == null) {
                            cancelledDownloadBookId = null
                            downloadingBook = b
                            downloadBytes = 0L
                            downloadTotalBytes = b.fileSize.toLong().takeIf { it > 0L }
                            downloadJob = scope.launch {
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
                                            if (cancelledDownloadBookId != b.bookId) {
                                                libraryRefreshSignal += 1
                                                openBookWithHero(it, bounds)
                                            }
                                        }
                                        .onFailure {
                                            if (cancelledDownloadBookId != b.bookId) {
                                                Toast.makeText(
                                                    context,
                                                    context.getString(R.string.download_failed_fmt, it.message.orEmpty()),
                                                    Toast.LENGTH_LONG,
                                                ).show()
                                            }
                                        }
                                } finally {
                                    pollJob.cancel()
                                    if (downloadingBook?.bookId == b.bookId) {
                                        downloadingBook = null
                                        downloadBytes = 0L
                                        downloadTotalBytes = null
                                    }
                                    downloadJob = null
                                }
                            }
                        }
                    },
                    onOpenVocabularyBook = { showVocabularyBook = true },
                    onOpenSettings = {
                        settingsSubPage = SettingsSubPage.Main
                        showSettings = true
                    },
                    refreshSignal = libraryRefreshSignal,
                )
            }
        }

        // Vocab book overlay: full-screen slide-in like settings.
        if (showVocabularyBook) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .zIndex(2f)
                    .background(surfaceBg),
            ) {
                VocabularyBookScreen(
                    onBack = { showVocabularyBook = false },
                    onOpenSource = { bookId, sectionIndex, locator ->
                        showVocabularyBook = false
                        scope.launch {
                            val target = runCatching {
                                ReaderCoreHolder.engine().getBook(bookId)
                            }.getOrNull()
                            if (target != null) {
                                // Open the source book and land on the saved
                                // section/locator rather than its last position.
                                pendingVocabJump = sectionIndex to locator
                                openBookWithHero(target, null)
                            }
                        }
                    },
                )
            }
        }

        // Layer 1: Settings push/pop overlay (pure GPU translationX + parallax, TopAppBar slides with page!)
        if (showSettings || settingsP > 0.005f) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .zIndex(2f)
                    .background(Color.Black.copy(alpha = 0.16f * settingsP))
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null,
                        onClick = {},
                    ),
            )

            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .zIndex(2f)
                    .graphicsLayer {
                        translationX = fullW * (1f - settingsP)
                        shadowElevation = if (settingsP < 0.999f) 24f else 0f
                    }
                    .background(surfaceBg),
            ) {
                // Layer 1a: Settings Main (stays mounted with subtle parallax while sub-page slides over it)
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .graphicsLayer {
                            translationX = -fullW * 0.22f * subPageP
                        },
                ) {
                    Scaffold(
                        topBar = {
                            TopAppBar(
                                navigationIcon = {
                                    IconButton(onClick = { showSettings = false }) {
                                        Icon(
                                            Icons.AutoMirrored.Outlined.ArrowBack,
                                            contentDescription = stringResource(R.string.action_back),
                                        )
                                    }
                                },
                                title = {
                                    Text(
                                        stringResource(R.string.nav_settings),
                                        fontWeight = FontWeight.SemiBold,
                                    )
                                },
                            )
                        },
                    ) { innerPadding ->
                        SettingsScreen(
                            modifier = Modifier
                                .padding(innerPadding)
                                .consumeWindowInsets(innerPadding),
                            layoutClass = layoutClass,
                            onOpenCloudSync = { settingsSubPage = SettingsSubPage.CloudSync },
                            onOpenDefaultReadingLayout = { settingsSubPage = SettingsSubPage.DefaultReadingSettings },
                            onOpenTranslation = { settingsSubPage = SettingsSubPage.Translation },
                        )
                    }
                }

                // Layer 1b: Settings Sub-Page overlay (CloudSync / DefaultReadingSettings)
                if (settingsSubPage != SettingsSubPage.Main || subPageP > 0.005f) {
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .background(Color.Black.copy(alpha = 0.14f * subPageP))
                            .clickable(
                                interactionSource = remember { MutableInteractionSource() },
                                indication = null,
                                onClick = {},
                            ),
                    )
                    val activeSub = if (settingsSubPage != SettingsSubPage.Main) settingsSubPage else displayedSubPage
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .graphicsLayer {
                                translationX = fullW * (1f - subPageP)
                                shadowElevation = if (subPageP < 0.999f) 24f else 0f
                            }
                            .background(surfaceBg),
                    ) {
                        val subTitleRes = when (activeSub) {
                            SettingsSubPage.CloudSync -> R.string.cloud_sync_title
                            SettingsSubPage.DefaultReadingSettings -> R.string.default_reading_settings_title
                            SettingsSubPage.Translation -> R.string.translation_settings_title
                            SettingsSubPage.Main -> R.string.nav_settings
                        }
                        Scaffold(
                            topBar = {
                                TopAppBar(
                                    navigationIcon = {
                                        IconButton(onClick = { settingsSubPage = SettingsSubPage.Main }) {
                                            Icon(
                                                Icons.AutoMirrored.Outlined.ArrowBack,
                                                contentDescription = stringResource(R.string.action_back),
                                            )
                                        }
                                    },
                                    title = {
                                        Text(
                                            stringResource(subTitleRes),
                                            fontWeight = FontWeight.SemiBold,
                                        )
                                    },
                                )
                            },
                        ) { innerPadding ->
                            val subMod = Modifier
                                .padding(innerPadding)
                                .consumeWindowInsets(innerPadding)
                            when (activeSub) {
                                SettingsSubPage.CloudSync -> WebDavScreen(
                                    modifier = subMod,
                                    layoutClass = layoutClass,
                                    onLibraryChanged = { libraryRefreshSignal += 1 },
                                )
                                SettingsSubPage.DefaultReadingSettings -> DefaultReadingLayoutScreen(
                                    modifier = subMod,
                                    layoutClass = layoutClass,
                                )
                                SettingsSubPage.Translation -> TranslationSettingsScreen(
                                    modifier = subMod,
                                    layoutClass = layoutClass,
                                )
                                SettingsSubPage.Main -> Unit
                            }
                        }
                    }
                }
            }
        }

        val openingBook = activeBook
        if (openingBook != null) {
            val p = heroProgress.value.coerceIn(0f, 1f)
            val heroExpanded = p >= 0.999f
            val topCurtainAlpha = curtainAlpha.value.coerceIn(0f, 1f)
            val fullW = rootSize.width.toFloat().coerceAtLeast(1f)
            val fullH = rootSize.height.toFloat().coerceAtLeast(1f)
            val origin = activeBookOrigin ?: Rect(
                left = fullW * 0.25f,
                top = fullH * 0.20f,
                right = fullW * 0.75f,
                bottom = fullH * 0.65f,
            )

            // Scrim behind expanding/shrinking book (only while hero is not full-screen)
            if (!heroExpanded && p > 0.005f) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .zIndex(3f)
                        .background(Color.Black.copy(alpha = 0.24f * p)),
                )
            }

            // Full-size ReaderScreen ALWAYS at solid alpha = 1f: pre-mounts behind opaque Layer 0 during
            // cover expansion, then promotes beneath the opaque paper curtain at p >= 0.999f.
            if (mountReader) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .zIndex(if (heroExpanded) 4f else 0f),
                ) {
                    // Snapshot per book: recomposition must not swap the jump
                    // out from under an already-created reader.
                    val jumpForOpening: Pair<Int, String>? =
                        remember(openingBook.bookId, openingBook.createdAt) {
                            // Taken once per book; cleared immediately so a later
                            // open resumes normal progress rather than replaying
                            // this source.
                            pendingVocabJump.also { pendingVocabJump = null }
                        }
                    ReaderScreen(
                        book = openingBook,
                        initialJump = jumpForOpening,
                        onOpenBookSource = { sourceBookId, sectionIndex, locator ->
                            // `closeBookWithHero` holds `isTransitioningBook` for its
                            // whole animation, so opening straight away would be
                            // dropped. Stash the target and open it once closed.
                            scope.launch {
                                val target = runCatching {
                                    ReaderCoreHolder.engine().getBook(sourceBookId)
                                }.getOrNull()
                                if (target != null) {
                                    pendingVocabJump = sectionIndex to locator
                                    bookToOpenAfterClose = target
                                    closeBookWithHero()
                                }
                            }
                        },
                        layoutClass = layoutClass,
                        onRegisterVolumeKeyHandler = onRegisterVolumeKeyHandler,
                        onBack = ::closeBookWithHero,
                        onContentReady = { readerContentReady = true },
                        onLibraryRefreshNeeded = {
                            if (latestActiveBook == null && !latestIsTransitioningBook) {
                                libraryRefreshSignal += 1
                            }
                        },
                    )
                }
            }

            // Pure GPU-only Hero Cover + Reading Paper Curtain (ZERO layout passes per frame!)
            if (topCurtainAlpha > 0.005f) {
                val startScaleX = (origin.width / fullW).coerceIn(0.05f, 1f)
                val startScaleY = (origin.height / fullH).coerceIn(0.05f, 1f)
                val sx = startScaleX + (1f - startScaleX) * p
                val sy = startScaleY + (1f - startScaleY) * p
                val tx = origin.left * (1f - p)
                val ty = origin.top * (1f - p)
                val visualScale = minOf(sx, sy).coerceAtLeast(0.15f)
                val cornerDp = ((10f / visualScale) * (1f - p)).coerceAtMost(64f).dp

                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .zIndex(5f)
                        .graphicsLayer {
                            transformOrigin = TransformOrigin(0f, 0f)
                            scaleX = sx
                            scaleY = sy
                            translationX = tx
                            translationY = ty
                            alpha = topCurtainAlpha
                            shape = RoundedCornerShape(cornerDp)
                            clip = p < 0.999f
                            shadowElevation = 24f * (1f - p)
                        }
                        .background(readerPaperBg),
                ) {
                    val t = (1f - ((p - 0.12f) / 0.82f).coerceIn(0f, 1f))
                    val coverFade = t * t * (3f - 2f * t)
                    if (coverFade > 0.005f) {
                        BookCoverHeroSurface(
                            book = openingBook,
                            modifier = Modifier
                                .fillMaxSize()
                                .graphicsLayer { alpha = coverFade },
                        )
                    }
                }
            }
        }
    }

    val dlBook = downloadingBook
    if (dlBook != null) {
        com.eidnoat.reader.ui.library.CloudDownloadProgressDialog(
            book = dlBook,
            downloadBytes = downloadBytes,
            downloadTotalBytes = downloadTotalBytes,
            onCancel = {
                cancelledDownloadBookId = dlBook.bookId
                downloadJob?.cancel()
                downloadJob = null
                downloadingBook = null
                downloadBytes = 0L
                downloadTotalBytes = null
                scope.launch(kotlinx.coroutines.Dispatchers.IO) {
                    runCatching { ReaderCoreHolder.engine().cancelDownload(dlBook.bookId) }
                }
            },
        )
    }
}
