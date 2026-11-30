package com.eidnoat.reader.ui.library

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContract
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.VisibilityThreshold
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.FolderOpen
import androidx.compose.material.icons.outlined.MoreHoriz
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.SaveAlt
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.SwapVert
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.platform.ViewConfiguration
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

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LibraryScreen(
    modifier: Modifier = Modifier,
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

    Box(
        modifier = modifier
            .fillMaxSize()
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

                val renderToolbar: @Composable () -> Unit = {
                    LibraryToolbarActions(
                        sortMode = state.sortMode,
                        groups = state.groups,
                        selectedGroup = state.groupFilter,
                        onGroupSelected = viewModel::onGroupFilterSelected,
                        onSortSelected = viewModel::onSortModeChanged,
                        onAddBooks = { importLauncher.launch(IMPORT_MIME_TYPES) },
                        onOpenSettings = onOpenSettings,
                    )
                }

                if (layoutClass.isTabletLike()) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        LibrarySearchField(
                            query = state.searchQuery,
                            onQueryChange = viewModel::onSearchQueryChanged,
                            modifier = Modifier.weight(1f),
                        )
                        renderToolbar()
                    }
                } else {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        LibrarySearchField(
                            query = state.searchQuery,
                            onQueryChange = viewModel::onSearchQueryChanged,
                            modifier = Modifier.weight(1f),
                        )
                        LibraryCompactOverflowMenu(
                            sortMode = state.sortMode,
                            groups = state.groups,
                            selectedGroup = state.groupFilter,
                            onGroupSelected = viewModel::onGroupFilterSelected,
                            onSortSelected = viewModel::onSortModeChanged,
                            onAddBooks = { importLauncher.launch(IMPORT_MIME_TYPES) },
                            onOpenSettings = onOpenSettings,
                        )
                    }
                }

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
                        LazyVerticalGrid(
                            state = gridState,
                            columns = GridCells.Adaptive(minSize = layoutClass.libraryGridMinCellDp().dp),
                            contentPadding = PaddingValues(bottom = 20.dp),
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                            verticalArrangement = Arrangement.spacedBy(14.dp),
                            modifier = Modifier.fillMaxSize(),
                        ) {
                            // Fixed top anchor prevents LazyGridState from scroll-anchoring onto a
                            // moved first book and cancelling Modifier.animateItem() when a book
                            // glides to slot 0 after closing the reader.
                            item(key = "__top_anchor__", span = { GridItemSpan(maxLineSpan) }) {
                                Spacer(Modifier.height(0.dp))
                            }
                            items(state.books, key = { it.bookId }) { book ->
                                BookGridItem(
                                    book = book,
                                    onOpen = { bounds -> onOpenBook(book, bounds) },
                                    onDetails = { viewModel.openPreview(book) },
                                    onEdit = { viewModel.startEditBook(book) },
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
                    toc = state.previewToc,
                    snippet = state.previewSnippet,
                    pdfBitmap = state.previewPdfBitmap,
                    isLoading = state.previewLoading,
                    error = state.previewError,
                    onOpen = { onOpenBook(splitPreviewBook, null) },
                    onEdit = { viewModel.startEditBook(splitPreviewBook) },
                    onExport = { viewModel.requestExportBook(context, splitPreviewBook) },
                    onDelete = { viewModel.startDeleteBook(splitPreviewBook) },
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
                toc = state.previewToc,
                snippet = state.previewSnippet,
                pdfBitmap = state.previewPdfBitmap,
                isLoading = state.previewLoading,
                error = state.previewError,
                onOpen = { onOpenBook(book, null) },
                onEdit = { viewModel.startEditBook(book) },
                onExport = { viewModel.requestExportBook(context, book) },
                onDismiss = viewModel::dismissPreview,
            )
        }
    }
}

@Composable
private fun LibrarySearchField(
    query: String,
    onQueryChange: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    OutlinedTextField(
        value = query,
        onValueChange = onQueryChange,
        placeholder = {
            Text(
                text = stringResource(R.string.library_search_placeholder),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        },
        singleLine = true,
        shape = RoundedCornerShape(24.dp),
        leadingIcon = { Icon(Icons.Outlined.Search, contentDescription = null) },
        trailingIcon = {
            if (query.isNotEmpty()) {
                IconButton(onClick = { onQueryChange("") }) {
                    Icon(Icons.Outlined.Close, contentDescription = stringResource(R.string.library_clear_search))
                }
            }
        },
        modifier = modifier,
    )
}

@Composable
private fun LibraryToolbarActions(
    sortMode: String,
    groups: List<String>,
    selectedGroup: String?,
    onGroupSelected: (String?) -> Unit,
    onSortSelected: (String) -> Unit,
    onAddBooks: () -> Unit,
    onOpenSettings: () -> Unit,
) {
    var groupMenuExpanded by remember { mutableStateOf(false) }
    var sortMenuExpanded by remember { mutableStateOf(false) }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Box {
            val hasGroupFilter = selectedGroup != null
            IconButton(
                onClick = { groupMenuExpanded = true },
                modifier = if (hasGroupFilter) {
                    Modifier.background(
                        color = MaterialTheme.colorScheme.secondaryContainer,
                        shape = CircleShape,
                    )
                } else {
                    Modifier
                },
            ) {
                Icon(
                    imageVector = if (hasGroupFilter) Icons.Filled.Folder else Icons.Outlined.FolderOpen,
                    contentDescription = stringResource(R.string.library_shelf_filter_desc),
                    tint = if (hasGroupFilter) {
                        MaterialTheme.colorScheme.onSecondaryContainer
                    } else {
                        MaterialTheme.colorScheme.onSurfaceVariant
                    },
                )
            }
            DropdownMenu(
                expanded = groupMenuExpanded,
                onDismissRequest = { groupMenuExpanded = false },
            ) {
                DropdownMenuItem(
                    text = {
                        Text(
                            text = stringResource(R.string.filter_all),
                            fontWeight = if (selectedGroup == null) FontWeight.Bold else FontWeight.Normal,
                        )
                    },
                    trailingIcon = if (selectedGroup == null) {
                        { Icon(Icons.Outlined.Check, contentDescription = null) }
                    } else {
                        null
                    },
                    onClick = {
                        groupMenuExpanded = false
                        onGroupSelected(null)
                    },
                )
                if (groups.isNotEmpty()) {
                    groups.forEach { grp ->
                        val isSelected = selectedGroup == grp
                        DropdownMenuItem(
                            text = {
                                Text(
                                    text = grp,
                                    fontWeight = if (isSelected) FontWeight.Bold else FontWeight.Normal,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            },
                            trailingIcon = if (isSelected) {
                                { Icon(Icons.Outlined.Check, contentDescription = null) }
                            } else {
                                null
                            },
                            onClick = {
                                groupMenuExpanded = false
                                onGroupSelected(grp)
                            },
                        )
                    }
                }
            }
        }

        Box {
            IconButton(onClick = { sortMenuExpanded = true }) {
                Icon(Icons.Outlined.SwapVert, contentDescription = stringResource(R.string.library_sort))
            }
            DropdownMenu(
                expanded = sortMenuExpanded,
                onDismissRequest = { sortMenuExpanded = false },
            ) {
                SORT_OPTIONS.forEach { (key, labelRes) ->
                    val label = stringResource(labelRes)
                    DropdownMenuItem(
                        text = {
                            Text(
                                text = if (sortMode == key) "✓ $label" else label,
                            )
                        },
                        onClick = {
                            sortMenuExpanded = false
                            onSortSelected(key)
                        },
                    )
                }
            }
        }

        IconButton(onClick = onAddBooks) {
            Icon(
                imageVector = Icons.Outlined.Add,
                contentDescription = stringResource(R.string.library_add_books),
            )
        }

        IconButton(onClick = onOpenSettings) {
            Icon(
                imageVector = Icons.Outlined.Settings,
                contentDescription = stringResource(R.string.nav_settings),
            )
        }
    }
}

@Composable
private fun LibraryCompactOverflowMenu(
    sortMode: String,
    groups: List<String>,
    selectedGroup: String?,
    onGroupSelected: (String?) -> Unit,
    onSortSelected: (String) -> Unit,
    onAddBooks: () -> Unit,
    onOpenSettings: () -> Unit,
) {
    var rootExpanded by remember { mutableStateOf(false) }
    var groupExpanded by remember { mutableStateOf(false) }
    var sortExpanded by remember { mutableStateOf(false) }

    Box {
        FilledTonalIconButton(
            onClick = { rootExpanded = true },
            shape = CircleShape,
        ) {
            Icon(
                imageVector = Icons.Outlined.MoreHoriz,
                contentDescription = stringResource(R.string.library_more_actions),
            )
        }

        DropdownMenu(
            expanded = rootExpanded,
            onDismissRequest = { rootExpanded = false },
        ) {
            DropdownMenuItem(
                leadingIcon = {
                    Icon(
                        imageVector = if (selectedGroup != null) Icons.Filled.Folder else Icons.Outlined.FolderOpen,
                        contentDescription = null,
                    )
                },
                text = {
                    Text(
                        text = selectedGroup?.let { "${stringResource(R.string.library_shelf_filter_desc)}: $it" }
                            ?: stringResource(R.string.library_shelf_filter_desc),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                },
                onClick = {
                    rootExpanded = false
                    groupExpanded = true
                },
            )
            DropdownMenuItem(
                leadingIcon = { Icon(Icons.Outlined.SwapVert, contentDescription = null) },
                text = { Text(stringResource(R.string.library_sort)) },
                onClick = {
                    rootExpanded = false
                    sortExpanded = true
                },
            )
            HorizontalDivider()
            DropdownMenuItem(
                leadingIcon = { Icon(Icons.Outlined.Add, contentDescription = null) },
                text = { Text(stringResource(R.string.library_add_books)) },
                onClick = {
                    rootExpanded = false
                    onAddBooks()
                },
            )
            DropdownMenuItem(
                leadingIcon = { Icon(Icons.Outlined.Settings, contentDescription = null) },
                text = { Text(stringResource(R.string.nav_settings)) },
                onClick = {
                    rootExpanded = false
                    onOpenSettings()
                },
            )
        }

        DropdownMenu(
            expanded = groupExpanded,
            onDismissRequest = { groupExpanded = false },
        ) {
            DropdownMenuItem(
                text = {
                    Text(
                        text = stringResource(R.string.filter_all),
                        fontWeight = if (selectedGroup == null) FontWeight.Bold else FontWeight.Normal,
                    )
                },
                trailingIcon = if (selectedGroup == null) {
                    { Icon(Icons.Outlined.Check, contentDescription = null) }
                } else {
                    null
                },
                onClick = {
                    groupExpanded = false
                    onGroupSelected(null)
                },
            )
            if (groups.isNotEmpty()) {
                groups.forEach { grp ->
                    val isSelected = selectedGroup == grp
                    DropdownMenuItem(
                        text = {
                            Text(
                                text = grp,
                                fontWeight = if (isSelected) FontWeight.Bold else FontWeight.Normal,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        },
                        trailingIcon = if (isSelected) {
                            { Icon(Icons.Outlined.Check, contentDescription = null) }
                        } else {
                            null
                        },
                        onClick = {
                            groupExpanded = false
                            onGroupSelected(grp)
                        },
                    )
                }
            }
        }

        DropdownMenu(
            expanded = sortExpanded,
            onDismissRequest = { sortExpanded = false },
        ) {
            SORT_OPTIONS.forEach { (key, labelRes) ->
                val label = stringResource(labelRes)
                DropdownMenuItem(
                    text = { Text(text = if (sortMode == key) "✓ $label" else label) },
                    onClick = {
                        sortExpanded = false
                        onSortSelected(key)
                    },
                )
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun BookGridItem(
    book: BookSummaryDto,
    onOpen: (Rect?) -> Unit,
    onDetails: () -> Unit,
    onEdit: () -> Unit,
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

    CompositionLocalProvider(LocalViewConfiguration provides longPressConfig) {
        Card(
            modifier = modifier
                .fillMaxWidth()
                .graphicsLayer {
                    scaleX = pressScale
                    scaleY = pressScale
                }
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
            Column(modifier = Modifier.padding(8.dp)) {
                BookCoverCard(
                    book = book,
                    modifier = Modifier
                        .fillMaxWidth()
                        .onGloballyPositioned { coords ->
                            coverBounds = coords.boundsInRoot()
                        },
                )
                Spacer(Modifier.height(6.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = book.title,
                            style = MaterialTheme.typography.bodyMedium,
                            fontWeight = FontWeight.Medium,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            text = book.author,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    BookActionsMenu(
                        expanded = menuExpanded,
                        onExpandedChange = { menuExpanded = it },
                        onDetails = onDetails,
                        onEdit = onEdit,
                        onExport = onExport,
                        onDelete = onDelete,
                    )
                }
                if (book.progressFraction > 0.0) {
                    Spacer(Modifier.height(4.dp))
                    LinearProgressIndicator(
                        progress = { book.progressFraction.toFloat().coerceIn(0f, 1f) },
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
            }
        }
    }
}

@Composable
private fun BookActionsMenu(
    expanded: Boolean,
    onExpandedChange: (Boolean) -> Unit,
    onDetails: () -> Unit,
    onEdit: () -> Unit,
    onExport: () -> Unit,
    onDelete: () -> Unit,
) {
    Box {
        IconButton(
            onClick = { onExpandedChange(true) },
            modifier = Modifier.size(32.dp),
        ) {
            Icon(
                Icons.Outlined.MoreVert,
                contentDescription = stringResource(R.string.library_more_actions),
                modifier = Modifier.size(18.dp),
            )
        }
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
                leadingIcon = { Icon(Icons.Outlined.Edit, contentDescription = null) },
                text = { Text(stringResource(R.string.library_action_edit)) },
                onClick = {
                    onExpandedChange(false)
                    onEdit()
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
            DropdownMenuItem(
                leadingIcon = { Icon(Icons.Outlined.Delete, contentDescription = null) },
                text = { Text(stringResource(R.string.library_action_delete)) },
                onClick = {
                    onExpandedChange(false)
                    onDelete()
                },
            )
        }
    }
}

@Composable
private fun EmptyLibraryState(
    hasActiveFilter: Boolean,
    onImportClick: () -> Unit,
) {
    Card(modifier = Modifier.fillMaxWidth()) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(24.dp),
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
