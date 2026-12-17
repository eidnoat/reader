package com.eidnoat.reader.ui.reader

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.ActivityInfo
import android.graphics.BitmapFactory
import android.os.Build
import android.view.KeyEvent
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.StartOffset
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.FormatListBulleted
import androidx.compose.material.icons.automirrored.outlined.Undo
import androidx.compose.material.icons.automirrored.outlined.VolumeUp
import androidx.compose.material.icons.outlined.Bookmark
import androidx.compose.material.icons.outlined.BookmarkBorder
import androidx.compose.material.icons.outlined.Crop
import androidx.compose.material.icons.outlined.EditNote
import androidx.compose.material.icons.outlined.GraphicEq
import androidx.compose.material.icons.outlined.MyLocation
import androidx.compose.material.icons.outlined.Pause
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Stop
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.ImageShader
import androidx.compose.ui.graphics.Paint
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.viewmodel.compose.viewModel
import com.eidnoat.reader.R
import com.eidnoat.reader.core.ReaderCoreHolder
import com.eidnoat.reader.tts.TtsPanel
import com.eidnoat.reader.tts.TtsPlayer
import com.eidnoat.reader.tts.TtsState
import com.eidnoat.reader.ui.vocab.VocabDetailState
import com.eidnoat.reader.ui.vocab.WordDetail
import com.eidnoat.reader.ui.vocab.loadVocabDetail
import com.eidnoat.reader.ui.cloudsync.CloudSyncActions
import com.eidnoat.reader.ui.adaptive.DeviceLayoutClass
import com.eidnoat.reader.ui.adaptive.findActivity
import com.eidnoat.reader.ui.adaptive.isTabletLike
import com.eidnoat.reader.ui.adaptive.rememberFoldableHingeGapDp
import uniffi.reader_ffi.BookSummaryDto
import uniffi.reader_ffi.VocabEntryDto
import java.util.Locale
import kotlin.math.roundToInt
import kotlinx.coroutines.withContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReaderScreen(
    book: BookSummaryDto,
    layoutClass: DeviceLayoutClass,
    onRegisterVolumeKeyHandler: ((KeyEvent) -> Boolean) -> Unit,
    onBack: () -> Unit,
    onContentReady: () -> Unit = {},
    onLibraryRefreshNeeded: () -> Unit = {},
    viewModel: ReaderViewModel = viewModel(key = "${book.bookId}:${book.createdAt}"),
) {
    val state by viewModel.uiState.collectAsState()
    val ttsState by TtsPlayer.state.collectAsState()
    val context = LocalContext.current
    var showTts by remember { mutableStateOf(false) }
    var showTtsExitConfirm by remember { mutableStateOf(false) }
    val view = LocalView.current
    val isSystemDark = isSystemInDarkTheme()
    val isLandscape = LocalConfiguration.current.screenWidthDp > LocalConfiguration.current.screenHeightDp
    val hingeGapDp = rememberFoldableHingeGapDp()
    val webController = remember(book.bookId, book.createdAt) { ReflowWebController() }
    val vocabScope = rememberCoroutineScope()
    val isPdf = book.format.equals("PDF", ignoreCase = true)

    var viewportSize by remember { mutableStateOf(IntSize.Zero) }
    var pillSize by remember { mutableStateOf(IntSize.Zero) }
    var expandedCardSize by remember { mutableStateOf(IntSize.Zero) }
    var showExpandedSelectionCard by remember(book.bookId, book.createdAt) { mutableStateOf(false) }
    var quickColorBarSize by remember { mutableStateOf(IntSize.Zero) }
    var pdfSelection by remember(book.bookId, book.createdAt) { mutableStateOf<PdfActiveSelection?>(null) }
    /// Selection the open word card was launched from, if any.
    var vocabCardSource by remember(book.bookId, book.createdAt) {
        mutableStateOf<SelectionPayload?>(null)
    }
    val density = LocalDensity.current

    val initialOpenReadySeq = remember(book.bookId, book.createdAt) { viewModel.uiState.value.openReadySeq }
    val isSessionReady = !state.isLoading && state.openReadySeq != initialOpenReadySeq

    val isTablet = layoutClass.isTabletLike()
    val initialSettings = remember(book.bookId, book.createdAt, isTablet) {
        runCatching {
            ViewSettingsState.fromJson(ReaderCoreHolder.engine().getViewSettingsJson(isTablet, book.bookId))
        }.getOrNull()
    }
    val effectiveSettings = if (!isSessionReady && initialSettings != null) initialSettings else state.settings

    val palette = resolveReaderPalette(effectiveSettings, isSystemDark)
    val bgColor = parseHexColor(palette.bgHex)
    val fgColor = parseHexColor(palette.fgHex)
    val accentColor = fgColor
    val barBgColor = lerp(bgColor, fgColor, if (palette.isDark) 0.07f else 0.04f)
    val surfaceHighColor = lerp(bgColor, fgColor, if (palette.isDark) 0.13f else 0.08f)
    val onAccentColor = bgColor
    val readerColorScheme = remember(palette.id, bgColor, fgColor, accentColor, barBgColor, surfaceHighColor) {
        if (palette.isDark) {
            darkColorScheme(
                primary = accentColor,
                onPrimary = onAccentColor,
                primaryContainer = fgColor.copy(alpha = 0.14f),
                onPrimaryContainer = fgColor,
                secondaryContainer = fgColor.copy(alpha = 0.12f),
                onSecondaryContainer = fgColor,
                background = bgColor,
                onBackground = fgColor,
                surface = barBgColor,
                onSurface = fgColor,
                surfaceContainerLow = barBgColor,
                surfaceContainer = barBgColor,
                surfaceContainerHigh = surfaceHighColor,
                surfaceVariant = surfaceHighColor,
                onSurfaceVariant = fgColor.copy(alpha = 0.72f),
                outline = fgColor.copy(alpha = 0.28f),
                outlineVariant = fgColor.copy(alpha = 0.14f),
            )
        } else {
            lightColorScheme(
                primary = accentColor,
                onPrimary = onAccentColor,
                primaryContainer = fgColor.copy(alpha = 0.14f),
                onPrimaryContainer = fgColor,
                secondaryContainer = fgColor.copy(alpha = 0.12f),
                onSecondaryContainer = fgColor,
                background = bgColor,
                onBackground = fgColor,
                surface = barBgColor,
                onSurface = fgColor,
                surfaceContainerLow = barBgColor,
                surfaceContainer = barBgColor,
                surfaceContainerHigh = surfaceHighColor,
                surfaceVariant = surfaceHighColor,
                onSurfaceVariant = fgColor.copy(alpha = 0.70f),
                outline = fgColor.copy(alpha = 0.28f),
                outlineVariant = fgColor.copy(alpha = 0.14f),
            )
        }
    }

    val chromeColor = fgColor.copy(alpha = 0.62f)
    val pdfTwoPage = isPdf &&
        layoutClass == DeviceLayoutClass.TabletExpanded &&
        isLandscape
    val dockSettings = layoutClass == DeviceLayoutClass.TabletExpanded && isLandscape

    val tocRefs = remember(state.toc) {
        state.toc.map { TocRef(it.index.toInt(), it.href, it.page?.toInt()) }
    }
    val currentTocIdx = remember(state.book?.format, state.sectionIndex, state.pdfPageIndex, state.epubSpine, tocRefs) {
        findCurrentTocIndex(
            format = state.book?.format ?: book.format,
            sectionIndex = state.sectionIndex,
            pdfPageIndex = state.pdfPageIndex,
            epubSpine = state.epubSpine,
            toc = tocRefs,
        )
    }

    val activeTtsTextForChapter = if (
        ttsState.active &&
        ttsState.bookId == book.bookId &&
        ttsState.section == state.sectionIndex &&
        ttsState.currentText.isNotBlank()
    ) {
        ttsState.currentText
    } else {
        null
    }

    LaunchedEffect(book.bookId, book.createdAt, layoutClass) {
        val liveTts = TtsPlayer.state.value
        val activeTtsSec = if (liveTts.active && liveTts.bookId == book.bookId) {
            TtsPlayer.setAutoFollow(true)
            liveTts.section
        } else {
            null
        }
        viewModel.openBook(
            book = book,
            isTablet = layoutClass.isTabletLike(),
            activeTtsSection = activeTtsSec,
            initialSettings = initialSettings,
        )
    }

    var didNotifyContentReady by remember(book.bookId, book.createdAt) { mutableStateOf(false) }
    val latestOnContentReady by rememberUpdatedState(onContentReady)
    LaunchedEffect(
        isSessionReady,
        state.book?.bookId,
        state.errorMessage,
        isPdf,
        webController.hasPaintedActiveSlot,
    ) {
        if (didNotifyContentReady) return@LaunchedEffect
        val ready = state.errorMessage != null ||
            (isSessionReady && state.book != null && (isPdf || webController.hasPaintedActiveSlot))
        if (ready) {
            didNotifyContentReady = true
            viewModel.notifyFirstPaintReady()
            latestOnContentReady()
        }
    }

    LaunchedEffect(
        isSessionReady,
        webController.bridgeReadyTick,
        ttsState.active,
        ttsState.bookId,
        ttsState.section,
        ttsState.sentence,
        ttsState.currentText,
        ttsState.autoFollow,
        state.sectionIndex,
        state.pdfPageIndex,
    ) {
        if (!isSessionReady || isPdf) return@LaunchedEffect
        if (ttsState.active && ttsState.bookId == book.bookId) {
            if (ttsState.autoFollow && ttsState.section != state.sectionIndex) {
                viewModel.jumpToSection(ttsState.section, pendingAnchor = null)
            } else if (
                webController.bridgeReady &&
                ttsState.section == state.sectionIndex &&
                ttsState.currentText.isNotBlank()
            ) {
                if (ttsState.autoFollow) {
                    viewModel.markUserNavigated()
                }
                webController.highlightTtsText(ttsState.currentText, ttsState.autoFollow)
            }
        } else if (webController.bridgeReady) {
            webController.clearTtsHighlight()
        }
    }

    val lifecycleOwner = LocalLifecycleOwner.current
    val latestIsSessionReady by rememberUpdatedState(isSessionReady)
    val latestSectionIdx by rememberUpdatedState(if (isPdf) state.pdfPageIndex else state.sectionIndex)
    val latestOnLibraryRefreshNeeded by rememberUpdatedState(onLibraryRefreshNeeded)
    DisposableEffect(lifecycleOwner, book.bookId, book.createdAt, isPdf) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_PAUSE) {
                webController.commitPendingTransitionIfNeeded()
                viewModel.flushProgressOnPause(
                    onSaved = latestOnLibraryRefreshNeeded,
                    onSynced = latestOnLibraryRefreshNeeded,
                )
            } else if (event == Lifecycle.Event.ON_STOP) {
                webController.commitPendingTransitionIfNeeded()
                viewModel.flushProgress(
                    onSaved = latestOnLibraryRefreshNeeded,
                    onSynced = latestOnLibraryRefreshNeeded,
                )
            } else if (event == Lifecycle.Event.ON_RESUME && latestIsSessionReady) {
                viewModel.resumeBookStateSync()
                if (!isPdf && webController.bridgeReady) {
                    webController.recoverFromScreenshot(forcePauseResume = false)
                }
                val liveTts = TtsPlayer.state.value
                if (liveTts.active && liveTts.bookId == book.bookId) {
                    if (liveTts.autoFollow && liveTts.section != latestSectionIdx) {
                        viewModel.jumpToSection(liveTts.section, pendingAnchor = null)
                    } else if (!isPdf && webController.bridgeReady && liveTts.section == latestSectionIdx && liveTts.currentText.isNotBlank()) {
                        if (liveTts.autoFollow) {
                            viewModel.markUserNavigated()
                        }
                        webController.highlightTtsText(liveTts.currentText, liveTts.autoFollow)
                    }
                }
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    DisposableEffect(book.bookId, book.createdAt, isPdf, view) {
        val activity = context.findActivity()
        if (!isPdf && activity != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val delayedRecover = Runnable {
                if (webController.bridgeReady) {
                    webController.recoverFromScreenshot(forcePauseResume = false)
                }
            }
            val callback = Activity.ScreenCaptureCallback {
                if (webController.bridgeReady) {
                    webController.recoverFromScreenshot(forcePauseResume = true)
                    view.removeCallbacks(delayedRecover)
                    view.postDelayed(delayedRecover, 450L)
                }
            }
            runCatching { activity.registerScreenCaptureCallback(activity.mainExecutor, callback) }
            onDispose {
                view.removeCallbacks(delayedRecover)
                runCatching { activity.unregisterScreenCaptureCallback(callback) }
            }
        } else {
            onDispose {}
        }
    }

    LaunchedEffect(state.snackbarMessage) {
        val msg = state.snackbarMessage ?: return@LaunchedEffect
        Toast.makeText(context, msg, Toast.LENGTH_SHORT).show()
        viewModel.clearSnackbar(msg)
    }

    // Keep system status and navigation bars always visible, matching the reading theme's icon contrast.
    LaunchedEffect(palette.isDark, effectiveSettings.orientationLock) {
        val activity = context.findActivity() ?: return@LaunchedEffect
        val controller = WindowCompat.getInsetsController(activity.window, view)
        controller.show(WindowInsetsCompat.Type.systemBars())
        controller.isAppearanceLightStatusBars = !palette.isDark
        controller.isAppearanceLightNavigationBars = !palette.isDark
        activity.requestedOrientation = when (effectiveSettings.orientationLock) {
            "portrait" -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
            "landscape" -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            else -> ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        }
    }

    DisposableEffect(view, state.settings.keepScreenOn) {
        view.keepScreenOn = state.settings.keepScreenOn
        onDispose { view.keepScreenOn = false }
    }

    val latestIsSystemDark by rememberUpdatedState(isSystemDark)
    DisposableEffect(book.bookId, book.createdAt) {
        val activity = context.findActivity()
        onDispose {
            webController.commitPendingTransitionIfNeeded()
            viewModel.flushProgress(
                onSaved = latestOnLibraryRefreshNeeded,
                onSynced = latestOnLibraryRefreshNeeded,
            )
            if (activity != null) {
                val controller = WindowCompat.getInsetsController(activity.window, view)
                controller.show(WindowInsetsCompat.Type.systemBars())
                controller.isAppearanceLightStatusBars = !latestIsSystemDark
                controller.isAppearanceLightNavigationBars = !latestIsSystemDark
                activity.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            }
        }
    }

    val pauseAutoFollowIfTtsActive: () -> Unit = {
        viewModel.markUserNavigated()
        if (!isPdf) {
            val liveTts = TtsPlayer.state.value
            if (liveTts.active && liveTts.bookId == book.bookId && liveTts.autoFollow) {
                TtsPlayer.setAutoFollow(false)
            }
        }
    }

    val resumeAutoFollowIfOnTtsPage: () -> Unit = {
        if (!isPdf) {
            val liveTts = TtsPlayer.state.value
            if (liveTts.active && liveTts.bookId == book.bookId && !liveTts.autoFollow && liveTts.section == state.sectionIndex) {
                TtsPlayer.setAutoFollow(true)
            }
        }
    }

    val locateTtsReadingPosition: () -> Unit = {
        if (!isPdf) {
            val liveTts = TtsPlayer.state.value
            if (liveTts.active && liveTts.bookId == book.bookId) {
                TtsPlayer.setAutoFollow(true)
                if (liveTts.section != state.sectionIndex) {
                    viewModel.jumpToSection(liveTts.section, pendingAnchor = null)
                } else if (webController.bridgeReady && liveTts.currentText.isNotBlank()) {
                    webController.highlightTtsText(liveTts.currentText, true)
                }
            }
        }
    }

    DisposableEffect(state.settings.volumeKeysToFlip, isPdf, pdfTwoPage) {
        val handler: (KeyEvent) -> Boolean = { event ->
            if (!state.settings.volumeKeysToFlip) {
                false
            } else {
                when (event.keyCode) {
                    KeyEvent.KEYCODE_VOLUME_DOWN -> {
                        if (event.action == KeyEvent.ACTION_DOWN) {
                            pauseAutoFollowIfTtsActive()
                            if (isPdf) viewModel.nextPdfPage(if (pdfTwoPage) 2 else 1)
                            else webController.nextPage()
                        }
                        true
                    }
                    KeyEvent.KEYCODE_VOLUME_UP -> {
                        if (event.action == KeyEvent.ACTION_DOWN) {
                            pauseAutoFollowIfTtsActive()
                            if (isPdf) viewModel.prevPdfPage(if (pdfTwoPage) 2 else 1)
                            else webController.prevPage()
                        }
                        true
                    }
                    else -> false
                }
            }
        }
        onRegisterVolumeKeyHandler(handler)
        onDispose { onRegisterVolumeKeyHandler { false } }
    }

    val requestExitReader = {
        val liveTts = TtsPlayer.state.value
        if (liveTts.active && liveTts.bookId == book.bookId) {
            showTtsExitConfirm = true
        } else {
            viewModel.hideHud()
            webController.commitPendingTransitionIfNeeded()
            viewModel.flushProgress(
                onSaved = latestOnLibraryRefreshNeeded,
                onSynced = latestOnLibraryRefreshNeeded,
            )
            onBack()
        }
    }

    val extractActiveSelection: ((SelectionPayload?) -> Unit) -> Unit = { callback ->
        if (isPdf) {
            callback(pdfSelection?.toSelectionPayload())
        } else {
            webController.extractSelection(callback)
        }
    }
    val clearActiveSelection: () -> Unit = {
        if (isPdf) {
            pdfSelection = null
            viewModel.onSelectionChanged(false)
        } else {
            webController.clearSelection()
        }
    }

    // Re-resolve the selected text whenever a selection appears, so the pill
    // knows whether to offer "collect word".
    //
    // PDF selections are handled by their own effect below: routing them through
    // `extractActiveSelection` reads the WebView (which has no such selection)
    // and resets `vocabCollectible` to null, hiding the collect action.
    LaunchedEffect(isPdf, state.hasTextSelection, state.selectionTopY, state.selectionBottomY) {
        if (isPdf) return@LaunchedEffect
        if (!state.hasTextSelection) {
            viewModel.clearVocabSelection()
            return@LaunchedEffect
        }
        extractActiveSelection { payload ->
            if (payload == null) {
                viewModel.clearVocabSelection()
            } else {
                viewModel.resolveVocabSelection(
                    selectedText = payload.quote,
                    locator = "range:${payload.startChar}:${payload.endChar}",
                )
            }
        }
    }

    LaunchedEffect(isPdf, pdfSelection) {
        if (!isPdf) return@LaunchedEffect
        val sel = pdfSelection
        if (sel != null) {
            viewModel.onSelectionChanged(
                hasSelection = true,
                normX = sel.anchorNormX,
                normTop = sel.topNormY,
                normBottom = sel.bottomNormY,
            )
            // PDF selections bypass the WebView path, so resolve the word here.
            viewModel.resolveVocabSelection(
                selectedText = sel.text,
                locator = "range:${sel.startChar}:${sel.endChar}",
            )
        } else {
            viewModel.onSelectionChanged(hasSelection = false)
            viewModel.clearVocabSelection()
        }
    }

    LaunchedEffect(state.showSelectionMenu, state.hasTextSelection) {
        if (!state.showSelectionMenu || !state.hasTextSelection) {
            showExpandedSelectionCard = false
        }
    }

    val activePdfCropForEffects = state.pdfCropPaginated
    LaunchedEffect(isPdf, state.pdfPageIndex, activePdfCropForEffects) {
        if (isPdf && pdfSelection != null) {
            pdfSelection = null
            viewModel.onSelectionChanged(false)
        }
    }

    BackHandler {
        when {
            showTtsExitConfirm -> showTtsExitConfirm = false
            state.fullscreenImageUrl != null -> viewModel.dismissFullscreenImage()
            state.footnotePopup != null -> viewModel.dismissFootnote()
            state.pendingNoteEdit != null -> viewModel.dismissNoteEditor()
            showExpandedSelectionCard -> showExpandedSelectionCard = false
            state.hasTextSelection -> clearActiveSelection()
            state.quickHighlightMenu != null -> viewModel.dismissQuickHighlightMenu()
            state.showSettings -> viewModel.setShowSettings(false)
            state.showToc -> viewModel.setShowToc(false)
            state.showSearch -> viewModel.setShowSearch(false)
            state.showNotes -> viewModel.setShowNotes(false)
            state.showHud -> viewModel.hideHud()
            else -> requestExitReader()
        }
    }

    val configJson = remember(
        state.settings,
        state.book?.format,
        state.sectionIndex,
        state.epubSpine.size,
        state.toc.size,
        state.book?.pageCount,
        layoutClass,
        isLandscape,
        hingeGapDp,
        isSystemDark,
    ) {
        viewModel.buildBridgeConfigJson(layoutClass, isLandscape, hingeGapDp, isSystemDark)
    }

    val handleTapZone: (Float, Float) -> Unit = { nx, ny ->
        if (state.hasTextSelection) {
            clearActiveSelection()
        } else if (state.quickHighlightMenu != null) {
            viewModel.dismissQuickHighlightMenu()
        } else {
            val step = if (pdfTwoPage) 2 else 1
            val goNext = {
                pauseAutoFollowIfTtsActive()
                if (isPdf) viewModel.nextPdfPage(step) else webController.nextPage()
            }
            val goPrev = {
                pauseAutoFollowIfTtsActive()
                if (isPdf) viewModel.prevPdfPage(step) else webController.prevPage()
            }
            val toggleHudAndClearSearch = {
                viewModel.toggleHud()
                if (!isPdf) webController.clearSearchHighlight()
            }
            when {
                nx < 0.10f -> goPrev()
                nx > 0.90f -> goNext()
                else -> toggleHudAndClearSearch()
            }
        }
    }

    MaterialTheme(colorScheme = readerColorScheme) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(bgColor),
        ) {
            if (state.errorMessage != null) {
                Column(
                    modifier = Modifier.align(Alignment.Center).padding(24.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Text(state.errorMessage.orEmpty(), color = MaterialTheme.colorScheme.error)
                    AssistChip(onClick = onBack, label = { Text(stringResource(R.string.reader_back_to_library)) })
                }
            } else if (!isSessionReady) {
                CircularProgressIndicator(modifier = Modifier.align(Alignment.Center))
            } else {
                // Strict 3-row layout padded by permanent system safeDrawing insets.
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .windowInsetsPadding(WindowInsets.safeDrawing),
                ) {
                    if (state.settings.showHeader) {
                        val activeChap = currentSectionTitle(state, currentTocIdx)
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(start = 24.dp, end = 24.dp, top = 4.dp, bottom = 0.dp),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                text = book.title,
                                color = chromeColor,
                                fontSize = state.settings.headerFooterFontSizeSp.sp,
                                lineHeight = (state.settings.headerFooterFontSizeSp * 1.2f).sp,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f),
                            )
                            if (activeChap.isNotBlank()) {
                                Spacer(Modifier.width(12.dp))
                                Text(
                                    text = activeChap,
                                    color = chromeColor,
                                    fontSize = state.settings.headerFooterFontSizeSp.sp,
                                    lineHeight = (state.settings.headerFooterFontSizeSp * 1.2f).sp,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                    }

                    var readerViewportSize by remember { mutableStateOf(IntSize.Zero) }
                    Box(
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxWidth()
                            .onSizeChanged { viewportSize = it },
                    ) {
                        if (isPdf) {
                            val activePdfCrop = state.pdfCropPaginated
                            PdfReaderView(
                                modifier = Modifier.fillMaxSize(),
                                bookId = book.bookId,
                                pageCount = state.pdfPageCount,
                                currentPage = state.pdfPageIndex,
                                animatePageTurn = true,
                                isTwoPageSpread = pdfTwoPage,
                                keepCoverSolo = state.pdfKeepCoverSpread,
                                fitWidth = state.pdfFitWidth,
                                isDarkInvert = palette.isDark,
                                darkBgColor = bgColor,
                                darkFgColor = fgColor,
                                highlightQuery = state.pendingSearchQuery,
                                cropInsets = activePdfCrop,
                                notes = state.notes,
                                vocabLexiconJson = state.vocabLexiconJson,
                                activeSelection = pdfSelection,
                                onSelectionChanged = { pdfSelection = it },
                                onSelectionMenuRequested = viewModel::onSelectionMenuRequested,
                                onSelectionMenuDismissed = {
                                    showExpandedSelectionCard = false
                                    viewModel.dismissSelectionMenu()
                                },
                                onHighlightTap = viewModel::onHighlightTap,
                                onVocabTap = viewModel::onVocabTap,
                                onPageSelected = { page ->
                                    val liveTts = TtsPlayer.state.value
                                    if (liveTts.active && liveTts.bookId == book.bookId && page != liveTts.section) {
                                        pauseAutoFollowIfTtsActive()
                                    }
                                    viewModel.onPdfPageChanged(page)
                                },
                                onPrevPage = {
                                    pauseAutoFollowIfTtsActive()
                                    viewModel.prevPdfPage(if (pdfTwoPage) 2 else 1)
                                },
                                onNextPage = {
                                    pauseAutoFollowIfTtsActive()
                                    viewModel.nextPdfPage(if (pdfTwoPage) 2 else 1)
                                },
                                onTap = handleTapZone,
                            )
                        } else {
                            val totalSections = when (book.format.uppercase()) {
                                "EPUB" -> state.epubSpine.size.coerceAtLeast(1)
                                "TXT" -> (state.book?.pageCount?.toInt() ?: state.toc.size).coerceAtLeast(1)
                                else -> (state.book?.pageCount?.toInt() ?: 1).coerceAtLeast(1)
                            }
                            val isHorizontalPaginated = true
                            ReflowReaderView(
                                modifier = Modifier.fillMaxSize(),
                                controller = webController,
                                bookId = book.bookId,
                                bookTitle = book.title,
                                format = book.format,
                                sectionIndex = state.sectionIndex,
                                epubSpine = state.epubSpine,
                                totalSections = totalSections,
                                chineseConversion = state.settings.chineseConversion,
                                contentRevision = state.contentRevision,
                                bgHex = palette.bgHex,
                                fgHex = palette.fgHex,
                                configJson = configJson,
                                pendingAnchor = state.pendingWebAnchor,
                                pendingSearchQuery = state.pendingSearchQuery,
                                notes = state.notes,
                                activeTtsText = activeTtsTextForChapter,
                                ttsAutoFollow = ttsState.autoFollow,
                                hasTextSelection = state.hasTextSelection,
                                isHorizontalPaginated = isHorizontalPaginated,
                                animatePageTurn = true,
                                onAnchorApplied = viewModel::onWebAnchorApplied,
                                onSearchHighlightApplied = viewModel::onSearchHighlightApplied,
                                onTap = handleTapZone,
                                onChapterBoundary = { dir ->
                                    pauseAutoFollowIfTtsActive()
                                    viewModel.onChapterBoundary(dir)
                                },
                                onSeamlessChapterTransition = { newSec, cur, tot, frac, loc ->
                                    pauseAutoFollowIfTtsActive()
                                    viewModel.onSeamlessChapterTransition(newSec, cur, tot, frac, loc)
                                },
                                onPositionChanged = viewModel::onWebPositionChanged,
                                onSelectionChanged = viewModel::onSelectionChanged,
                                onHighlightTap = viewModel::onHighlightTap,
                                onImageTap = viewModel::showFullscreenImage,
                                onFootnoteTap = viewModel::showFootnote,
                                onInternalLink = { href ->
                                    pauseAutoFollowIfTtsActive()
                                    viewModel.jumpToEpubHref(href, webController)
                                },
                                onRequestReload = viewModel::reloadCurrentSectionAtLocator,
                                onExactPaginationPending = viewModel::onExactPaginationPending,
                                onExactPaginationReady = viewModel::onExactPaginationReady,
                                onUserNavigate = pauseAutoFollowIfTtsActive,
                                onTtsMarkVisible = resumeAutoFollowIfOnTtsPage,
                                onSelectionMenuRequested = viewModel::onSelectionMenuRequested,
                                onSelectionMenuDismissed = {
                                    showExpandedSelectionCard = false
                                    viewModel.dismissSelectionMenu()
                                },
                                onVocabTap = viewModel::onVocabTap,
                            )
                            // Keep the WebView underlines in sync with the lexicon.
                            LaunchedEffect(state.vocabLexiconJson) {
                                webController.applyVocabMarks(state.vocabLexiconJson)
                            }
                        }

                        LaunchedEffect(state.book?.bookId) {
                            if (state.book != null) {
                                viewModel.refreshVocabLexicon()
                            }
                        }


                        if (state.hasTextSelection && state.showSelectionMenu && state.translationCard == null) {
                            val handleQuickHighlight: () -> Unit = {
                                showExpandedSelectionCard = false
                                val anchorX = state.selectionAnchorX
                                val topY = state.selectionTopY
                                val botY = state.selectionBottomY
                                extractActiveSelection { payload ->
                                    if (payload != null) {
                                        viewModel.createQuickHighlight(payload, anchorX, topY, botY)
                                        clearActiveSelection()
                                    }
                                }
                            }
                            val handleAddNote: () -> Unit = {
                                showExpandedSelectionCard = false
                                extractActiveSelection { payload ->
                                    if (payload != null) {
                                        viewModel.openNoteCreator(payload)
                                        clearActiveSelection()
                                    }
                                }
                            }
                            val handleReadFromHere: (() -> Unit)? = if (isPdf) null else {
                                {
                                    showExpandedSelectionCard = false
                                    extractActiveSelection { payload ->
                                        if (payload != null) {
                                            val ttsSettings = TtsPlayer.loadBookSettings(context, book.bookId)
                                            val snippet = payload.readSnippet.ifBlank { payload.quote }
                                            val targetSection = payload.sectionIndex ?: state.sectionIndex
                                            clearActiveSelection()
                                            TtsPlayer.start(
                                                context,
                                                book.bookId,
                                                book.title,
                                                targetSection,
                                                ttsSettings,
                                                snippet,
                                            )
                                        }
                                    }
                                }
                            }
                            val handleCopy: () -> Unit = {
                                showExpandedSelectionCard = false
                                extractActiveSelection { payload ->
                                    if (payload != null) {
                                        copyToClipboard(context, payload.quote)
                                        clearActiveSelection()
                                    }
                                }
                            }
                            val handleTranslate: () -> Unit = {
                                showExpandedSelectionCard = false
                                val anchorX = state.selectionAnchorX
                                val topY = state.selectionTopY
                                val botY = state.selectionBottomY
                                extractActiveSelection { payload ->
                                    if (payload != null) {
                                        viewModel.translateSelection(
                                            text = payload.quote,
                                            isPdf = isPdf,
                                            normX = anchorX,
                                            normTop = topY,
                                            normBottom = botY,
                                        )
                                    }
                                }
                            }
                            // Opening the word card is a lookup, not a write:
                            // the collect action lives on the card itself.
                            // `vocabCollectible` is maintained by the selection
                            // effects but can be cleared by an unrelated
                            // recomposition, and PDF has no WebView to query, so
                            // fall back to resolving the live selection.
                            val collectible = state.vocabCollectible
                                ?: if (isPdf) {
                                    pdfSelection?.let {
                                        viewModel.vocabCollectibleNow(
                                            it.text,
                                            "range:${it.startChar}:${it.endChar}",
                                        )
                                    }
                                } else {
                                    // EPUB keeps this in sync via its selection
                                    // effect; the WebView cannot be queried
                                    // synchronously during composition.
                                    null
                                }
                            val handleOpenWordCard: (() -> Unit)? =
                                collectible?.lemma?.let { lemma ->
                                    {
                                        showExpandedSelectionCard = false
                                        // Read the selection first: clearing it
                                        // is what makes the WebView report null,
                                        // so the callback must run before that.
                                        extractActiveSelection { payload ->
                                            vocabCardSource = payload
                                            clearActiveSelection()
                                            viewModel.openVocabCard(lemma)
                                        }
                                    }
                                }

                            val gapPx = with(density) { 14.dp.roundToPx() }
                            val handleClearancePx = with(density) { 36.dp.roundToPx() }
                            val marginPx = with(density) { 8.dp.roundToPx() }
                            val pillPos = computeSelectionPillOffset(
                                viewportW = viewportSize.width.coerceAtLeast(1),
                                viewportH = viewportSize.height.coerceAtLeast(1),
                                pillW = pillSize.width,
                                pillH = pillSize.height,
                                anchorNormX = state.selectionAnchorX,
                                selTopNormY = state.selectionTopY,
                                selBottomNormY = state.selectionBottomY,
                                gapPx = gapPx,
                                handleClearancePx = handleClearancePx,
                                marginPx = marginPx,
                            )

                            if (showExpandedSelectionCard) {
                                Box(
                                    modifier = Modifier
                                        .fillMaxSize()
                                        .clickable(
                                            interactionSource = remember { MutableInteractionSource() },
                                            indication = null,
                                            onClick = { showExpandedSelectionCard = false },
                                        ),
                                )
                                val cardMarginPx = with(density) { 12.dp.roundToPx() }
                                val cardPos = computeSelectionCardOffset(
                                    viewportW = viewportSize.width.coerceAtLeast(1),
                                    viewportH = viewportSize.height.coerceAtLeast(1),
                                    cardW = expandedCardSize.width,
                                    cardH = expandedCardSize.height,
                                    pillX = pillPos.first,
                                    pillY = pillPos.second,
                                    pillW = pillSize.width,
                                    pillH = pillSize.height,
                                    anchorNormX = state.selectionAnchorX,
                                    marginPx = cardMarginPx,
                                )
                                val maxCardHeightDp = with(density) {
                                    (viewportSize.height - cardMarginPx * 2).coerceAtLeast(160).toDp()
                                }
                                Popup(
                                    alignment = Alignment.TopStart,
                                    offset = IntOffset(cardPos.first, cardPos.second),
                                    properties = PopupProperties(
                                        focusable = false,
                                        dismissOnBackPress = false,
                                        dismissOnClickOutside = false,
                                    ),
                                ) {
                                    Box(
                                        modifier = Modifier
                                            .onSizeChanged { expandedCardSize = it }
                                            .graphicsLayer { alpha = if (expandedCardSize.width > 0) 1f else 0f },
                                    ) {
                                        SelectionFullActionsCard(
                                            containerColor = surfaceHighColor,
                                            contentColor = fgColor,
                                            translationAvailable = state.translationAvailable,
                                            onQuickHighlight = handleQuickHighlight,
                                            onAddNote = handleAddNote,
                                            onReadFromHere = handleReadFromHere,
                                            onCopy = handleCopy,
                                            onTranslate = handleTranslate,
                                            onOpenWordCard = handleOpenWordCard,
                                            maxHeightDp = maxCardHeightDp,
                                        )
                                    }
                                }
                            } else {
                                Popup(
                                    alignment = Alignment.TopStart,
                                    offset = IntOffset(pillPos.first, pillPos.second),
                                    properties = PopupProperties(
                                        focusable = false,
                                        dismissOnBackPress = false,
                                        dismissOnClickOutside = false,
                                    ),
                                ) {
                                    Box(
                                        modifier = Modifier
                                            .onSizeChanged { pillSize = it }
                                            .graphicsLayer { alpha = if (pillSize.width > 0) 1f else 0f },
                                    ) {
                                        SelectionActionPill(
                                            containerColor = surfaceHighColor,
                                            contentColor = fgColor,
                                            translationAvailable = state.translationAvailable,
                                            onQuickHighlight = handleQuickHighlight,
                                            onAddNote = handleAddNote,
                                            onReadFromHere = handleReadFromHere,
                                            onCopy = handleCopy,
                                            onTranslate = handleTranslate,
                                            onOpenWordCard = handleOpenWordCard,
                                            onDismiss = { clearActiveSelection() },
                                            onShowAllActions = { showExpandedSelectionCard = true },
                                        )
                                    }
                                }
                            }
                        } else if (state.vocabDetailLemma != null) {
                            // In-reader word detail: meanings, examples, and the
                            // collected sources for the tapped word.
                            val lemma = state.vocabDetailLemma!!
                            // `reloadKey` forces a refetch after a delete so the
                            // removed source disappears from the card.
                            var vocabDetailReload by remember(lemma) { mutableIntStateOf(0) }
                            var isCollecting by remember(lemma) { mutableStateOf(false) }
                            // The card can collect the location it was opened
                            // from, unless that source is already stored.
                            // Keep the selection while the card is open; the
                            // bookmark state is derived from `entries`, not from
                            // the collectibility snapshot taken when the card
                            // opened. Reading `canCollect` here made the icon
                            // vanish once the word was removed, because that
                            // snapshot still said "already stored".
                            // Snapshot the first usable source for this card.
                            // Clearing the selection elsewhere must not take away
                            // the bookmark's ability to re-save the word after it
                            // was unsaved.
                            var cardSource by remember(lemma) { mutableStateOf<SelectionPayload?>(null) }
                            val liveSource = (vocabCardSource ?: state.vocabTapSource)
                                ?.takeIf { it.quote.isNotBlank() }
                            if (cardSource == null && liveSource != null) {
                                cardSource = liveSource
                            }
                            val pendingSource = cardSource
                            // Snapshot an existing entry when opened without an
                            // active selection or tap range, so the card can
                            // still re-save if needed.
                            var fallbackEntry by remember(lemma) { mutableStateOf<VocabEntryDto?>(null) }
                            var preservedWordForm by remember(lemma) { mutableStateOf<String?>(null) }
                            // Confirmation for removing the whole word.
                            var confirmUnsaveWord by remember(lemma) { mutableStateOf(false) }
                            // Keep the last payload across reloads: reacting to
                            // `vocabDetailReload` used to reset the card to a
                            // spinner, so the bookmark row disappeared until the
                            // refetch finished.
                            val lastDetail = remember(lemma) { mutableStateOf<VocabDetailState?>(null) }
                            val vocabDetailState by produceState<VocabDetailState?>(
                                initialValue = lastDetail.value,
                                lemma,
                                vocabDetailReload,
                            ) {
                                val next = loadVocabDetail(
                                    lemma,
                                    canCollectHere = pendingSource != null || fallbackEntry != null,
                                )
                                lastDetail.value = next
                                value = next
                            }
                            val loadedEntries = vocabDetailState?.entries.orEmpty()
                            if (fallbackEntry == null && loadedEntries.isNotEmpty()) {
                                fallbackEntry = loadedEntries.firstOrNull { it.bookId == book.bookId }
                                    ?: loadedEntries.firstOrNull()
                            }
                            // Same sheet sizing as the read-aloud and settings
                            // panels: two detents, content capped at 88%.
                            val cardSheetState = rememberModalBottomSheetState(
                                skipPartiallyExpanded = false,
                            )
                            ModalBottomSheet(
                                onDismissRequest = {
                                    vocabCardSource = null
                                    viewModel.dismissVocabDetail()
                                },
                                sheetState = cardSheetState,
                                containerColor = surfaceHighColor,
                                contentColor = fgColor,
                            ) {
                                val current = vocabDetailState
                                if (current == null) {
                                    Box(
                                        Modifier
                                            .fillMaxWidth()
                                            .fillMaxHeight(0.88f)
                                            .navigationBarsPadding(),
                                        Alignment.Center,
                                    ) {
                                        CircularProgressIndicator()
                                    }
                                } else {
                                    val activeLocator = pendingSource?.let {
                                        "range:${it.startChar}:${it.endChar}"
                                    } ?: fallbackEntry?.locator
                                    val activeBookId = if (pendingSource != null) {
                                        book.bookId
                                    } else {
                                        fallbackEntry?.bookId
                                    }
                                    val activeSection = if (pendingSource != null) {
                                        pendingSource.sectionIndex
                                            ?: if (isPdf) state.pdfPageIndex else state.sectionIndex
                                    } else {
                                        fallbackEntry?.sectionIndex?.toInt()
                                    }
                                    val matchingEntry = if (activeBookId != null && activeLocator != null && activeSection != null) {
                                        current.entries.firstOrNull {
                                            it.bookId == activeBookId &&
                                                it.locator == activeLocator &&
                                                it.sectionIndex.toInt() == activeSection
                                        }
                                    } else {
                                        null
                                    }
                                    val isCurrentContextSaved = matchingEntry != null
                                    if (matchingEntry != null && matchingEntry.wordForm.isNotBlank()) {
                                        preservedWordForm = matchingEntry.wordForm
                                    }
                                    val toggleCurrentContext: (() -> Unit)? = when {
                                        matchingEntry != null -> {
                                            {
                                                isCollecting = true
                                                vocabScope.launch {
                                                    val removed = runCatching {
                                                        ReaderCoreHolder.engine().vocabRemoveEntry(matchingEntry.entryId)
                                                    }.getOrDefault(false)
                                                    isCollecting = false
                                                    if (removed) {
                                                        viewModel.onVocabChanged(listOf(matchingEntry.bookId))
                                                        if (!isPdf) {
                                                            webController.applyVocabMarks(
                                                                viewModel.currentVocabLexiconJson(),
                                                            )
                                                        }
                                                        vocabDetailReload += 1
                                                        Toast.makeText(
                                                            context,
                                                            R.string.vocab_entry_deleted,
                                                            Toast.LENGTH_SHORT,
                                                        ).show()
                                                    } else {
                                                        Toast.makeText(
                                                            context,
                                                            R.string.vocab_entry_delete_failed,
                                                            Toast.LENGTH_SHORT,
                                                        ).show()
                                                    }
                                                }
                                            }
                                        }
                                        pendingSource != null -> {
                                            {
                                                isCollecting = true
                                                vocabScope.launch {
                                                    val added = viewModel.collectVocab(
                                                        selectedText = preservedWordForm ?: pendingSource.quote,
                                                        locator = "range:${pendingSource.startChar}:${pendingSource.endChar}",
                                                        contextText = pendingSource.contextText,
                                                        contextStart = pendingSource.contextStart?.toUInt(),
                                                        contextEnd = pendingSource.contextEnd?.toUInt(),
                                                        sectionIndex = pendingSource.sectionIndex
                                                            ?: if (isPdf) state.pdfPageIndex else state.sectionIndex,
                                                    )
                                                    isCollecting = false
                                                    if (added) {
                                                        // Repaint so the word gains
                                                        // its marker immediately.
                                                        if (!isPdf) {
                                                            webController.applyVocabMarks(
                                                                viewModel.currentVocabLexiconJson(),
                                                            )
                                                        }
                                                        vocabCardSource = null
                                                        vocabDetailReload += 1
                                                        Toast.makeText(
                                                            context,
                                                            R.string.vocab_collected_toast,
                                                            Toast.LENGTH_SHORT,
                                                        ).show()
                                                    }
                                                }
                                            }
                                        }
                                        fallbackEntry != null -> {
                                            val entry = fallbackEntry!!
                                            {
                                                isCollecting = true
                                                vocabScope.launch {
                                                    val added = runCatching {
                                                        ReaderCoreHolder.engine().vocabAddEntry(
                                                            entry.bookId,
                                                            entry.sectionIndex,
                                                            entry.locator,
                                                            entry.wordForm,
                                                            entry.sentence.ifBlank { null },
                                                            null,
                                                            null,
                                                        )
                                                    }.isSuccess
                                                    isCollecting = false
                                                    if (added) {
                                                        viewModel.onVocabChanged()
                                                        if (!isPdf) {
                                                            webController.applyVocabMarks(
                                                                viewModel.currentVocabLexiconJson(),
                                                            )
                                                        }
                                                        vocabDetailReload += 1
                                                        Toast.makeText(
                                                            context,
                                                            R.string.vocab_collected_toast,
                                                            Toast.LENGTH_SHORT,
                                                        ).show()
                                                    }
                                                }
                                            }
                                        }
                                        else -> null
                                    }
                                    WordDetail(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .fillMaxHeight(0.88f)
                                            .navigationBarsPadding(),
                                        state = current,
                                        currentBookId = book.bookId,
                                        isCurrentContextSaved = isCurrentContextSaved,
                                        onToggleCurrentContext = toggleCurrentContext,
                                        isCollecting = isCollecting,
                                        onUnsaveWord = {
                                            confirmUnsaveWord = true
                                        },
                                        onToggleMastered = {
                                            vocabScope.launch {
                                                val next = !current.isMastered
                                                val ok = runCatching {
                                                    ReaderCoreHolder.engine().vocabSetMastered(current.lemma, next)
                                                }.getOrDefault(false)
                                                if (ok) {
                                                    CloudSyncActions.triggerVocabStatusSync(context)
                                                    viewModel.onVocabChanged()
                                                    if (!isPdf) {
                                                        webController.applyVocabMarks(
                                                            viewModel.currentVocabLexiconJson(),
                                                        )
                                                    }
                                                    vocabDetailReload += 1
                                                }
                                            }
                                        },
                                        onDeleteEntry = { entryId ->
                                            vocabScope.launch {
                                                val entryBookId = vocabDetailState?.entries
                                                    ?.firstOrNull { it.entryId == entryId }
                                                    ?.bookId
                                                val removed = runCatching {
                                                    ReaderCoreHolder.engine().vocabRemoveEntry(entryId)
                                                }.getOrDefault(false)
                                                if (removed) {
                                                    viewModel.onVocabChanged(listOfNotNull(entryBookId))
                                                    if (!isPdf) {
                                                        webController.applyVocabMarks(
                                                            viewModel.currentVocabLexiconJson(),
                                                        )
                                                    }
                                                    vocabDetailReload += 1
                                                    Toast.makeText(
                                                        context,
                                                        R.string.vocab_entry_deleted,
                                                        Toast.LENGTH_SHORT,
                                                    ).show()
                                                } else {
                                                    Toast.makeText(
                                                        context,
                                                        R.string.vocab_entry_delete_failed,
                                                        Toast.LENGTH_SHORT,
                                                    ).show()
                                                }
                                            }
                                        },
                                    )

                                    // Removing the word drops every source, so
                                    // it is confirmed first.
                                    if (confirmUnsaveWord) {
                                        AlertDialog(
                                            onDismissRequest = { confirmUnsaveWord = false },
                                            title = {
                                                Text(stringResource(R.string.vocab_unsave_confirm_title))
                                            },
                                            text = {
                                                Text(stringResource(R.string.vocab_unsave_confirm_body))
                                            },
                                            confirmButton = {
                                                TextButton(
                                                    onClick = {
                                                        confirmUnsaveWord = false
                                                        vocabScope.launch {
                                                            val current = vocabDetailState?.entries.orEmpty()
                                                            val affectedBooks = current
                                                                .map { it.bookId }
                                                                .filter { it.isNotBlank() }
                                                                .distinct()
                                                            val ok = current.all { entry ->
                                                                runCatching {
                                                                    ReaderCoreHolder.engine()
                                                                        .vocabRemoveEntry(entry.entryId)
                                                                }.getOrDefault(false)
                                                            }
                                                            if (ok) {
                                                                viewModel.onVocabChanged(affectedBooks)
                                                                if (!isPdf) {
                                                                    webController.applyVocabMarks(
                                                                        viewModel.currentVocabLexiconJson(),
                                                                    )
                                                                }
                                                                vocabDetailReload += 1
                                                                Toast.makeText(
                                                                    context,
                                                                    R.string.vocab_unsaved_toast,
                                                                    Toast.LENGTH_SHORT,
                                                                ).show()
                                                            }
                                                        }
                                                    },
                                                ) {
                                                    Text(stringResource(R.string.vocab_unsave_confirm_ok))
                                                }
                                            },
                                            dismissButton = {
                                                TextButton(onClick = { confirmUnsaveWord = false }) {
                                                    Text(stringResource(R.string.action_cancel))
                                                }
                                            },
                                        )
                                    }
                                }
                            }
                        } else if (state.quickHighlightMenu != null) {
                            val quickMenu = state.quickHighlightMenu!!
                            val gapPx = with(density) { 14.dp.roundToPx() }
                            val handleClearancePx = with(density) { 14.dp.roundToPx() }
                            val marginPx = with(density) { 8.dp.roundToPx() }
                            val barPos = computeSelectionPillOffset(
                                viewportW = viewportSize.width.coerceAtLeast(1),
                                viewportH = viewportSize.height.coerceAtLeast(1),
                                pillW = quickColorBarSize.width,
                                pillH = quickColorBarSize.height,
                                anchorNormX = quickMenu.anchorX,
                                selTopNormY = quickMenu.topY,
                                selBottomNormY = quickMenu.bottomY,
                                gapPx = gapPx,
                                handleClearancePx = handleClearancePx,
                                marginPx = marginPx,
                            )
                            Box(
                                modifier = Modifier
                                    .offset { IntOffset(barPos.first, barPos.second) }
                                    .onSizeChanged { quickColorBarSize = it }
                                    .graphicsLayer { alpha = if (quickColorBarSize.width > 0) 1f else 0f },
                            ) {
                                QuickHighlightColorBar(
                                    containerColor = surfaceHighColor,
                                    contentColor = fgColor,
                                    selectedColor = quickMenu.note.color,
                                    onSelectColor = viewModel::updateQuickHighlightColor,
                                    onDelete = viewModel::deleteQuickHighlight,
                                )
                            }
                        }
                        if (!isPdf) {
                            Box(
                                modifier = Modifier
                                    .fillMaxSize()
                                    .onSizeChanged { readerViewportSize = it },
                            ) {
                                state.footnotePopup?.let { popup ->
                                    InlineFootnotePopover(
                                        popup = popup,
                                        viewportSize = readerViewportSize,
                                        containerColor = surfaceHighColor,
                                        contentColor = fgColor,
                                        onDismiss = viewModel::dismissFootnote,
                                    )
                                }
                            }
                        }
                        state.translationCard?.let { card ->
                            TranslationCard(
                                card = card,
                                isOffline = state.isOffline,
                                viewportSize = viewportSize,
                                containerColor = surfaceHighColor,
                                contentColor = fgColor,
                                onSelectTargetLang = viewModel::translateChangingLang,
                                onCopy = { copyToClipboard(context, it) },
                                onRetry = viewModel::retryTranslation,
                                onDismiss = {
                                    viewModel.dismissTranslationCard()
                                    clearActiveSelection()
                                },
                            )
                        }
                    }

                    if (state.settings.showFooter) {
                        val leftFooterText = if (isPdf) {
                            val pdfChapRemaining = computePdfChapterRemainingPages(
                                pdfPageIndex = state.pdfPageIndex,
                                pdfPageCount = state.pdfPageCount,
                                currentTocIdx = currentTocIdx,
                                toc = tocRefs,
                            )
                            if (pdfChapRemaining != null) {
                                stringResource(R.string.reader_chapter_remaining_pages_fmt, pdfChapRemaining)
                            } else {
                                stringResource(
                                    R.string.reader_remaining_pages_fmt,
                                    (state.pageTotal - state.pageCurrent).coerceAtLeast(0),
                                )
                            }
                        } else {
                            val chapterRemaining = (state.chapterPageTotal - state.chapterPageCurrent).coerceAtLeast(0)
                            stringResource(R.string.reader_chapter_remaining_pages_fmt, chapterRemaining)
                        }
                        val rightFooterText = when {
                            isPdf && state.pageTotal > 0 -> "${state.pageCurrent} / ${state.pageTotal}"
                            !isPdf && state.isExactPaginationReady && state.pageTotal > 0 -> "${state.pageCurrent} / ${state.pageTotal}"
                            !isPdf -> "…"
                            else -> ""
                        }
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(start = 24.dp, end = 24.dp, top = 0.dp, bottom = 8.dp),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                text = leftFooterText,
                                color = chromeColor,
                                fontSize = state.settings.headerFooterFontSizeSp.sp,
                                lineHeight = (state.settings.headerFooterFontSizeSp * 1.2f).sp,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            if (rightFooterText.isNotBlank()) {
                                Spacer(Modifier.width(12.dp))
                                Text(
                                    text = rightFooterText,
                                    color = chromeColor,
                                    fontSize = state.settings.headerFooterFontSizeSp.sp,
                                    lineHeight = (state.settings.headerFooterFontSizeSp * 1.2f).sp,
                                    maxLines = 1,
                                )
                            }
                        }
                    }
                }

                AnimatedVisibility(
                    visible = state.showHud,
                    enter = fadeIn(),
                    exit = fadeOut(),
                    modifier = Modifier.fillMaxSize(),
                ) {
                    ReaderHudOverlay(
                        book = book,
                        state = state,
                        isPdf = isPdf,
                        isTtsActive = ttsState.active && ttsState.bookId == book.bookId,
                        barBgColor = barBgColor,
                        barFgColor = fgColor,
                        onBack = requestExitReader,
                        onToggleBookmark = viewModel::toggleBookmark,
                        onOpenSearch = { viewModel.setShowSearch(true) },
                        onOpenNotes = { viewModel.setShowNotes(true) },
                        onOpenToc = { viewModel.setShowToc(true) },
                        onOpenSettings = { viewModel.setShowSettings(true) },
                        onOpenTts = { if (!isPdf) showTts = true },
                        onUndoJump = {
                            pauseAutoFollowIfTtsActive()
                            viewModel.undoLastJump()
                        },
                        onDismissUndo = viewModel::dismissUndoJump,
                        onOpenPdfCrop = { viewModel.setShowPdfCropEditor(true) },
                    )
                }

                if (state.showSettings && dockSettings) {
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .clickable(
                                interactionSource = remember { MutableInteractionSource() },
                                indication = null,
                            ) { viewModel.setShowSettings(false) },
                    ) {
                        Box(
                            modifier = Modifier
                                .align(Alignment.CenterEnd)
                                .clickable(
                                    interactionSource = remember { MutableInteractionSource() },
                                    indication = null,
                                ) {},
                        ) {
                            ReaderSettingsPanel(
                                state = state,
                                isTabletDocked = true,
                                containerColor = barBgColor,
                                contentColor = fgColor,
                                onUpdateSettings = viewModel::updateSettings,
                                onTxtEncodingChange = viewModel::setTxtEncoding,
                                onTxtReindexRegex = viewModel::reindexTxtWithRegex,
                                onTogglePdfFitWidth = viewModel::togglePdfFitWidth,
                                onTogglePdfKeepCover = viewModel::togglePdfKeepCoverSpread,
                                onDismiss = { viewModel.setShowSettings(false) },
                            )
                        }
                    }
                }

                if (!isPdf && ttsState.active && ttsState.bookId == book.bookId) {
                    val activeSec = if (isPdf) state.pdfPageIndex else state.sectionIndex
                    val detached = !ttsState.autoFollow || ttsState.section != activeSec
                    val ttsBottomPadding by animateDpAsState(
                        targetValue = if (state.showHud) 86.dp else 32.dp,
                        label = "ttsFabBottomPadding",
                    )
                    TtsMiniBar(
                        ttsState = ttsState,
                        detachedFromReading = detached,
                        containerColor = barBgColor,
                        contentColor = fgColor,
                        onTogglePause = TtsPlayer::togglePause,
                        onLocateReadingPosition = locateTtsReadingPosition,
                        onStop = { TtsPlayer.stop(context) },
                        onOpenTtsPanel = { showTts = true },
                        modifier = Modifier
                            .align(Alignment.BottomStart)
                            .windowInsetsPadding(WindowInsets.safeDrawing)
                            .padding(start = 18.dp, bottom = ttsBottomPadding),
                    )
                }
            }
        }

        if (showTts && !isPdf) {
            TtsPanel(
                bookId = book.bookId,
                bookTitle = book.title,
                section = if (isPdf) state.pdfPageIndex else state.sectionIndex,
                containerColor = barBgColor,
                contentColor = fgColor,
                onStartFromCurrentPage = { ttsSettings ->
                    if (isPdf) {
                        TtsPlayer.start(context, book.bookId, book.title, state.pdfPageIndex, ttsSettings, null)
                    } else {
                        webController.getVisibleAnchorSnippet { snippet ->
                            TtsPlayer.start(
                                context,
                                book.bookId,
                                book.title,
                                state.sectionIndex,
                                ttsSettings,
                                snippet,
                            )
                        }
                    }
                },
                onLocateReadingPosition = {
                    showTts = false
                    locateTtsReadingPosition()
                },
                onDismiss = { showTts = false },
            )
        }

        if (state.showSettings && !dockSettings) {
            ReaderSettingsPanel(
                state = state,
                isTabletDocked = false,
                containerColor = barBgColor,
                contentColor = fgColor,
                onUpdateSettings = viewModel::updateSettings,
                onTxtEncodingChange = viewModel::setTxtEncoding,
                onTxtReindexRegex = viewModel::reindexTxtWithRegex,
                onTogglePdfFitWidth = viewModel::togglePdfFitWidth,
                onTogglePdfKeepCover = viewModel::togglePdfKeepCoverSpread,
                onDismiss = { viewModel.setShowSettings(false) },
            )
        }

        if (state.showToc) {
            ReaderTocSheet(
                toc = state.toc,
                currentTocIndex = currentTocIdx,
                isPdf = isPdf,
                containerColor = barBgColor,
                contentColor = fgColor,
                onSelect = {
                    pauseAutoFollowIfTtsActive()
                    viewModel.jumpToTocItem(it)
                },
                onDismiss = { viewModel.setShowToc(false) },
            )
        }

        if (state.showSearch) {
            ReaderSearchSheet(
                query = state.searchQuery,
                results = state.searchResults,
                isSearching = state.isSearching,
                isPdf = isPdf,
                toc = state.toc,
                format = state.book?.format ?: book.format,
                epubSpine = state.epubSpine,
                containerColor = barBgColor,
                contentColor = fgColor,
                onQueryChange = viewModel::runSearch,
                onSelectHit = {
                    pauseAutoFollowIfTtsActive()
                    viewModel.jumpToSearchHit(it)
                },
                onDismiss = { viewModel.setShowSearch(false) },
            )
        }

        if (state.showNotes) {
            ReaderNotesSheet(
                notes = state.notes,
                toc = state.toc,
                isPdf = isPdf,
                format = state.book?.format ?: book.format,
                epubSpine = state.epubSpine,
                containerColor = barBgColor,
                contentColor = fgColor,
                onJump = {
                    pauseAutoFollowIfTtsActive()
                    viewModel.jumpToNote(it)
                },
                onEdit = { note ->
                    viewModel.setShowNotes(false)
                    viewModel.onHighlightTap(note.noteId)
                },
                onDelete = viewModel::deleteNote,
                onAddPageNote = null,
                onDismiss = { viewModel.setShowNotes(false) },
            )
        }

        state.pendingNoteEdit?.let { (selectionPayload, existingNote, isNewPageNote) ->
            val isPageNote = isNewPageNote || (existingNote?.locator?.startsWith("page:") == true)
            val pageIdx = existingNote?.sectionIndex?.toInt() ?: state.pdfPageIndex
            NoteEditorDialog(
                quote = selectionPayload?.quote,
                existingNote = existingNote,
                isPageNote = isPageNote,
                defaultTitle = if (isPageNote) viewModel.defaultPdfPageNoteTitle(pageIdx) else null,
                defaultColor = state.defaultHighlightColor,
                onDismiss = viewModel::dismissNoteEditor,
                onSave = { title, color, style, body ->
                    if (existingNote != null) {
                        viewModel.updateExistingNote(existingNote, color, style, body, title = if (isPageNote) title else null)
                    } else if (isNewPageNote) {
                        viewModel.savePageNote(title, color, body)
                    } else if (selectionPayload != null) {
                        viewModel.saveSelectionHighlight(selectionPayload, color, style, body)
                    }
                },
                onDeleteExisting = existingNote?.let {
                    {
                        viewModel.deleteNote(it)
                        viewModel.dismissNoteEditor()
                    }
                },
            )
        }



        state.fullscreenImageUrl?.let { url ->
            EpubImageLightboxDialog(
                imageUrl = url,
                bookId = book.bookId,
                onDismiss = viewModel::dismissFullscreenImage,
            )
        }

        if (state.showPdfCropEditor && isPdf) {
            val activePdfCrop = state.pdfCropPaginated
            PdfCropEditorDialog(
                bookId = book.bookId,
                pageIndex = state.pdfPageIndex,
                isDarkInvert = palette.isDark,
                darkBgColor = bgColor,
                darkFgColor = fgColor,
                initialCrop = activePdfCrop,
                onApply = { nextCrop ->
                    viewModel.setActivePdfCrop(nextCrop)
                    viewModel.setShowPdfCropEditor(false)
                },
                onDismiss = { viewModel.setShowPdfCropEditor(false) },
            )
        }

        if (showTtsExitConfirm) {
            AlertDialog(
                onDismissRequest = { showTtsExitConfirm = false },
                title = { Text(stringResource(R.string.tts_exit_confirm_title)) },
                text = { Text(stringResource(R.string.tts_exit_confirm_body)) },
                confirmButton = {
                    Button(
                        onClick = {
                            showTtsExitConfirm = false
                            TtsPlayer.stop(context)
                            webController.commitPendingTransitionIfNeeded()
                            viewModel.flushProgress(
                                onSaved = latestOnLibraryRefreshNeeded,
                                onSynced = latestOnLibraryRefreshNeeded,
                            )
                            onBack()
                        },
                    ) {
                        Text(stringResource(R.string.tts_exit_confirm_action))
                    }
                },
                dismissButton = {
                    TextButton(onClick = { showTtsExitConfirm = false }) {
                        Text(stringResource(R.string.action_cancel))
                    }
                },
            )
        }
    }
}

@Composable
private fun TtsWaveformBars(
    isAnimating: Boolean,
    color: Color,
    modifier: Modifier = Modifier,
) {
    val staticHeights = remember { listOf(0.36f, 0.74f, 0.54f, 0.34f) }
    val heights: List<Float> = if (isAnimating) {
        val transition = rememberInfiniteTransition(label = "ttsWaveform")
        val durations = remember { listOf(520, 440, 580, 470) }
        val offsets = remember { listOf(0, 140, 260, 90) }
        List(4) { idx ->
            val v by transition.animateFloat(
                initialValue = 0.24f,
                targetValue = 0.96f,
                animationSpec = infiniteRepeatable(
                    animation = tween(durationMillis = durations[idx], easing = LinearEasing),
                    repeatMode = RepeatMode.Reverse,
                    initialStartOffset = StartOffset(offsets[idx]),
                ),
                label = "ttsBar$idx",
            )
            v
        }
    } else {
        staticHeights
    }

    Row(
        modifier = modifier.size(18.dp),
        horizontalArrangement = Arrangement.spacedBy(2.5.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        heights.forEach { frac ->
            Box(
                modifier = Modifier
                    .width(2.5.dp)
                    .height((18f * frac).coerceAtLeast(4f).dp)
                    .background(color, CircleShape),
            )
        }
    }
}

@Composable
private fun TtsMiniBar(
    ttsState: TtsState,
    detachedFromReading: Boolean,
    containerColor: Color,
    contentColor: Color,
    onTogglePause: () -> Unit,
    onLocateReadingPosition: () -> Unit,
    onStop: () -> Unit,
    onOpenTtsPanel: () -> Unit,
    modifier: Modifier = Modifier,
) {
    var menuExpanded by remember { mutableStateOf(false) }

    Box(modifier = modifier) {
        Surface(
            onClick = { menuExpanded = true },
            modifier = Modifier.size(46.dp),
            color = containerColor,
            contentColor = contentColor,
            shape = CircleShape,
            border = BorderStroke(0.75.dp, contentColor.copy(alpha = 0.14f)),
            tonalElevation = 6.dp,
            shadowElevation = 6.dp,
        ) {
            Box(contentAlignment = Alignment.Center) {
                if (ttsState.preparing) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(20.dp),
                        strokeWidth = 2.dp,
                        color = contentColor,
                    )
                } else {
                    TtsWaveformBars(
                        isAnimating = ttsState.playing,
                        color = contentColor,
                    )
                }
            }
        }
        if (detachedFromReading) {
            Box(
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .padding(top = 2.dp, end = 2.dp)
                    .size(9.dp)
                    .background(Color(0xFF007AFF), CircleShape),
            )
        }

        DropdownMenu(
            expanded = menuExpanded,
            onDismissRequest = { menuExpanded = false },
            containerColor = containerColor,
        ) {
            DropdownMenuItem(
                text = {
                    Text(
                        text = stringResource(if (ttsState.playing) R.string.tts_pause else R.string.tts_resume),
                        color = contentColor,
                    )
                },
                leadingIcon = {
                    Icon(
                        imageVector = if (ttsState.playing) Icons.Outlined.Pause else Icons.Outlined.PlayArrow,
                        contentDescription = null,
                        tint = contentColor,
                    )
                },
                onClick = {
                    menuExpanded = false
                    onTogglePause()
                },
            )
            DropdownMenuItem(
                text = {
                    Text(
                        text = stringResource(R.string.tts_locate_reading),
                        color = contentColor,
                    )
                },
                leadingIcon = {
                    Icon(
                        imageVector = Icons.Outlined.MyLocation,
                        contentDescription = null,
                        tint = contentColor,
                    )
                },
                onClick = {
                    menuExpanded = false
                    onLocateReadingPosition()
                },
            )
            HorizontalDivider(color = contentColor.copy(alpha = 0.12f))
            DropdownMenuItem(
                text = {
                    Text(
                        text = stringResource(R.string.tts_open_settings),
                        color = contentColor,
                    )
                },
                leadingIcon = {
                    Icon(
                        imageVector = Icons.Outlined.Tune,
                        contentDescription = null,
                        tint = contentColor,
                    )
                },
                onClick = {
                    menuExpanded = false
                    onOpenTtsPanel()
                },
            )
            DropdownMenuItem(
                text = {
                    Text(
                        text = stringResource(R.string.tts_stop),
                        color = MaterialTheme.colorScheme.error,
                    )
                },
                leadingIcon = {
                    Icon(
                        imageVector = Icons.Outlined.Stop,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.error,
                    )
                },
                onClick = {
                    menuExpanded = false
                    onStop()
                },
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ReaderHudOverlay(
    book: BookSummaryDto,
    state: ReaderUiState,
    isPdf: Boolean,
    isTtsActive: Boolean,
    barBgColor: Color,
    barFgColor: Color,
    onBack: () -> Unit,
    onToggleBookmark: () -> Unit,
    onOpenSearch: () -> Unit,
    onOpenNotes: () -> Unit,
    onOpenToc: () -> Unit,
    onOpenSettings: () -> Unit,
    onOpenTts: () -> Unit,
    onUndoJump: () -> Unit,
    onDismissUndo: () -> Unit,
    onOpenPdfCrop: () -> Unit,
) {
    val isBookmarked = state.notes.any {
        val sec = if (isPdf) state.pdfPageIndex.toUInt() else state.sectionIndex.toUInt()
        it.noteType == "bookmark" && it.sectionIndex == sec && it.locator == state.currentLocator
    }

    Column(
        modifier = Modifier.fillMaxSize(),
    ) {
        Surface(
            color = barBgColor,
            contentColor = barFgColor,
            shadowElevation = 2.dp,
        ) {
            Column {
                TopAppBar(
                    colors = TopAppBarDefaults.topAppBarColors(
                        containerColor = barBgColor,
                        titleContentColor = barFgColor,
                        navigationIconContentColor = barFgColor,
                        actionIconContentColor = barFgColor,
                    ),
                    navigationIcon = {
                        IconButton(onClick = onBack) {
                            Icon(
                                Icons.AutoMirrored.Outlined.ArrowBack,
                                contentDescription = stringResource(R.string.reader_back_to_library),
                            )
                        }
                    },
                    title = {
                        Text(
                            text = book.title,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            fontWeight = FontWeight.SemiBold,
                        )
                    },
                    actions = {
                        IconButton(onClick = onToggleBookmark) {
                            Icon(
                                imageVector = if (isBookmarked) Icons.Outlined.Bookmark else Icons.Outlined.BookmarkBorder,
                                contentDescription = stringResource(
                                    if (isBookmarked) R.string.reader_hud_bookmark_remove else R.string.reader_hud_bookmark_add,
                                ),
                            )
                        }
                        IconButton(onClick = onOpenSearch) {
                            Icon(Icons.Outlined.Search, contentDescription = stringResource(R.string.reader_hud_search))
                        }
                        if (!isPdf) {
                            IconButton(onClick = onOpenTts) {
                                Box(
                                    modifier = Modifier
                                        .size(34.dp)
                                        .background(
                                            color = if (isTtsActive) barFgColor.copy(alpha = 0.14f) else Color.Transparent,
                                            shape = CircleShape,
                                        ),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Icon(
                                        imageVector = if (isTtsActive) Icons.Outlined.GraphicEq else Icons.AutoMirrored.Outlined.VolumeUp,
                                        contentDescription = stringResource(R.string.reader_hud_tts),
                                    )
                                }
                            }
                        }
                        if (isPdf) {
                            val activePdfCrop = state.pdfCropPaginated
                            IconButton(onClick = onOpenPdfCrop) {
                                Icon(
                                    Icons.Outlined.Crop,
                                    contentDescription = stringResource(R.string.reader_pdf_crop_title),
                                    tint = if (!activePdfCrop.isEmpty) MaterialTheme.colorScheme.primary else barFgColor,
                                )
                            }
                        }
                    },
                )
                HorizontalDivider(color = barFgColor.copy(alpha = 0.12f))
            }
        }

        // Leave the center area non-clickable so swipes and left/right tap paging still work while HUD is shown.
        Spacer(modifier = Modifier.weight(1f))

        Surface(
            color = barBgColor,
            contentColor = barFgColor,
            shadowElevation = 4.dp,
        ) {
            Column {
                HorizontalDivider(color = barFgColor.copy(alpha = 0.12f))
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom + WindowInsetsSides.Horizontal))
                        .padding(horizontal = 16.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    state.undoSnapshot?.let { snap ->
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            AssistChip(
                                onClick = onUndoJump,
                                leadingIcon = { Icon(Icons.AutoMirrored.Outlined.Undo, contentDescription = null) },
                                label = { Text(stringResource(R.string.reader_return_undo_fmt, snap.label)) },
                            )
                            TextButton(onClick = onDismissUndo) {
                                Text(stringResource(R.string.reader_dismiss), style = MaterialTheme.typography.labelSmall)
                            }
                        }
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceEvenly,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        IconButton(onClick = onOpenToc) {
                            Icon(
                                Icons.AutoMirrored.Outlined.FormatListBulleted,
                                contentDescription = stringResource(R.string.reader_hud_toc),
                            )
                        }
                        IconButton(onClick = onOpenNotes) {
                            Icon(
                                Icons.Outlined.EditNote,
                                contentDescription = stringResource(R.string.reader_hud_notes),
                            )
                        }
                        IconButton(onClick = onOpenSettings) {
                            Icon(
                                Icons.Outlined.Tune,
                                contentDescription = stringResource(R.string.reader_hud_settings),
                            )
                        }
                    }
                }
            }
        }
    }
}

private fun currentSectionTitle(state: ReaderUiState, currentTocIdx: Int): String {
    if (state.book == null) return ""
    return state.toc.getOrNull(currentTocIdx)?.title?.trim().orEmpty()
}



private fun copyToClipboard(context: Context, text: String) {
    val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
    cm.setPrimaryClip(ClipData.newPlainText("Reader", text))
}
