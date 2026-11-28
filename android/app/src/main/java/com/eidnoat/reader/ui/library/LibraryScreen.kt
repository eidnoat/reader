package com.eidnoat.reader.ui.library

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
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
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.FolderOpen
import androidx.compose.material.icons.outlined.GridView
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.SwapVert
import androidx.compose.material.icons.outlined.Sync
import androidx.compose.material.icons.outlined.ViewAgenda
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import com.eidnoat.reader.R
import com.eidnoat.reader.ui.adaptive.DeviceLayoutClass
import com.eidnoat.reader.ui.adaptive.isTabletLike
import com.eidnoat.reader.ui.adaptive.libraryGridMinCellDp
import uniffi.reader_ffi.BookSummaryDto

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

@Composable
fun LibraryScreen(
    modifier: Modifier = Modifier,
    layoutClass: DeviceLayoutClass,
    incomingUri: Uri? = null,
    onIncomingUriConsumed: () -> Unit = {},
    onOpenBook: (BookSummaryDto) -> Unit = {},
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

    LaunchedEffect(refreshSignal) {
        if (refreshSignal > 0) {
            viewModel.refreshLibrary()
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
        try {
            snackbarHostState.showSnackbar(msg)
        } finally {
            viewModel.clearSnackbar()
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
                if (state.isImporting || state.isSyncing) {
                    LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
                    Spacer(Modifier.height(6.dp))
                }

                if (layoutClass.isTabletLike()) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text(
                            text = state.groupFilter ?: stringResource(R.string.nav_library),
                            style = MaterialTheme.typography.titleLarge,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.widthIn(max = 180.dp),
                        )
                        Spacer(Modifier.width(4.dp))
                        LibrarySearchField(
                            query = state.searchQuery,
                            onQueryChange = viewModel::onSearchQueryChanged,
                            modifier = Modifier.weight(1f),
                        )
                        LibraryToolbarActions(
                            isSyncing = state.isSyncing,
                            isGridView = state.isGridView,
                            sortMode = state.sortMode,
                            groups = state.groups,
                            selectedGroup = state.groupFilter,
                            onSync = { viewModel.syncWebDav(context) },
                            onGroupSelected = viewModel::onGroupFilterSelected,
                            onSortSelected = viewModel::onSortModeChanged,
                            onToggleViewMode = viewModel::toggleViewMode,
                        )
                    }
                } else {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            text = state.groupFilter ?: stringResource(R.string.nav_library),
                            style = MaterialTheme.typography.titleLarge,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f),
                        )
                        LibraryToolbarActions(
                            isSyncing = state.isSyncing,
                            isGridView = state.isGridView,
                            sortMode = state.sortMode,
                            groups = state.groups,
                            selectedGroup = state.groupFilter,
                            onSync = { viewModel.syncWebDav(context) },
                            onGroupSelected = viewModel::onGroupFilterSelected,
                            onSortSelected = viewModel::onSortModeChanged,
                            onToggleViewMode = viewModel::toggleViewMode,
                        )
                    }
                    Spacer(Modifier.height(6.dp))
                    LibrarySearchField(
                        query = state.searchQuery,
                        onQueryChange = viewModel::onSearchQueryChanged,
                        modifier = Modifier.fillMaxWidth(),
                    )
                }

                Spacer(Modifier.height(10.dp))

                if (state.books.isEmpty() && !state.isLoading) {
                    EmptyLibraryState(
                        hasActiveFilter = state.searchQuery.isNotBlank() ||
                            state.groupFilter != null,
                        onImportClick = { importLauncher.launch(IMPORT_MIME_TYPES) },
                    )
                } else if (state.isGridView) {
                    LazyVerticalGrid(
                        columns = GridCells.Adaptive(minSize = layoutClass.libraryGridMinCellDp().dp),
                        contentPadding = PaddingValues(bottom = 88.dp),
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        verticalArrangement = Arrangement.spacedBy(14.dp),
                    ) {
                        items(state.books, key = { it.bookId }) { book ->
                            BookGridItem(
                                book = book,
                                onOpen = { onOpenBook(book) },
                                onDetails = { viewModel.openPreview(book) },
                                onEdit = { viewModel.startEditBook(book) },
                                onDelete = { viewModel.startDeleteBook(book) },
                            )
                        }
                    }
                } else {
                    LazyColumn(
                        contentPadding = PaddingValues(bottom = 88.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        items(state.books, key = { it.bookId }) { book ->
                            BookListItem(
                                book = book,
                                onOpen = { onOpenBook(book) },
                                onDetails = { viewModel.openPreview(book) },
                                onEdit = { viewModel.startEditBook(book) },
                                onDelete = { viewModel.startDeleteBook(book) },
                            )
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
                    onOpen = { onOpenBook(splitPreviewBook) },
                    onEdit = { viewModel.startEditBook(splitPreviewBook) },
                    onDelete = { viewModel.startDeleteBook(splitPreviewBook) },
                    onDismiss = viewModel::dismissPreview,
                    modifier = Modifier.weight(0.35f),
                )
            }
        }

        FloatingActionButton(
            onClick = { importLauncher.launch(IMPORT_MIME_TYPES) },
            modifier = Modifier
                .align(Alignment.BottomEnd)
                .padding(16.dp),
        ) {
            Icon(Icons.Outlined.Add, contentDescription = stringResource(R.string.library_import_book))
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
            onSave = { title, author, group ->
                viewModel.saveBookMetadata(book.bookId, title, author, group)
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
                onOpen = { onOpenBook(book) },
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
    isSyncing: Boolean,
    isGridView: Boolean,
    sortMode: String,
    groups: List<String>,
    selectedGroup: String?,
    onSync: () -> Unit,
    onGroupSelected: (String?) -> Unit,
    onSortSelected: (String) -> Unit,
    onToggleViewMode: () -> Unit,
) {
    var groupMenuExpanded by remember { mutableStateOf(false) }
    var sortMenuExpanded by remember { mutableStateOf(false) }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        IconButton(
            enabled = !isSyncing,
            onClick = onSync,
        ) {
            Icon(Icons.Outlined.Sync, contentDescription = stringResource(R.string.library_quick_sync))
        }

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
                    HorizontalDivider()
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

        IconButton(onClick = onToggleViewMode) {
            Icon(
                imageVector = if (isGridView) Icons.Outlined.ViewAgenda else Icons.Outlined.GridView,
                contentDescription = stringResource(
                    if (isGridView) R.string.library_view_list else R.string.library_view_grid,
                ),
            )
        }
    }
}

@Composable
private fun BookGridItem(
    book: BookSummaryDto,
    onOpen: () -> Unit,
    onDetails: () -> Unit,
    onEdit: () -> Unit,
    onDelete: () -> Unit,
) {
    Card(
        onClick = onOpen,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(modifier = Modifier.padding(8.dp)) {
            BookCoverCard(book = book, modifier = Modifier.fillMaxWidth())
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
                BookActionsMenu(onDetails = onDetails, onEdit = onEdit, onDelete = onDelete)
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

@Composable
private fun BookListItem(
    book: BookSummaryDto,
    onOpen: () -> Unit,
    onDetails: () -> Unit,
    onEdit: () -> Unit,
    onDelete: () -> Unit,
) {
    Card(
        onClick = onOpen,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier.padding(10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            BookCoverCard(book = book, modifier = Modifier.width(64.dp))
            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Text(
                    text = book.title,
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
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
                val cloudOnlyLabel = stringResource(R.string.library_cloud_only)
                val subtitle = buildString {
                    append(formatFileSize(book.fileSize.toLong()))
                    book.groupName?.let { append(" · $it") }
                    append(" · ${(book.progressFraction * 100).toInt()}%")
                    if (!book.hasLocalFile && book.hasFileOnRemote) append(" · $cloudOnlyLabel")
                }
                Text(
                    text = subtitle,
                    style = MaterialTheme.typography.labelSmall,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                if (book.progressFraction > 0.0) {
                    LinearProgressIndicator(
                        progress = { book.progressFraction.toFloat().coerceIn(0f, 1f) },
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
            }
            BookActionsMenu(onDetails = onDetails, onEdit = onEdit, onDelete = onDelete)
        }
    }
}

@Composable
private fun BookActionsMenu(
    onDetails: () -> Unit,
    onEdit: () -> Unit,
    onDelete: () -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        IconButton(
            onClick = { expanded = true },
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
            onDismissRequest = { expanded = false },
        ) {
            DropdownMenuItem(
                leadingIcon = { Icon(Icons.AutoMirrored.Outlined.MenuBook, contentDescription = null) },
                text = { Text(stringResource(R.string.library_action_details)) },
                onClick = {
                    expanded = false
                    onDetails()
                },
            )
            DropdownMenuItem(
                leadingIcon = { Icon(Icons.Outlined.Edit, contentDescription = null) },
                text = { Text(stringResource(R.string.library_action_edit)) },
                onClick = {
                    expanded = false
                    onEdit()
                },
            )
            DropdownMenuItem(
                leadingIcon = { Icon(Icons.Outlined.Delete, contentDescription = null) },
                text = { Text(stringResource(R.string.library_action_delete)) },
                onClick = {
                    expanded = false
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
