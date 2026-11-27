package com.eidnoat.reader.ui.library

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.outlined.Add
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
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import com.eidnoat.reader.ui.adaptive.DeviceLayoutClass
import com.eidnoat.reader.ui.adaptive.isTabletLike
import com.eidnoat.reader.ui.adaptive.libraryGridMinCellDp
import uniffi.reader_ffi.BookSummaryDto

private val SORT_OPTIONS = listOf(
    "updated_desc" to "最近阅读",
    "created_desc" to "最近添加",
    "title_asc" to "按书名",
    "author_asc" to "按作者",
)

private val STATUS_FILTER_OPTIONS = listOf(
    "unread" to "未读",
    "reading" to "在读",
    "finished" to "已读",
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
    var sortMenuExpanded by remember { mutableStateOf(false) }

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
        snackbarHostState.showSnackbar(msg)
        viewModel.clearSnackbar()
    }

    val splitPreviewBook = if (layoutClass == DeviceLayoutClass.TabletExpanded) state.previewBook else null

    Scaffold(
        modifier = modifier.fillMaxSize(),
        contentWindowInsets = WindowInsets(0, 0, 0, 0),
        snackbarHost = { SnackbarHost(snackbarHostState) },
        floatingActionButton = {
            FloatingActionButton(
                onClick = { importLauncher.launch(IMPORT_MIME_TYPES) },
            ) {
                Icon(Icons.Outlined.Add, contentDescription = "导入书籍")
            }
        },
    ) { innerPadding ->
        val horizontalPad = if (layoutClass.isTabletLike()) 24.dp else 14.dp
        Row(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .padding(horizontal = horizontalPad),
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

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    OutlinedTextField(
                        value = state.searchQuery,
                        onValueChange = viewModel::onSearchQueryChanged,
                        placeholder = { Text("搜索书名或作者") },
                        singleLine = true,
                        leadingIcon = { Icon(Icons.Outlined.Search, contentDescription = "搜索") },
                        trailingIcon = {
                            if (state.searchQuery.isNotEmpty()) {
                                IconButton(onClick = { viewModel.onSearchQueryChanged("") }) {
                                    Icon(Icons.Outlined.Close, contentDescription = "清空搜索")
                                }
                            }
                        },
                        modifier = Modifier.weight(1f),
                    )

                    IconButton(
                        enabled = !state.isSyncing,
                        onClick = { viewModel.syncWebDav(context) },
                    ) {
                        Icon(Icons.Outlined.Sync, contentDescription = "WebDAV 快速同步")
                    }

                    Box {
                        IconButton(onClick = { sortMenuExpanded = true }) {
                            Icon(Icons.Outlined.SwapVert, contentDescription = "排序方式")
                        }
                        DropdownMenu(
                            expanded = sortMenuExpanded,
                            onDismissRequest = { sortMenuExpanded = false },
                        ) {
                            SORT_OPTIONS.forEach { (key, label) ->
                                DropdownMenuItem(
                                    text = {
                                        Text(
                                            text = if (state.sortMode == key) "✓ $label" else label,
                                        )
                                    },
                                    onClick = {
                                        sortMenuExpanded = false
                                        viewModel.onSortModeChanged(key)
                                    },
                                )
                            }
                        }
                    }

                    IconButton(onClick = viewModel::toggleViewMode) {
                        Icon(
                            imageVector = if (state.isGridView) Icons.Outlined.ViewAgenda else Icons.Outlined.GridView,
                            contentDescription = if (state.isGridView) "切换到列表视图" else "切换到网格视图",
                        )
                    }
                }

                Spacer(Modifier.height(8.dp))

                LazyRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    item {
                        FilterChip(
                            selected = state.formatFilter == null &&
                                state.statusFilter == null &&
                                state.groupFilter == null,
                            onClick = {
                                viewModel.onFormatFilterSelected(null)
                                viewModel.onStatusFilterSelected(null)
                                viewModel.onGroupFilterSelected(null)
                            },
                            label = { Text("全部") },
                        )
                    }
                    items(STATUS_FILTER_OPTIONS) { (key, label) ->
                        FilterChip(
                            selected = state.statusFilter == key,
                            onClick = {
                                viewModel.onStatusFilterSelected(
                                    if (state.statusFilter == key) null else key,
                                )
                            },
                            label = { Text(label) },
                        )
                    }
                    items(listOf("TXT", "EPUB", "PDF")) { fmt ->
                        FilterChip(
                            selected = state.formatFilter == fmt,
                            onClick = {
                                viewModel.onFormatFilterSelected(
                                    if (state.formatFilter == fmt) null else fmt,
                                )
                            },
                            label = { Text(fmt) },
                        )
                    }
                    items(state.groups) { grp ->
                        FilterChip(
                            selected = state.groupFilter == grp,
                            onClick = {
                                viewModel.onGroupFilterSelected(
                                    if (state.groupFilter == grp) null else grp,
                                )
                            },
                            label = { Text(grp) },
                        )
                    }
                }

                Spacer(Modifier.height(10.dp))

                if (state.books.isEmpty() && !state.isLoading) {
                    EmptyLibraryState(
                        hasActiveFilter = state.searchQuery.isNotBlank() ||
                            state.formatFilter != null ||
                            state.statusFilter != null ||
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
    }

    state.editingBook?.let { book ->
        EditBookMetaDialog(
            book = book,
            existingGroups = state.groups,
            onPickCover = { uri -> viewModel.updateCover(context, book.bookId, uri) },
            onDismiss = viewModel::dismissEditBook,
            onSave = { title, author, group, status ->
                viewModel.saveBookMetadata(book.bookId, title, author, group, status)
            },
        )
    }

    state.deletingBook?.let { book ->
        DeleteBookDialog(
            book = book,
            onDismiss = viewModel::dismissDeleteBook,
            onConfirm = { deleteLocal -> viewModel.confirmDeleteBook(book, deleteLocal) },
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
                    text = "${book.author} · ${readingStatusLabel(book.readingStatus)}",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                val subtitle = buildString {
                    append(formatFileSize(book.fileSize.toLong()))
                    book.groupName?.let { append(" · $it") }
                    append(" · ${(book.progressFraction * 100).toInt()}%")
                    if (!book.hasLocalFile && book.hasFileOnRemote) append(" · 仅云端")
                }
                Text(
                    text = subtitle,
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.primary,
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
                contentDescription = "更多操作",
                modifier = Modifier.size(18.dp),
            )
        }
        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
        ) {
            DropdownMenuItem(
                leadingIcon = { Icon(Icons.AutoMirrored.Outlined.MenuBook, contentDescription = null) },
                text = { Text("书籍详情与目录") },
                onClick = {
                    expanded = false
                    onDetails()
                },
            )
            DropdownMenuItem(
                leadingIcon = { Icon(Icons.Outlined.Edit, contentDescription = null) },
                text = { Text("编辑信息与封面") },
                onClick = {
                    expanded = false
                    onEdit()
                },
            )
            DropdownMenuItem(
                leadingIcon = { Icon(Icons.Outlined.Delete, contentDescription = null) },
                text = { Text("移除书籍") },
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
                text = if (hasActiveFilter) "没有匹配的书籍" else "书架暂无书籍",
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold,
            )
            Text(
                text = if (hasActiveFilter) {
                    "请调整筛选条件或清空搜索关键词"
                } else {
                    "支持导入本地 TXT、EPUB 与 PDF 电子书"
                },
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            if (!hasActiveFilter) {
                Button(onClick = onImportClick) {
                    Text("导入本地书籍")
                }
            }
        }
    }
}
