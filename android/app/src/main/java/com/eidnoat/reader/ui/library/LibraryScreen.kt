package com.eidnoat.reader.ui.library

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.util.LruCache
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContract
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.VisibilityThreshold
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.isImeVisible
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.ExpandLess
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material.icons.outlined.FolderOpen
import androidx.compose.material.icons.outlined.Menu
import androidx.compose.material.icons.outlined.SaveAlt
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.SwapVert
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.DrawerValue
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalDrawerSheet
import androidx.compose.material3.ModalNavigationDrawer
import androidx.compose.material3.NavigationDrawerItem
import androidx.compose.material3.NavigationDrawerItemDefaults
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.rememberDrawerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.ImageShader
import androidx.compose.ui.graphics.ShaderBrush
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.platform.ViewConfiguration
import androidx.compose.ui.res.imageResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import com.eidnoat.reader.R
import com.eidnoat.reader.ui.adaptive.DeviceLayoutClass
import com.eidnoat.reader.ui.adaptive.isTabletLike
import com.eidnoat.reader.ui.adaptive.libraryGridMinCellDp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.BookExportInfoDto
import uniffi.reader_ffi.BookSummaryDto

private class CreateBookDocumentContract : ActivityResultContract<BookExportInfoDto, Uri?>() {
    override fun createIntent(context: Context, input: BookExportInfoDto): Intent =
        Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = input.mimeType
            putExtra(Intent.EXTRA_TITLE, input.suggestedFilename)
        }

    override fun parseResult(resultCode: Int, intent: Intent?): Uri? =
        if (resultCode == Activity.RESULT_OK) intent?.data else null
}

private val SORT_OPTIONS = listOf(
    "updated_desc" to R.string.sort_updated_desc,
    "created_desc" to R.string.sort_created_desc,
    "title_asc" to R.string.sort_title_asc,
    "author_asc" to R.string.sort_author_asc,
)

private val IMPORT_MIME_TYPES = arrayOf(
    "text/plain",
    "application/epub+zip",
    "application/pdf",
)

/** Destructive red that stays legible in both light and dark themes. */
private val DestructiveRed = Color(0xFFFF453A)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LibraryScreen(
    modifier: Modifier = Modifier,
    contentPadding: PaddingValues = PaddingValues(),
    layoutClass: DeviceLayoutClass,
    incomingUri: Uri? = null,
    onIncomingUriConsumed: () -> Unit = {},
    onOpenBook: (BookSummaryDto, Rect?) -> Unit = { _, _ -> },
    onOpenSettings: () -> Unit = {},
    refreshSignal: Int = 0,
    viewModel: LibraryViewModel = viewModel(),
) {
    val state by viewModel.uiState.collectAsState()
    val context = LocalContext.current
    val snackbarHostState = remember { SnackbarHostState() }

    val importLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenMultipleDocuments(),
    ) { uris ->
        if (uris.isNotEmpty()) {
            viewModel.importUris(context, uris)
        }
    }

    val exportLauncher = rememberLauncherForActivityResult(
        contract = CreateBookDocumentContract(),
    ) { uri ->
        viewModel.completeBookExport(context, uri)
    }

    LaunchedEffect(state.pendingExport) {
        val pending = state.pendingExport ?: return@LaunchedEffect
        exportLauncher.launch(pending)
    }

    LaunchedEffect(refreshSignal) {
        if (refreshSignal > 0) {
            viewModel.refreshLibrary(applyRemoteShelfState = true)
        }
    }

    LaunchedEffect(incomingUri) {
        if (incomingUri != null) {
            viewModel.importUris(context, listOf(incomingUri))
            onIncomingUriConsumed()
        }
    }

    LaunchedEffect(state.snackbarMessage) {
        val msg = state.snackbarMessage ?: return@LaunchedEffect
        snackbarHostState.currentSnackbarData?.dismiss()
        try {
            snackbarHostState.showSnackbar(msg)
        } finally {
            viewModel.clearSnackbar(msg)
        }
    }

    val splitPreviewBook = if (layoutClass == DeviceLayoutClass.TabletExpanded) state.previewBook else null
    val horizontalPad = if (layoutClass.isTabletLike()) 24.dp else 14.dp
    val topPad = if (layoutClass.isTabletLike()) 12.dp else 8.dp
    val drawerState = rememberDrawerState(DrawerValue.Closed)
    val coroutineScope = rememberCoroutineScope()

    BackHandler(enabled = drawerState.isOpen) {
        coroutineScope.launch { drawerState.close() }
    }

    ModalNavigationDrawer(
        drawerState = drawerState,
        drawerContent = {
            LibraryNavigationDrawerSheet(
                sortMode = state.sortMode,
                groups = state.groups,
                allBookCount = state.allBookCount,
                ungroupedCount = state.ungroupedCount,
                groupCounts = state.groupCounts,
                selectedGroup = state.groupFilter,
                ungroupedSelected = state.ungroupedFilter,
                onGroupSelected = { grp ->
                    viewModel.onGroupFilterSelected(grp)
                    coroutineScope.launch { drawerState.close() }
                },
                onUngroupedSelected = {
                    viewModel.onUngroupedFilterSelected()
                    coroutineScope.launch { drawerState.close() }
                },
                onSortSelected = { mode ->
                    viewModel.onSortModeChanged(mode)
                    coroutineScope.launch { drawerState.close() }
                },
                onAddBooks = {
                    coroutineScope.launch { drawerState.close() }
                    importLauncher.launch(IMPORT_MIME_TYPES)
                },
                onOpenSettings = {
                    coroutineScope.launch { drawerState.close() }
                    onOpenSettings()
                },
            )
        },
    ) {
        Box(modifier = Modifier.fillMaxSize()) {
            BookshelfBackdrop(firstBook = state.books.firstOrNull())
            // Drop the bottom system-bar inset so the shelf reaches the bottom edge and
            // books scroll beneath it; the other insets still apply.
            Box(
                modifier = modifier
                    .fillMaxSize()
                    .padding(
                        start = contentPadding.calculateStartPadding(LocalLayoutDirection.current),
                        top = contentPadding.calculateTopPadding(),
                        end = contentPadding.calculateEndPadding(LocalLayoutDirection.current),
                        bottom = 0.dp,
                    )
                    .imePadding(),
            ) {
            Row(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(horizontal = horizontalPad)
                    .padding(top = topPad),
                horizontalArrangement = Arrangement.spacedBy(16.dp),
            ) {
                Column(
                    modifier = Modifier
                        .weight(if (splitPreviewBook != null) 0.65f else 1f)
                        .fillMaxSize(),
                ) {
                    if (state.isImporting || (state.isSyncing && !state.isRefreshing)) {
                        LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
                        Spacer(Modifier.height(6.dp))
                    }

                    LibrarySearchField(
                        query = state.searchQuery,
                        onQueryChange = viewModel::onSearchQueryChanged,
                        onMenuClick = { coroutineScope.launch { drawerState.open() } },
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Spacer(Modifier.height(10.dp))
                PullToRefreshBox(
                    isRefreshing = state.isRefreshing,
                    onRefresh = { viewModel.pullToRefresh(context) },
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth(),
                ) {
                    if (state.books.isEmpty() && !state.isLoading) {
                        Box(
                            modifier = Modifier
                                .fillMaxSize()
                                .verticalScroll(rememberScrollState())
                                .padding(top = 12.dp),
                        ) {
                            EmptyLibraryState(
                                hasActiveFilter = state.searchQuery.isNotBlank() ||
                                    state.groupFilter != null,
                                onImportClick = { importLauncher.launch(IMPORT_MIME_TYPES) },
                            )
                        }
                    } else {
                        val gridState = rememberLazyGridState()
                        val itemPlacementSpec = remember {
                            spring(
                                dampingRatio = 0.84f,
                                stiffness = Spring.StiffnessMediumLow,
                                visibilityThreshold = IntOffset.VisibilityThreshold,
                            )
                        }
                        val isTabletGrid = layoutClass != com.eidnoat.reader.ui.adaptive.DeviceLayoutClass.PhoneCompact
                        val rowSpacing = if (isTabletGrid) 26.dp else 20.dp
                        val captionGap = if (isTabletGrid) 10.dp else 8.dp
                        val bottomInset = contentPadding.calculateBottomPadding()
                        LazyVerticalGrid(
                            state = gridState,
                            columns = GridCells.Adaptive(minSize = layoutClass.libraryGridMinCellDp().dp),
                            contentPadding = PaddingValues(
                                start = 4.dp,
                                end = 4.dp,
                                top = 0.dp,
                                bottom = bottomInset + 16.dp,
                            ),
                            horizontalArrangement = Arrangement.spacedBy(if (isTabletGrid) 22.dp else 16.dp),
                            verticalArrangement = Arrangement.spacedBy(rowSpacing),
                            modifier = Modifier
                                .fillMaxSize()
                                .bookshelfEdgeFade(
                                    topFade = 12.dp,
                                    bottomFade = (bottomInset + 20.dp).coerceAtLeast(28.dp),
                                ),
                        ) {
                            // Fixed top anchor prevents LazyGridState from scroll-anchoring onto a
                            // moved first book and cancelling Modifier.animateItem() when a book
                            // glides to slot 0 after closing the reader.
                            item(key = "__top_anchor__", span = { GridItemSpan(maxLineSpan) }) {
                                Box(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(top = 6.dp)
                                        .layout { measurable, constraints ->
                                            val placeable = measurable.measure(constraints)
                                            val trimPx = (rowSpacing - captionGap).roundToPx()
                                            layout(
                                                placeable.width,
                                                (placeable.height - trimPx).coerceAtLeast(0),
                                            ) {
                                                placeable.placeRelative(0, 0)
                                            }
                                        },
                                ) {
                                    ShelfCaption(
                                        name = state.groupFilter
                                            ?: if (state.ungroupedFilter) {
                                                stringResource(R.string.filter_ungrouped)
                                            } else {
                                                stringResource(R.string.filter_all)
                                            },
                                        count = state.books.size,
                                    )
                                }
                            }
                            items(state.books, key = { it.bookId }) { book ->
                                BookGridItem(
                                    book = book,
                                    onOpen = { bounds -> onOpenBook(book, bounds) },
                                    onDetails = { viewModel.openPreview(book) },
                                    onExport = { viewModel.requestExportBook(context, book) },
                                    onDelete = { viewModel.startDeleteBook(book) },
                                    modifier = Modifier.animateItem(placementSpec = itemPlacementSpec),
                                )
                            }
                        }
                    }
                }
            }

            if (splitPreviewBook != null) {
                BookDetailSidePane(
                    book = splitPreviewBook,
                    onOpen = { onOpenBook(splitPreviewBook, null) },
                    onEdit = { viewModel.startEditBook(splitPreviewBook) },
                    onDismiss = viewModel::dismissPreview,
                    modifier = Modifier.weight(0.35f),
                )
            }
        }

        SnackbarHost(
            hostState = snackbarHostState,
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .padding(horizontal = 16.dp, vertical = 12.dp),
        )
        }
        }
    }

    state.editingBook?.let { book ->
        EditBookMetaDialog(
            book = book,
            existingGroups = state.groups,
            onPickCover = { uri -> viewModel.updateCover(context, book.bookId, uri) },
            onDismiss = viewModel::dismissEditBook,
            onSave = { title, author, description, group ->
                viewModel.saveBookMetadata(book.bookId, title, author, description, group)
            },
        )
    }

    state.deletingBook?.let { book ->
        DeleteBookDialog(
            book = book,
            showDeleteCloudOption = state.cloudSyncEnabled,
            onDismiss = viewModel::dismissDeleteBook,
            onConfirm = { deleteLocal, deleteCloud ->
                viewModel.confirmDeleteBook(context, book, deleteLocal, deleteCloud)
            },
        )
    }

    if (layoutClass != DeviceLayoutClass.TabletExpanded) {
        state.previewBook?.let { book ->
            BookPreviewSheet(
                book = book,
                onOpen = { onOpenBook(book, null) },
                onEdit = { viewModel.startEditBook(book) },
                onDismiss = viewModel::dismissPreview,
            )
        }
    }

    state.downloadingBook?.let { dlBook ->
        CloudDownloadProgressDialog(
            book = dlBook,
            downloadBytes = state.downloadBytes,
            downloadTotalBytes = state.downloadTotalBytes,
            onCancel = viewModel::cancelExportDownload,
        )
    }
}

private object CoverGlowColorCache {
    private val cache = LruCache<String, Int>(24)

    fun sampleRgb(path: String): Int? {
        cache.get(path)?.let { return it }
        val opts = BitmapFactory.Options().apply { inSampleSize = 16 }
        val bmp = BitmapFactory.decodeFile(path, opts) ?: return null
        return try {
            val tiny = Bitmap.createScaledBitmap(bmp, 1, 1, true)
            val px = tiny.getPixel(0, 0)
            if (tiny !== bmp) tiny.recycle()
            cache.put(path, px)
            px
        } finally {
            bmp.recycle()
        }
    }
}

@Composable
private fun BookshelfBackdrop(firstBook: BookSummaryDto?) {
    val isDark = isSystemInDarkTheme()
    val defaultGlow = if (isDark) Color(0xFF708094) else Color(0xFFC2AB8A)
    var sampledColor by remember { mutableStateOf<Color?>(null) }

    LaunchedEffect(firstBook?.bookId, firstBook?.coverPath) {
        val path = firstBook?.coverPath?.takeIf { it.isNotBlank() }
        if (path == null) {
            sampledColor = null
            return@LaunchedEffect
        }
        val px = withContext(Dispatchers.IO) {
            runCatching { CoverGlowColorCache.sampleRgb(path) }.getOrNull()
        }
        sampledColor = px?.let { raw ->
            val base = Color(raw)
            if (isDark && base.luminance() < 0.25f) {
                val boost = 0.32f - base.luminance()
                Color(
                    red = (base.red + boost).coerceIn(0f, 1f),
                    green = (base.green + boost).coerceIn(0f, 1f),
                    blue = (base.blue + boost).coerceIn(0f, 1f),
                    alpha = 1f,
                )
            } else {
                base
            }
        }
    }

    val targetGlow = sampledColor ?: defaultGlow
    val animatedGlow by animateColorAsState(
        targetValue = targetGlow,
        animationSpec = tween(durationMillis = 450),
        label = "bookshelfAmbientGlow",
    )

    val topBg = if (isDark) Color(0xFF1A1917) else Color(0xFFF8F6F1)
    val bottomBg = if (isDark) Color(0xFF111110) else Color(0xFFEFECE4)
    val paperBitmap: ImageBitmap = ImageBitmap.imageResource(R.drawable.tex_paper_warm)
    val paperBrush = remember(paperBitmap) {
        ShaderBrush(ImageShader(paperBitmap, TileMode.Repeated, TileMode.Repeated))
    }

    Canvas(modifier = Modifier.fillMaxSize()) {
        drawRect(brush = Brush.verticalGradient(colors = listOf(topBg, bottomBg)))
        drawRect(brush = paperBrush, alpha = if (isDark) 0.035f else 0.085f)
        val radius = maxOf(size.width, size.height) * 0.65f
        drawRect(
            brush = Brush.radialGradient(
                colors = listOf(
                    animatedGlow.copy(alpha = if (isDark) 0.20f else 0.14f),
                    animatedGlow.copy(alpha = if (isDark) 0.06f else 0.04f),
                    Color.Transparent,
                ),
                center = Offset(size.width * 0.5f, size.height * 0.08f),
                radius = radius.coerceAtLeast(180f),
            ),
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun LibrarySearchField(
    query: String,
    onQueryChange: (String) -> Unit,
    onMenuClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val focusRequester = remember { FocusRequester() }
    val keyboardController = LocalSoftwareKeyboardController.current
    val focusManager = LocalFocusManager.current
    // The app runs edge-to-edge, so the IME can be dismissed without the field losing
    // focus. Clear focus once the keyboard is gone so the box never keeps its focused state.
    val imeVisible = WindowInsets.isImeVisible
    LaunchedEffect(imeVisible) {
        if (!imeVisible) focusManager.clearFocus(force = true)
    }
    // Slightly raised tint of the backdrop, so the field blends in instead of reading
    // as a separate panel.
    val searchFieldColor = if (isSystemInDarkTheme()) Color(0xFF242220) else Color(0xFFEFEBE1)
    OutlinedTextField(
        value = query,
        onValueChange = onQueryChange,
        keyboardActions = KeyboardActions(onSearch = { focusManager.clearFocus() }),
        placeholder = {
            Text(
                text = stringResource(R.string.library_search_placeholder),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        },
        singleLine = true,
        shape = RoundedCornerShape(28.dp),
        // Match the bookshelf backdrop so the field doesn't sit on a visibly different panel.
        colors = OutlinedTextFieldDefaults.colors(
            focusedContainerColor = searchFieldColor,
            unfocusedContainerColor = searchFieldColor,
            focusedBorderColor = MaterialTheme.colorScheme.outline.copy(alpha = 0.55f),
            unfocusedBorderColor = MaterialTheme.colorScheme.outline.copy(alpha = 0.35f),
        ),
        leadingIcon = {
            IconButton(onClick = onMenuClick) {
                Icon(
                    imageVector = Icons.Outlined.Menu,
                    contentDescription = stringResource(R.string.library_open_menu),
                )
            }
        },
        trailingIcon = {
            if (query.isNotEmpty()) {
                IconButton(onClick = { onQueryChange("") }) {
                    Icon(
                        imageVector = Icons.Outlined.Close,
                        contentDescription = stringResource(R.string.library_clear_search),
                    )
                }
            } else {
                IconButton(
                    onClick = {
                        focusRequester.requestFocus()
                        keyboardController?.show()
                    },
                ) {
                    Icon(
                        imageVector = Icons.Outlined.Search,
                        contentDescription = stringResource(R.string.library_search_action),
                    )
                }
            }
        },
        modifier = modifier.focusRequester(focusRequester),
    )
}

/** Checkmark used by the expanded sub-menus, sized to match the smaller sub-menu text. */
@Composable
private fun SubMenuCheckIcon() {
    Icon(
        imageVector = Icons.Outlined.Check,
        contentDescription = null,
        modifier = Modifier.size(18.dp),
    )
}

/** Secondary shelf label rendered as "Name(count)" under the shelf filter group. */
@Composable
private fun ShelfLabel(
    name: String,
    count: Int,
    isSelected: Boolean,
) {
    Text(
        text = "$name($count)",
        style = MaterialTheme.typography.bodyMedium,
        fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Normal,
        maxLines = 1,
        overflow = TextOverflow.Ellipsis,
    )
}

@Composable
private fun LibraryNavigationDrawerSheet(
    sortMode: String,
    groups: List<String>,
    allBookCount: Int,
    ungroupedCount: Int,
    groupCounts: Map<String, Int>,
    selectedGroup: String?,
    ungroupedSelected: Boolean,
    onGroupSelected: (String?) -> Unit,
    onUngroupedSelected: () -> Unit,
    onSortSelected: (String) -> Unit,
    onAddBooks: () -> Unit,
    onOpenSettings: () -> Unit,
) {
    var groupExpanded by remember { mutableStateOf(false) }
    var sortExpanded by remember { mutableStateOf(false) }
    val currentSortLabel = SORT_OPTIONS.firstOrNull { it.first == sortMode }?.second
        ?.let { stringResource(it) } ?: ""

    ModalDrawerSheet(
        modifier = Modifier.widthIn(max = 320.dp),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(vertical = 12.dp),
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 24.dp, vertical = 16.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(
                    imageVector = Icons.AutoMirrored.Outlined.MenuBook,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.size(28.dp),
                )
                Spacer(Modifier.width(14.dp))
                Text(
                    text = stringResource(R.string.app_name),
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.SemiBold,
                )
            }

            HorizontalDivider(modifier = Modifier.padding(bottom = 12.dp))

            NavigationDrawerItem(
                icon = {
                    Icon(
                        imageVector = if (selectedGroup != null) Icons.Filled.Folder else Icons.Outlined.FolderOpen,
                        contentDescription = null,
                    )
                },
                label = {
                    Column {
                        Text(
                            text = stringResource(R.string.library_shelf_filter_desc),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            text = selectedGroup
                                ?: if (ungroupedSelected) {
                                    stringResource(R.string.filter_ungrouped)
                                } else {
                                    stringResource(R.string.filter_all)
                                },
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                },
                badge = {
                    Icon(
                        imageVector = if (groupExpanded) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                        contentDescription = null,
                    )
                },
                selected = false,
                onClick = { groupExpanded = !groupExpanded },
                modifier = Modifier.padding(NavigationDrawerItemDefaults.ItemPadding),
            )

            AnimatedVisibility(visible = groupExpanded) {
                Column(modifier = Modifier.padding(start = 16.dp)) {
                    val allSelected = selectedGroup == null && !ungroupedSelected
                    NavigationDrawerItem(
                        label = {
                            ShelfLabel(
                                name = stringResource(R.string.filter_all),
                                count = allBookCount,
                                isSelected = allSelected,
                            )
                        },
                        badge = if (allSelected) {
                            { SubMenuCheckIcon() }
                        } else {
                            null
                        },
                        selected = allSelected,
                        onClick = { onGroupSelected(null) },
                        modifier = Modifier.padding(NavigationDrawerItemDefaults.ItemPadding),
                    )
                    groups.forEach { grp ->
                        val isSelected = !ungroupedSelected && selectedGroup == grp
                        NavigationDrawerItem(
                            label = {
                                ShelfLabel(
                                    name = grp,
                                    count = groupCounts[grp] ?: 0,
                                    isSelected = isSelected,
                                )
                            },
                            badge = if (isSelected) {
                                { SubMenuCheckIcon() }
                            } else {
                                null
                            },
                            selected = isSelected,
                            onClick = { onGroupSelected(grp) },
                            modifier = Modifier.padding(NavigationDrawerItemDefaults.ItemPadding),
                        )
                    }
                    NavigationDrawerItem(
                        label = {
                            ShelfLabel(
                                name = stringResource(R.string.filter_ungrouped),
                                count = ungroupedCount,
                                isSelected = ungroupedSelected,
                            )
                        },
                        badge = if (ungroupedSelected) {
                            { SubMenuCheckIcon() }
                        } else {
                            null
                        },
                        selected = ungroupedSelected,
                        onClick = onUngroupedSelected,
                        modifier = Modifier.padding(NavigationDrawerItemDefaults.ItemPadding),
                    )
                }
            }

            NavigationDrawerItem(
                icon = {
                    Icon(
                        imageVector = Icons.Outlined.SwapVert,
                        contentDescription = null,
                    )
                },
                label = {
                    Column {
                        Text(
                            text = stringResource(R.string.library_sort),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            text = currentSortLabel,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                },
                badge = {
                    Icon(
                        imageVector = if (sortExpanded) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                        contentDescription = null,
                    )
                },
                selected = false,
                onClick = { sortExpanded = !sortExpanded },
                modifier = Modifier.padding(NavigationDrawerItemDefaults.ItemPadding),
            )

            AnimatedVisibility(visible = sortExpanded) {
                Column(modifier = Modifier.padding(start = 16.dp)) {
                    SORT_OPTIONS.forEach { (key, labelRes) ->
                        val isSelected = sortMode == key
                        NavigationDrawerItem(
                            label = {
                                Text(
                                    text = stringResource(labelRes),
                                    style = MaterialTheme.typography.bodyMedium,
                                    fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Normal,
                                )
                            },
                            badge = if (isSelected) {
                                { SubMenuCheckIcon() }
                            } else {
                                null
                            },
                            selected = isSelected,
                            onClick = { onSortSelected(key) },
                            modifier = Modifier.padding(NavigationDrawerItemDefaults.ItemPadding),
                        )
                    }
                }
            }

            NavigationDrawerItem(
                icon = {
                    Icon(
                        imageVector = Icons.Outlined.Add,
                        contentDescription = null,
                    )
                },
                label = { Text(stringResource(R.string.library_add_books)) },
                selected = false,
                onClick = onAddBooks,
                modifier = Modifier.padding(NavigationDrawerItemDefaults.ItemPadding),
            )

            NavigationDrawerItem(
                icon = {
                    Icon(
                        imageVector = Icons.Outlined.Settings,
                        contentDescription = null,
                    )
                },
                label = { Text(stringResource(R.string.nav_settings)) },
                selected = false,
                onClick = onOpenSettings,
                modifier = Modifier.padding(NavigationDrawerItemDefaults.ItemPadding),
            )
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun BookGridItem(
    book: BookSummaryDto,
    onOpen: (Rect?) -> Unit,
    onDetails: () -> Unit,
    onExport: () -> Unit,
    onDelete: () -> Unit,
    modifier: Modifier = Modifier,
) {
    var coverBounds by remember(book.bookId) { mutableStateOf<Rect?>(null) }
    var menuExpanded by remember(book.bookId) { mutableStateOf(false) }
    val haptic = LocalHapticFeedback.current
    val baseConfig = LocalViewConfiguration.current
    val longPressConfig = remember(baseConfig) {
        object : ViewConfiguration by baseConfig {
            override val longPressTimeoutMillis: Long
                get() = maxOf(baseConfig.longPressTimeoutMillis, 580L)
        }
    }
    val interactionSource = remember(book.bookId) { MutableInteractionSource() }
    val isPressed by interactionSource.collectIsPressedAsState()
    val pressScale by animateFloatAsState(
        targetValue = if (isPressed) 0.97f else 1f,
        animationSpec = tween(durationMillis = 140),
        label = "bookCardPressScale",
    )
    val pressRotationY by animateFloatAsState(
        targetValue = if (isPressed) -6.5f else 0f,
        animationSpec = tween(durationMillis = 150),
        label = "bookCardPressTilt",
    )

    CompositionLocalProvider(LocalViewConfiguration provides longPressConfig) {
        val isDark = isSystemInDarkTheme()
        Card(
            colors = CardDefaults.cardColors(containerColor = Color.Transparent),
            elevation = CardDefaults.cardElevation(defaultElevation = 0.dp),
            modifier = modifier
                .fillMaxWidth()
                .graphicsLayer {
                    scaleX = pressScale
                    scaleY = pressScale
                    rotationY = pressRotationY
                    cameraDistance = 14f * density
                    transformOrigin = TransformOrigin(0.12f, 0.5f)
                }
                .shadow(
                    elevation = if (isPressed) 5.dp else 10.dp,
                    shape = CardDefaults.shape,
                    ambientColor = Color.Black.copy(alpha = if (isDark) 0.42f else 0.28f),
                    spotColor = Color.Black.copy(alpha = if (isDark) 0.50f else 0.36f),
                )
                .clip(CardDefaults.shape)
                .combinedClickable(
                    interactionSource = interactionSource,
                    indication = LocalIndication.current,
                    onClick = { onOpen(coverBounds) },
                    onLongClick = {
                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                        menuExpanded = true
                    },
                ),
        ) {
            Box(modifier = Modifier.fillMaxWidth()) {
                BookCoverCard(
                    book = book,
                    modifier = Modifier
                        .fillMaxWidth()
                        .onGloballyPositioned { coords ->
                            coverBounds = coords.boundsInRoot()
                        },
                )
                BookActionsMenu(
                    expanded = menuExpanded,
                    onExpandedChange = { menuExpanded = it },
                    onDetails = onDetails,
                    onExport = onExport,
                    onDelete = onDelete,
                )
            }
        }
    }
}

/** Compact caption above the grid naming the shelf in view, e.g. "All(10)". */
@Composable
private fun ShelfCaption(
    name: String,
    count: Int,
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = name,
            style = MaterialTheme.typography.labelLarge,
            fontWeight = FontWeight.Medium,
            color = MaterialTheme.colorScheme.onSurface,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        Text(
            text = "($count)",
            style = MaterialTheme.typography.labelLarge,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

private fun Modifier.bookshelfEdgeFade(
    topFade: androidx.compose.ui.unit.Dp,
    bottomFade: androidx.compose.ui.unit.Dp,
): Modifier =
    this
        .graphicsLayer(compositingStrategy = CompositingStrategy.Offscreen)
        .drawWithContent {
            drawContent()
            val topPx = topFade.toPx().coerceAtMost(size.height * 0.25f)
            val bottomPx = bottomFade.toPx().coerceAtMost(size.height * 0.25f)
            if (topPx > 0f) {
                drawRect(
                    brush = Brush.verticalGradient(
                        colors = listOf(Color.Transparent, Color.Black),
                        startY = 0f,
                        endY = topPx,
                    ),
                    size = Size(size.width, topPx),
                    blendMode = BlendMode.DstIn,
                )
            }
            if (bottomPx > 0f) {
                drawRect(
                    brush = Brush.verticalGradient(
                        colors = listOf(Color.Black, Color.Transparent),
                        startY = size.height - bottomPx,
                        endY = size.height,
                    ),
                    topLeft = Offset(0f, size.height - bottomPx),
                    size = Size(size.width, bottomPx),
                    blendMode = BlendMode.DstIn,
                )
            }
        }

@Composable
private fun BookActionsMenu(
    expanded: Boolean,
    onExpandedChange: (Boolean) -> Unit,
    onDetails: () -> Unit,
    onExport: () -> Unit,
    onDelete: () -> Unit,
) {
    DropdownMenu(
        expanded = expanded,
        onDismissRequest = { onExpandedChange(false) },
    ) {
        DropdownMenuItem(
            leadingIcon = { Icon(Icons.AutoMirrored.Outlined.MenuBook, contentDescription = null) },
            text = { Text(stringResource(R.string.library_action_details)) },
            onClick = {
                onExpandedChange(false)
                onDetails()
            },
        )
        DropdownMenuItem(
            leadingIcon = { Icon(Icons.Outlined.SaveAlt, contentDescription = null) },
            text = { Text(stringResource(R.string.library_action_export)) },
            onClick = {
                onExpandedChange(false)
                onExport()
            },
        )
        // Destructive styling matched with the iOS context menu.
        DropdownMenuItem(
            leadingIcon = {
                Icon(
                    imageVector = Icons.Outlined.Delete,
                    contentDescription = null,
                    tint = DestructiveRed,
                )
            },
            text = {
                Text(
                    text = stringResource(R.string.library_action_delete),
                    color = DestructiveRed,
                )
            },
            onClick = {
                onExpandedChange(false)
                onDelete()
            },
        )
    }
}

@Composable
private fun EmptyLibraryState(
    hasActiveFilter: Boolean,
    onImportClick: () -> Unit,
) {
    // No card surface: the empty state sits directly on the bookshelf backdrop.
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .padding(24.dp),
        contentAlignment = Alignment.Center,
    ) {
        Column(
            modifier = Modifier.fillMaxWidth(),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Icon(
                imageVector = Icons.Outlined.FolderOpen,
                contentDescription = null,
                modifier = Modifier.size(40.dp),
                tint = MaterialTheme.colorScheme.primary,
            )
            Text(
                text = stringResource(
                    if (hasActiveFilter) R.string.library_empty_filtered_title else R.string.library_empty_title,
                ),
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold,
            )
            Text(
                text = stringResource(
                    if (hasActiveFilter) R.string.library_empty_filtered_desc else R.string.library_empty_desc,
                ),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            if (!hasActiveFilter) {
                Button(onClick = onImportClick) {
                    Text(stringResource(R.string.library_empty_import_btn))
                }
            }
        }
    }
}
