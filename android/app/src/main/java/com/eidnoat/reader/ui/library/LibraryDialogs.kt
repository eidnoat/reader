package com.eidnoat.reader.ui.library

import android.graphics.Bitmap
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.eidnoat.reader.R
import uniffi.reader_ffi.BookSummaryDto
import uniffi.reader_ffi.TocItemDto

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun EditBookMetaDialog(
    book: BookSummaryDto,
    existingGroups: List<String>,
    onPickCover: (Uri) -> Unit,
    onDismiss: () -> Unit,
    onSave: (title: String, author: String, description: String?, groupName: String?) -> Unit,
) {
    var title by remember(book.bookId) { mutableStateOf(book.title) }
    var author by remember(book.bookId) { mutableStateOf(book.author) }
    var description by remember(book.bookId) { mutableStateOf(book.description.orEmpty()) }
    var group by remember(book.bookId) { mutableStateOf(book.groupName.orEmpty()) }

    val coverPicker = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.GetContent(),
    ) { uri ->
        if (uri != null) onPickCover(uri)
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.edit_book_title)) },
        text = {
            Column(
                modifier = Modifier.verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    BookCoverCard(book = book, modifier = Modifier.width(64.dp))
                    OutlinedButton(onClick = { coverPicker.launch("image/*") }) {
                        Text(stringResource(R.string.edit_book_change_cover))
                    }
                }
                OutlinedTextField(
                    value = title,
                    onValueChange = { title = it },
                    label = { Text(stringResource(R.string.edit_book_name_label)) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = author,
                    onValueChange = { author = it },
                    label = { Text(stringResource(R.string.edit_book_author_label)) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = description,
                    onValueChange = { description = it },
                    label = { Text(stringResource(R.string.edit_book_description_label)) },
                    minLines = 3,
                    maxLines = 6,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = group,
                    onValueChange = { group = it },
                    label = { Text(stringResource(R.string.edit_book_group_label)) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                if (existingGroups.isNotEmpty()) {
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        existingGroups.take(8).forEach { suggestion ->
                            FilterChip(
                                selected = group == suggestion,
                                onClick = { group = if (group == suggestion) "" else suggestion },
                                label = { Text(suggestion) },
                            )
                        }
                    }
                }
            }
        },
        confirmButton = {
            Button(
                enabled = title.trim().isNotEmpty(),
                onClick = { onSave(title, author, description, group) },
            ) {
                Text(stringResource(R.string.action_save))
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text(stringResource(R.string.action_cancel))
            }
        },
    )
}

@Composable
fun DeleteBookDialog(
    book: BookSummaryDto,
    showDeleteCloudOption: Boolean,
    onDismiss: () -> Unit,
    onConfirm: (deleteLocalFile: Boolean, deleteCloudFile: Boolean) -> Unit,
) {
    var deleteLocalFile by remember(book.bookId) { mutableStateOf(book.hasLocalFile) }
    var deleteCloudFile by remember(book.bookId) { mutableStateOf(false) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.delete_book_title)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(stringResource(R.string.delete_book_confirm_fmt, book.title))
                if (book.hasLocalFile) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { deleteLocalFile = !deleteLocalFile },
                    ) {
                        Checkbox(
                            checked = deleteLocalFile,
                            onCheckedChange = { deleteLocalFile = it },
                        )
                        Text(
                            text = stringResource(R.string.delete_book_local_checkbox),
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                }
                if (showDeleteCloudOption || book.hasFileOnRemote) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { deleteCloudFile = !deleteCloudFile },
                    ) {
                        Checkbox(
                            checked = deleteCloudFile,
                            onCheckedChange = { deleteCloudFile = it },
                        )
                        Text(
                            text = stringResource(R.string.delete_book_cloud_checkbox),
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                }
            }
        },
        confirmButton = {
            Button(
                colors = ButtonDefaults.buttonColors(
                    containerColor = MaterialTheme.colorScheme.error,
                ),
                onClick = {
                    onConfirm(
                        if (book.hasLocalFile) deleteLocalFile else false,
                        if (showDeleteCloudOption || book.hasFileOnRemote) deleteCloudFile else false,
                    )
                },
            ) {
                Text(stringResource(R.string.action_remove))
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text(stringResource(R.string.action_cancel))
            }
        },
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun BookPreviewSheet(
    book: BookSummaryDto,
    toc: List<TocItemDto>,
    snippet: String?,
    pdfBitmap: Bitmap?,
    isLoading: Boolean,
    error: String?,
    onOpen: () -> Unit,
    onEdit: () -> Unit,
    onExport: () -> Unit,
    onDismiss: () -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
    ) {
        BookDetailContent(
            book = book,
            toc = toc,
            snippet = snippet,
            pdfBitmap = pdfBitmap,
            isLoading = isLoading,
            error = error,
            onOpen = {
                onDismiss()
                onOpen()
            },
            onEdit = onEdit,
            onExport = onExport,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp)
                .padding(bottom = 24.dp),
        )
    }
}

@Composable
fun BookDetailSidePane(
    book: BookSummaryDto,
    toc: List<TocItemDto>,
    snippet: String?,
    pdfBitmap: Bitmap?,
    isLoading: Boolean,
    error: String?,
    onOpen: () -> Unit,
    onEdit: () -> Unit,
    onExport: () -> Unit,
    onDelete: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Surface(
        modifier = modifier
            .fillMaxHeight()
            .padding(top = 8.dp, bottom = 16.dp),
        shape = RoundedCornerShape(16.dp),
        tonalElevation = 2.dp,
    ) {
        Column(
            modifier = Modifier
                .fillMaxHeight()
                .verticalScroll(rememberScrollState())
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    stringResource(R.string.book_details_title),
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                )
                IconButton(onClick = onDismiss) {
                    Icon(Icons.Outlined.Close, contentDescription = stringResource(R.string.book_details_close))
                }
            }
            BookDetailContent(
                book = book,
                toc = toc,
                snippet = snippet,
                pdfBitmap = pdfBitmap,
                isLoading = isLoading,
                error = error,
                onOpen = onOpen,
                onEdit = onEdit,
                onExport = onExport,
                onDelete = onDelete,
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun BookDetailContent(
    book: BookSummaryDto,
    toc: List<TocItemDto>,
    snippet: String?,
    pdfBitmap: Bitmap?,
    isLoading: Boolean,
    error: String?,
    onOpen: () -> Unit,
    onEdit: (() -> Unit)? = null,
    onExport: (() -> Unit)? = null,
    onDelete: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(14.dp),
            verticalAlignment = Alignment.Top,
        ) {
            BookCoverCard(
                book = book,
                modifier = Modifier.width(86.dp),
            )
            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Text(
                    text = book.title,
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    text = book.author,
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                val countLabel = book.pageCount?.let { count ->
                    if (book.format == "PDF") {
                        stringResource(R.string.unit_pages_fmt, count.toInt())
                    } else {
                        stringResource(R.string.unit_sections_fmt, count.toInt())
                    }
                }
                val metaSummary = buildString {
                    append(book.format)
                    append(" · ")
                    append(formatFileSize(book.fileSize.toLong()))
                    if (countLabel != null) {
                        append(" · ")
                        append(countLabel)
                    }
                }
                Text(
                    text = metaSummary,
                    style = MaterialTheme.typography.labelMedium,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                Text(
                    text = stringResource(
                        R.string.book_progress_only_fmt,
                        (book.progressFraction * 100).toInt(),
                    ),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }

        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Button(onClick = onOpen) {
                Text(
                    stringResource(
                        if (book.hasLocalFile) R.string.book_continue_reading else R.string.book_download_and_read,
                    ),
                )
            }
            if (onEdit != null) {
                OutlinedButton(onClick = onEdit) { Text(stringResource(R.string.action_edit)) }
            }
            if (onExport != null) {
                OutlinedButton(onClick = onExport) { Text(stringResource(R.string.action_export)) }
            }
            if (onDelete != null) {
                TextButton(onClick = onDelete) { Text(stringResource(R.string.action_remove)) }
            }
        }

        book.description?.trim()?.takeIf { it.isNotEmpty() }?.let { desc ->
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(
                    text = stringResource(R.string.book_description_title),
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                )
                Text(
                    text = desc,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }

        if (isLoading) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(120.dp),
                contentAlignment = Alignment.Center,
            ) {
                CircularProgressIndicator()
            }
        } else if (error != null) {
            Text(
                text = stringResource(R.string.book_preview_unavailable_fmt, error),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.error,
            )
        } else {
            pdfBitmap?.let { bmp ->
                Image(
                    bitmap = bmp.asImageBitmap(),
                    contentDescription = stringResource(R.string.book_first_page_preview_fmt, book.title),
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(max = 260.dp)
                        .clip(RoundedCornerShape(8.dp)),
                    contentScale = ContentScale.Fit,
                )
            }
            snippet?.takeIf { it.isNotBlank() }?.let { textPreview ->
                Text(
                    text = textPreview,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 6,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }

        if (toc.isNotEmpty()) {
            HorizontalDivider()
            Text(
                text = stringResource(R.string.toc_title_count_fmt, toc.size),
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.SemiBold,
            )
            LazyColumn(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = 220.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                items(toc.take(200), key = { "${it.index}:${it.href}" }) { item ->
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(start = (item.level.toInt() * 14).dp, top = 2.dp, bottom = 2.dp),
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = item.title,
                            style = MaterialTheme.typography.bodySmall,
                            modifier = Modifier.weight(1f),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        item.page?.let { p ->
                            Spacer(Modifier.width(8.dp))
                            Text(
                                text = if (book.format == "PDF") "p.${p + 1u}" else "#${p + 1u}",
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }
            }
        }
    }
}
