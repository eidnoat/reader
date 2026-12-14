package com.eidnoat.reader.ui.reader

import android.graphics.BitmapFactory
import android.net.Uri
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.horizontalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.outlined.BookmarkAdd
import androidx.compose.material.icons.outlined.Bookmark
import androidx.compose.material.icons.outlined.BorderColor
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.EditNote
import androidx.compose.material.icons.outlined.RecordVoiceOver
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Translate
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.widthIn
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import com.eidnoat.reader.ui.adaptive.isTabletLike
import com.eidnoat.reader.ui.adaptive.rememberDeviceLayoutClass
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.eidnoat.reader.R
import com.eidnoat.reader.core.ReaderCoreHolder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.ceil
import kotlin.math.floor
import uniffi.reader_ffi.BookNoteDto
import uniffi.reader_ffi.SearchHitDto
import uniffi.reader_ffi.TocItemDto

val HIGHLIGHT_COLORS = listOf(
    "yellow" to Color(0xFFFFD54F),
    "green" to Color(0xFF81C784),
    "blue" to Color(0xFF64B5F6),
    "pink" to Color(0xFFF06292),
    "purple" to Color(0xFFBA68C8),
)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReaderTocSheet(
    toc: List<TocItemDto>,
    currentTocIndex: Int,
    isPdf: Boolean,
    containerColor: Color = MaterialTheme.colorScheme.surface,
    contentColor: Color = MaterialTheme.colorScheme.onSurface,
    onSelect: (TocItemDto) -> Unit,
    onDismiss: () -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = false)
    val listState = rememberLazyListState(
        initialFirstVisibleItemIndex = currentTocIndex.coerceIn(0, (toc.size - 1).coerceAtLeast(0)),
    )
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = containerColor,
        contentColor = contentColor,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .fillMaxHeight(0.92f)
                .navigationBarsPadding()
                .padding(horizontal = 20.dp)
                .padding(bottom = 16.dp),
        ) {
            // Same heading as the appearance and read-aloud panels: centred, with a rule
            // beneath. The count moved out of the title to match the other platforms.
            Text(
                text = stringResource(R.string.panel_title_toc),
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.SemiBold,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )
            Spacer(Modifier.height(8.dp))
            HorizontalDivider(
                thickness = 0.5.dp,
                color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.08f),
            )
            Spacer(Modifier.height(10.dp))
            if (toc.isEmpty()) {
                Text(stringResource(R.string.toc_empty), style = MaterialTheme.typography.bodySmall)
            } else {
                LazyColumn(
                    state = listState,
                    modifier = Modifier
                        .fillMaxWidth()
                        .weight(1f),
                ) {
                    itemsIndexed(toc, key = { idx, it -> "$idx:${it.index}:${it.href}" }) { idx, item ->
                        val isCurrent = idx == currentTocIndex
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable { onSelect(item) }
                                .padding(
                                    start = (item.level.toInt() * 14).dp,
                                    top = 10.dp,
                                    bottom = 10.dp,
                                ),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                text = item.title,
                                style = MaterialTheme.typography.bodyMedium,
                                fontWeight = if (isCurrent) FontWeight.Bold else FontWeight.Normal,
                                color = if (isCurrent) contentColor else contentColor.copy(alpha = 0.78f),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f),
                            )
                            item.page?.let { p ->
                                Spacer(Modifier.width(8.dp))
                                Text(
                                    text = if (isPdf) "p.${p + 1u}" else "#${p + 1u}",
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                        HorizontalDivider(color = contentColor.copy(alpha = 0.12f))
                    }
                }
            }
        }
    }
}

@Composable
private fun resolveOverlaySectionTitle(
    isPdf: Boolean,
    format: String,
    sectionIndex: Int,
    epubSpine: List<String>,
    toc: List<TocItemDto>,
    tocRefs: List<TocRef>,
): String {
    val matchedIdx = findCurrentTocIndex(
        format = if (isPdf) "PDF" else format,
        sectionIndex = sectionIndex,
        pdfPageIndex = sectionIndex,
        epubSpine = epubSpine,
        toc = tocRefs,
    )
    val matchedTitle = toc.getOrNull(matchedIdx)?.title
    if (isPdf) {
        val pageLabel = stringResource(R.string.search_page_label_fmt, sectionIndex + 1)
        return formatPdfSectionTitle(pageLabel, matchedTitle)
    }
    val trimmed = matchedTitle?.trim().orEmpty()
    return trimmed.ifEmpty {
        stringResource(R.string.search_section_label_fmt, sectionIndex + 1)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReaderSearchSheet(
    query: String,
    results: List<SearchHitDto>,
    isSearching: Boolean,
    isPdf: Boolean,
    toc: List<TocItemDto>,
    format: String = if (isPdf) "PDF" else "EPUB",
    epubSpine: List<String> = emptyList(),
    containerColor: Color = MaterialTheme.colorScheme.surface,
    contentColor: Color = MaterialTheme.colorScheme.onSurface,
    onQueryChange: (String) -> Unit,
    onSelectHit: (SearchHitDto) -> Unit,
    onDismiss: () -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = false)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = containerColor,
        contentColor = contentColor,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .fillMaxHeight(0.92f)
                .navigationBarsPadding()
                .imePadding()
                .padding(horizontal = 20.dp)
                .padding(bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text(
                text = stringResource(R.string.search_in_book_title),
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.SemiBold,
            )
            OutlinedTextField(
                value = query,
                onValueChange = onQueryChange,
                placeholder = { Text(stringResource(R.string.search_keyword_placeholder)) },
                leadingIcon = { Icon(Icons.Outlined.Search, contentDescription = null) },
                trailingIcon = {
                    if (query.isNotEmpty()) {
                        IconButton(onClick = { onQueryChange("") }) {
                            Icon(Icons.Outlined.Close, contentDescription = stringResource(R.string.search_clear))
                        }
                    }
                },
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
            )
            if (isSearching) {
                Box(modifier = Modifier.fillMaxWidth().height(80.dp), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator()
                }
            } else if (query.isNotBlank() && results.isEmpty()) {
                Text(stringResource(R.string.search_no_results), style = MaterialTheme.typography.bodySmall)
            } else {
                val tocRefs = remember(toc) {
                    toc.map { TocRef(it.index.toInt(), it.href, it.page?.toInt()) }
                }
                LazyColumn(
                    modifier = Modifier
                        .fillMaxWidth()
                        .weight(1f),
                ) {
                    items(results) { hit ->
                        val secTitle = resolveOverlaySectionTitle(
                            isPdf = isPdf,
                            format = format,
                            sectionIndex = hit.sectionIndex.toInt(),
                            epubSpine = epubSpine,
                            toc = toc,
                            tocRefs = tocRefs,
                        )
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable { onSelectHit(hit) }
                                .padding(vertical = 8.dp),
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Text(
                                text = secTitle,
                                style = MaterialTheme.typography.labelMedium,
                                fontWeight = FontWeight.SemiBold,
                                color = contentColor.copy(alpha = 0.78f),
                            )
                            val highlightBg = contentColor.copy(alpha = 0.14f)
                            val annotatedSnippet = remember(hit.snippet, query, contentColor) {
                                val ranges = findSearchMatchRanges(hit.snippet, query)
                                buildAnnotatedString {
                                    append(hit.snippet)
                                    ranges.forEach { range ->
                                        val start = range.first.coerceIn(0, hit.snippet.length)
                                        val end = (range.last + 1).coerceIn(start, hit.snippet.length)
                                        if (end > start) {
                                            addStyle(
                                                style = SpanStyle(
                                                    fontWeight = FontWeight.Bold,
                                                    color = contentColor,
                                                    background = highlightBg,
                                                ),
                                                start = start,
                                                end = end,
                                            )
                                        }
                                    }
                                }
                            }
                            Text(
                                text = annotatedSnippet,
                                style = MaterialTheme.typography.bodySmall,
                                maxLines = 3,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        HorizontalDivider(color = contentColor.copy(alpha = 0.12f))
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReaderNotesSheet(
    notes: List<BookNoteDto>,
    toc: List<TocItemDto>,
    isPdf: Boolean,
    format: String = if (isPdf) "PDF" else "EPUB",
    epubSpine: List<String> = emptyList(),
    containerColor: Color = MaterialTheme.colorScheme.surface,
    contentColor: Color = MaterialTheme.colorScheme.onSurface,
    onJump: (BookNoteDto) -> Unit,
    onEdit: (BookNoteDto) -> Unit = {},
    onDelete: (BookNoteDto) -> Unit,
    onAddPageNote: (() -> Unit)? = null,
    onDismiss: () -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = false)
    // No "all" tab: the three real filters cover every kind of entry.
    var filterTab by remember { mutableStateOf("highlights") }
    val highlightCount = remember(notes) { notes.count { it.noteType != "bookmark" } }
    val noteCount = remember(notes) { notes.count { !it.noteText.isNullOrBlank() } }
    val bookmarkCount = remember(notes) { notes.count { it.noteType == "bookmark" } }
    val filteredNotes = remember(notes, filterTab) {
        when (filterTab) {
            "notes" -> notes.filter { !it.noteText.isNullOrBlank() }
            "bookmarks" -> notes.filter { it.noteType == "bookmark" }
            else -> notes.filter { it.noteType != "bookmark" }
        }
    }
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = containerColor,
        contentColor = contentColor,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .fillMaxHeight(0.92f)
                .navigationBarsPadding()
                .imePadding()
                .padding(horizontal = 20.dp)
                .padding(bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text(
                text = stringResource(R.string.panel_title_notes),
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.SemiBold,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )
            Spacer(Modifier.height(8.dp))
            HorizontalDivider(
                thickness = 0.5.dp,
                color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.08f),
            )
            Spacer(Modifier.height(10.dp))
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                FilterChip(
                    selected = filterTab == "highlights",
                    onClick = { filterTab = "highlights" },
                    label = { Text(stringResource(R.string.notes_filter_highlights_fmt, highlightCount)) },
                )
                FilterChip(
                    selected = filterTab == "notes",
                    onClick = { filterTab = "notes" },
                    label = { Text(stringResource(R.string.notes_filter_notes_fmt, noteCount)) },
                )
                FilterChip(
                    selected = filterTab == "bookmarks",
                    onClick = { filterTab = "bookmarks" },
                    label = { Text(stringResource(R.string.notes_filter_bookmarks_fmt, bookmarkCount)) },
                )
            }
            if (isPdf && onAddPageNote != null) {
                Button(
                    onClick = onAddPageNote,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(stringResource(R.string.reader_add_page_note))
                }
            }
            if (filteredNotes.isEmpty()) {
                Text(stringResource(R.string.notes_empty_hint), style = MaterialTheme.typography.bodySmall)
            } else {
                val tocRefs = remember(toc) {
                    toc.map { TocRef(it.index.toInt(), it.href, it.page?.toInt()) }
                }
                LazyColumn(
                    modifier = Modifier
                        .fillMaxWidth()
                        .weight(1f),
                ) {
                    items(filteredNotes, key = { it.noteId }) { note ->
                        val secTitle = resolveOverlaySectionTitle(
                            isPdf = isPdf,
                            format = format,
                            sectionIndex = note.sectionIndex.toInt(),
                            epubSpine = epubSpine,
                            toc = toc,
                            tocRefs = tocRefs,
                        )
                        val swatchColor = HIGHLIGHT_COLORS.firstOrNull { it.first == note.color }?.second
                            ?: Color(0xFFFFD54F)
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable { onJump(note) }
                                .padding(vertical = 8.dp),
                            verticalAlignment = Alignment.Top,
                        ) {
                            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    if (note.noteType == "bookmark") {
                                        Icon(
                                            Icons.Outlined.Bookmark,
                                            contentDescription = null,
                                            modifier = Modifier.size(14.dp),
                                            tint = contentColor.copy(alpha = 0.78f),
                                        )
                                    } else if (note.style == "underline") {
                                        Box(
                                            modifier = Modifier
                                                .width(14.dp)
                                                .height(3.dp)
                                                .clip(RoundedCornerShape(2.dp))
                                                .background(swatchColor),
                                        )
                                    } else {
                                        Box(
                                            modifier = Modifier
                                                .size(10.dp)
                                                .clip(CircleShape)
                                                .background(swatchColor),
                                        )
                                    }
                                    val styleTag = if (note.noteType == "bookmark") {
                                        stringResource(R.string.notes_bookmark_prefix_fmt, secTitle)
                                    } else if (note.locator.startsWith("page:")) {
                                        "${stringResource(R.string.note_type_label)} · $secTitle"
                                    } else {
                                        val kindLabel = stringResource(
                                            if (note.style == "underline") {
                                                R.string.note_editor_style_underline
                                            } else {
                                                R.string.note_editor_style_highlight
                                            },
                                        )
                                        "$kindLabel · $secTitle"
                                    }
                                    Text(
                                        text = styleTag,
                                        style = MaterialTheme.typography.labelMedium,
                                        fontWeight = FontWeight.SemiBold,
                                        color = contentColor.copy(alpha = 0.78f),
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                                note.quoteText?.let { q ->
                                    Text(
                                        text = q,
                                        style = MaterialTheme.typography.bodySmall,
                                        maxLines = 2,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                                note.noteText?.let { body ->
                                    Text(
                                        text = stringResource(R.string.notes_body_prefix_fmt, body),
                                        style = MaterialTheme.typography.bodySmall,
                                        fontWeight = FontWeight.Medium,
                                    )
                                }
                            }
                            if (note.noteType != "bookmark") {
                                IconButton(onClick = { onEdit(note) }) {
                                    Icon(Icons.Outlined.Edit, contentDescription = stringResource(R.string.action_edit))
                                }
                            }
                            IconButton(onClick = { onDelete(note) }) {
                                Icon(Icons.Outlined.Delete, contentDescription = stringResource(R.string.action_delete))
                            }
                        }
                        HorizontalDivider(color = contentColor.copy(alpha = 0.12f))
                    }
                }
            }
        }
    }
}

private data class SelectionPillAction(
    val icon: ImageVector,
    val label: String,
    val isDestructive: Boolean = false,
    val onClick: () -> Unit,
)

@Composable
fun SelectionActionPill(
    containerColor: Color = MaterialTheme.colorScheme.surfaceContainerHigh,
    contentColor: Color = MaterialTheme.colorScheme.onSurface,
    hasOverlappingHighlight: Boolean = false,
    translationAvailable: Boolean = false,
    onQuickHighlight: () -> Unit,
    onAddNote: () -> Unit,
    onReadFromHere: (() -> Unit)? = null,
    onCopy: () -> Unit,
    onTranslate: () -> Unit = {},
    onDeleteHighlight: () -> Unit = {},
    /// Non-null only when the selection is a dictionary word that may be
    /// collected; the action is hidden entirely otherwise.
    onCollectWord: (() -> Unit)? = null,
    onDismiss: () -> Unit,
    onShowAllActions: () -> Unit = {},
) {
    val actions = buildList {
        onCollectWord?.let { onCollect ->
            add(
                SelectionPillAction(
                    icon = Icons.Outlined.BookmarkAdd,
                    label = stringResource(R.string.selection_collect_word),
                    onClick = onCollect,
                ),
            )
        }
        add(
            SelectionPillAction(
                icon = Icons.Outlined.BorderColor,
                label = stringResource(R.string.selection_highlight),
                onClick = onQuickHighlight,
            ),
        )
        add(
            SelectionPillAction(
                icon = Icons.Outlined.ContentCopy,
                label = stringResource(R.string.selection_copy),
                onClick = onCopy,
            ),
        )
        if (translationAvailable) {
            add(
                SelectionPillAction(
                    icon = Icons.Outlined.Translate,
                    label = stringResource(R.string.selection_translate),
                    onClick = onTranslate,
                ),
            )
        }
        add(
            SelectionPillAction(
                icon = Icons.Outlined.EditNote,
                label = stringResource(R.string.selection_add_note),
                onClick = onAddNote,
            ),
        )
        if (onReadFromHere != null) {
            add(
                SelectionPillAction(
                    icon = Icons.Outlined.RecordVoiceOver,
                    label = stringResource(R.string.selection_read_from_here),
                    onClick = onReadFromHere,
                ),
            )
        }
        if (hasOverlappingHighlight) {
            add(
                SelectionPillAction(
                    icon = Icons.Outlined.Delete,
                    label = stringResource(R.string.selection_delete_highlight),
                    isDestructive = true,
                    onClick = onDeleteHighlight,
                ),
            )
        }
    }
    val hasOverflow = actions.size > 4
    val primaryActions = actions.take(4)

    Surface(
        shape = CircleShape,
        color = containerColor,
        contentColor = contentColor,
        border = BorderStroke(0.75.dp, contentColor.copy(alpha = 0.12f)),
        tonalElevation = 6.dp,
        shadowElevation = 10.dp,
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
        ) {
            primaryActions.forEachIndexed { index, action ->
                if (index > 0) {
                    SelectionPillDivider(contentColor)
                }
                SelectionPillActionItem(
                    icon = action.icon,
                    label = action.label,
                    contentColor = if (action.isDestructive) MaterialTheme.colorScheme.error else contentColor,
                    onClick = action.onClick,
                )
            }
            if (hasOverflow) {
                SelectionPillDivider(contentColor)
                Box(
                    modifier = Modifier
                        .clickable(onClick = onShowAllActions)
                        .padding(horizontal = 7.dp, vertical = 9.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                        contentDescription = stringResource(R.string.selection_more),
                        tint = contentColor.copy(alpha = 0.85f),
                        modifier = Modifier.size(18.dp),
                    )
                }
            }
        }
    }
}

@Composable
fun SelectionFullActionsCard(
    containerColor: Color = MaterialTheme.colorScheme.surfaceContainerHigh,
    contentColor: Color = MaterialTheme.colorScheme.onSurface,
    hasOverlappingHighlight: Boolean = false,
    translationAvailable: Boolean = false,
    onQuickHighlight: () -> Unit,
    onAddNote: () -> Unit,
    onReadFromHere: (() -> Unit)? = null,
    onCopy: () -> Unit,
    onTranslate: () -> Unit = {},
    onDeleteHighlight: () -> Unit = {},
    /// Non-null only when the selection is a collectible dictionary word.
    onCollectWord: (() -> Unit)? = null,
    maxHeightDp: Dp = 380.dp,
) {
    val actions = buildList {
        onCollectWord?.let { onCollect ->
            add(
                SelectionPillAction(
                    icon = Icons.Outlined.BookmarkAdd,
                    label = stringResource(R.string.selection_collect_word),
                    onClick = onCollect,
                ),
            )
        }
        add(
            SelectionPillAction(
                icon = Icons.Outlined.BorderColor,
                label = stringResource(R.string.selection_highlight),
                onClick = onQuickHighlight,
            ),
        )
        add(
            SelectionPillAction(
                icon = Icons.Outlined.EditNote,
                label = stringResource(R.string.selection_add_note),
                onClick = onAddNote,
            ),
        )
        if (translationAvailable) {
            add(
                SelectionPillAction(
                    icon = Icons.Outlined.Translate,
                    label = stringResource(R.string.selection_translate),
                    onClick = onTranslate,
                ),
            )
        }
        add(
            SelectionPillAction(
                icon = Icons.Outlined.ContentCopy,
                label = stringResource(R.string.selection_copy),
                onClick = onCopy,
            ),
        )
        if (onReadFromHere != null) {
            add(
                SelectionPillAction(
                    icon = Icons.Outlined.RecordVoiceOver,
                    label = stringResource(R.string.selection_read_from_here),
                    onClick = onReadFromHere,
                ),
            )
        }
        if (hasOverlappingHighlight) {
            add(
                SelectionPillAction(
                    icon = Icons.Outlined.Delete,
                    label = stringResource(R.string.selection_delete_highlight),
                    isDestructive = true,
                    onClick = onDeleteHighlight,
                ),
            )
        }
    }

    Surface(
        modifier = Modifier.width(224.dp),
        shape = RoundedCornerShape(16.dp),
        color = containerColor,
        contentColor = contentColor,
        border = BorderStroke(0.75.dp, contentColor.copy(alpha = 0.12f)),
        tonalElevation = 6.dp,
        shadowElevation = 12.dp,
    ) {
        Column(
            modifier = Modifier
                .heightIn(max = maxHeightDp.coerceAtLeast(120.dp))
                .verticalScroll(rememberScrollState())
                .padding(vertical = 6.dp),
        ) {
            actions.forEach { action ->
                val itemColor = if (action.isDestructive) MaterialTheme.colorScheme.error else contentColor
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable(onClick = action.onClick)
                        .padding(horizontal = 16.dp, vertical = 11.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Icon(
                        imageVector = action.icon,
                        contentDescription = null,
                        tint = itemColor,
                        modifier = Modifier.size(18.dp),
                    )
                    Text(
                        text = action.label,
                        style = MaterialTheme.typography.bodyMedium,
                        color = itemColor,
                        maxLines = 1,
                    )
                }
            }
        }
    }
}

@Composable
fun QuickHighlightColorBar(
    containerColor: Color = MaterialTheme.colorScheme.surfaceContainerHigh,
    contentColor: Color = MaterialTheme.colorScheme.onSurface,
    selectedColor: String,
    onSelectColor: (String) -> Unit,
    onDelete: () -> Unit,
) {
    Surface(
        shape = CircleShape,
        color = containerColor,
        contentColor = contentColor,
        border = BorderStroke(0.75.dp, contentColor.copy(alpha = 0.12f)),
        tonalElevation = 6.dp,
        shadowElevation = 10.dp,
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(9.dp),
        ) {
            Box(
                modifier = Modifier
                    .size(28.dp)
                    .clip(CircleShape)
                    .clickable(onClick = onDelete),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    imageVector = Icons.Outlined.Delete,
                    contentDescription = stringResource(R.string.selection_delete_highlight),
                    tint = MaterialTheme.colorScheme.error,
                    modifier = Modifier.size(18.dp),
                )
            }
            SelectionPillDivider(contentColor)
            HIGHLIGHT_COLORS.forEach { (id, color) ->
                val isSelected = id == selectedColor
                Box(
                    modifier = Modifier.size(26.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Surface(
                        onClick = { onSelectColor(id) },
                        modifier = Modifier.size(if (isSelected) 24.dp else 20.dp),
                        shape = CircleShape,
                        color = color,
                        border = BorderStroke(
                            if (isSelected) 2.dp else 0.75.dp,
                            contentColor.copy(alpha = if (isSelected) 0.82f else 0.16f),
                        ),
                    ) {}
                }
            }
        }
    }
}

@Composable
private fun SelectionPillDivider(contentColor: Color) {
    Box(
        modifier = Modifier
            .width(0.75.dp)
            .height(18.dp)
            .background(contentColor.copy(alpha = 0.14f)),
    )
}

@Composable
private fun SelectionPillActionItem(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    label: String,
    contentColor: Color,
    onClick: () -> Unit,
) {
    Row(
        modifier = Modifier
            .clickable(onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = contentColor,
            modifier = Modifier.size(14.dp),
        )
        Text(
            text = label,
            style = MaterialTheme.typography.labelMedium,
            fontWeight = FontWeight.Medium,
            color = contentColor,
            maxLines = 1,
        )
    }
}

@Composable
fun NoteEditorDialog(
    quote: String?,
    existingNote: BookNoteDto?,
    isPageNote: Boolean = false,
    defaultTitle: String? = null,
    defaultColor: String = "yellow",
    onDismiss: () -> Unit,
    onSave: (title: String?, color: String, style: String, noteText: String?) -> Unit,
    onDeleteExisting: (() -> Unit)?,
) {
    var titleText by remember(existingNote?.noteId, isPageNote) {
        mutableStateOf(if (isPageNote) existingNote?.quoteText.orEmpty() else "")
    }
    var noteText by remember(existingNote?.noteId) { mutableStateOf(existingNote?.noteText.orEmpty()) }
    var color by remember(existingNote?.noteId, defaultColor) { mutableStateOf(existingNote?.color ?: defaultColor) }
    var style by remember(existingNote?.noteId) { mutableStateOf(existingNote?.style ?: "highlight") }
    val selectedAccent = remember(color) {
        HIGHLIGHT_COLORS.firstOrNull { it.first == color }?.second ?: Color(0xFFF6D55C)
    }
    val isTablet = rememberDeviceLayoutClass().isTabletLike()

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Surface(
            modifier = Modifier
                .fillMaxWidth(0.92f)
                .widthIn(max = 620.dp)
                .fillMaxHeight(0.74f)
                .heightIn(min = 420.dp, max = 660.dp)
                .imePadding(),
            shape = RoundedCornerShape(20.dp),
            color = MaterialTheme.colorScheme.surface,
            tonalElevation = 6.dp,
            shadowElevation = 12.dp,
        ) {
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(horizontal = 16.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                // Compact header row
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Text(
                            text = stringResource(if (existingNote == null) R.string.note_editor_new else R.string.note_editor_edit),
                            style = MaterialTheme.typography.titleLarge,
                            fontWeight = FontWeight.SemiBold,
                        )
                        if (isTablet) {
                            NoteColorPickerRow(
                                selectedColor = color,
                                onSelectColor = { color = it },
                            )
                        }
                    }
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        if (onDeleteExisting != null) {
                            IconButton(
                                onClick = onDeleteExisting,
                                modifier = Modifier.size(34.dp),
                            ) {
                                Icon(
                                    imageVector = Icons.Outlined.Delete,
                                    contentDescription = stringResource(R.string.action_delete),
                                    tint = MaterialTheme.colorScheme.error,
                                    modifier = Modifier.size(19.dp),
                                )
                            }
                        }
                        TextButton(onClick = onDismiss) {
                            Text(stringResource(R.string.action_cancel))
                        }
                        Button(
                            onClick = { onSave(if (isPageNote) titleText else null, color, style, noteText) },
                            shape = RoundedCornerShape(10.dp),
                        ) {
                            Text(stringResource(R.string.action_save))
                        }
                    }
                }

                // Compact quote callout or page-note title
                if (isPageNote) {
                    OutlinedTextField(
                        value = titleText,
                        onValueChange = { titleText = it },
                        placeholder = {
                            Text(defaultTitle ?: stringResource(R.string.note_editor_title_hint))
                        },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                } else {
                    val qText = existingNote?.quoteText ?: quote
                    if (!qText.isNullOrBlank()) {
                        Surface(
                            modifier = Modifier.fillMaxWidth(),
                            shape = RoundedCornerShape(8.dp),
                            color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f),
                        ) {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .height(IntrinsicSize.Min)
                                    .padding(horizontal = 12.dp, vertical = 9.dp),
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                                verticalAlignment = Alignment.Top,
                            ) {
                                Box(
                                    modifier = Modifier
                                        .width(3.5.dp)
                                        .fillMaxHeight()
                                        .clip(RoundedCornerShape(2.dp))
                                        .background(selectedAccent),
                                )
                                Box(
                                    modifier = Modifier
                                        .weight(1f)
                                        .heightIn(max = 124.dp)
                                        .verticalScroll(rememberScrollState()),
                                ) {
                                    Text(
                                        text = qText,
                                        style = MaterialTheme.typography.bodyMedium,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            }
                        }
                    }
                }

                // Expanded primary note text area occupying the majority of the dialog
                OutlinedTextField(
                    value = noteText,
                    onValueChange = { noteText = it },
                    placeholder = {
                        Text(
                            stringResource(
                                if (isPageNote) R.string.note_editor_page_note_hint else R.string.note_editor_hint,
                            ),
                        )
                    },
                    modifier = Modifier
                        .fillMaxWidth()
                        .weight(1f),
                    shape = RoundedCornerShape(12.dp),
                )

                // Compact single-row color selector footer on phone; on tablet, colors sit beside the title
                if (!isTablet) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.Start,
                    ) {
                        NoteColorPickerRow(
                            selectedColor = color,
                            onSelectColor = { color = it },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun NoteColorPickerRow(
    selectedColor: String,
    onSelectColor: (String) -> Unit,
) {
    Row(
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        HIGHLIGHT_COLORS.forEach { (id, c) ->
            val isSelected = selectedColor == id
            Surface(
                onClick = { onSelectColor(id) },
                modifier = Modifier.size(if (isSelected) 24.dp else 20.dp),
                shape = CircleShape,
                color = c,
                border = if (isSelected) {
                    BorderStroke(2.dp, MaterialTheme.colorScheme.onSurface.copy(alpha = 0.78f))
                } else {
                    null
                },
            ) {}
        }
    }
}

internal enum class TranslationCardPlacement {
    BELOW,
    ABOVE,
    FALLBACK,
}

internal data class TranslationCardLayout(
    val cardWidthDp: Float,
    val startXDp: Float,
    val placement: TranslationCardPlacement,
    val topPadDp: Float,
    val bottomPadDp: Float,
    val maxBodyHeightDp: Float,
)

internal fun computeTranslationCardLayout(
    viewportWidthDp: Float,
    viewportHeightDp: Float,
    anchorX: Float,
    anchorTopY: Float,
    anchorBottomY: Float,
    measuredTextWidthDp: Float?,
    marginDp: Float = 16f,
    gapDp: Float = 16f,
    horizontalPaddingDp: Float = 28f,
    textWidthBufferDp: Float = 12f,
    minCardWidthCapDp: Float = 240f,
    maxCardWidthCapDp: Float = 380f,
    headerOverheadDp: Float = 74f,
    minPreferredSpaceDp: Float = 188f,
    minViableSpaceDp: Float = 132f,
): TranslationCardLayout {
    val vw = viewportWidthDp.coerceAtLeast(1f)
    val vh = viewportHeightDp.coerceAtLeast(1f)
    val availableMaxW = (vw - marginDp * 2f).coerceAtLeast(160f)
    val maxCardW = minOf(maxCardWidthCapDp, availableMaxW)
    val minCardW = minOf(maxCardW, minCardWidthCapDp)

    val cardW = if (measuredTextWidthDp != null && measuredTextWidthDp > 0f) {
        (ceil(measuredTextWidthDp.toDouble()).toFloat() + horizontalPaddingDp + textWidthBufferDp)
            .coerceIn(minCardW, maxCardW)
    } else {
        minCardW
    }

    val ax = anchorX.coerceIn(0f, 1f) * vw
    val startXDp = (ax - cardW / 2f).coerceIn(marginDp, (vw - cardW - marginDp).coerceAtLeast(marginDp))

    val clampedTop = anchorTopY.coerceIn(0f, 1f)
    val clampedBottom = anchorBottomY.coerceIn(clampedTop, 1f)
    val anchorTopDp = clampedTop * vh
    val anchorBottomDp = clampedBottom * vh

    val spaceBelow = (vh - marginDp - (anchorBottomDp + gapDp)).coerceAtLeast(0f)
    val spaceAbove = ((anchorTopDp - gapDp) - marginDp).coerceAtLeast(0f)

    val placeBelow = spaceBelow >= minPreferredSpaceDp || (spaceBelow >= minViableSpaceDp && spaceBelow >= spaceAbove)
    val placeAbove = !placeBelow && spaceAbove >= minViableSpaceDp

    val bodyCapByViewport = if (vh >= 700f) {
        minOf(260f, floor((vh * 0.40f).toDouble()).toFloat())
    } else {
        minOf(240f, floor((vh * 0.38f).toDouble()).toFloat())
    }
    val maxBodyCap = bodyCapByViewport.coerceAtLeast(72f)

    return when {
        placeBelow -> {
            val topPadDp = (anchorBottomDp + gapDp).coerceIn(
                marginDp,
                (vh - marginDp - minViableSpaceDp).coerceAtLeast(marginDp),
            )
            val bottomPadDp = marginDp
            val availableH = (vh - topPadDp - bottomPadDp).coerceAtLeast(0f)
            val maxBodyHeightDp = minOf(maxBodyCap, availableH - headerOverheadDp).coerceAtLeast(44f)
            TranslationCardLayout(
                cardWidthDp = cardW,
                startXDp = startXDp,
                placement = TranslationCardPlacement.BELOW,
                topPadDp = topPadDp,
                bottomPadDp = bottomPadDp,
                maxBodyHeightDp = maxBodyHeightDp,
            )
        }
        placeAbove -> {
            val bottomEdge = (anchorTopDp - gapDp).coerceIn(
                marginDp + minViableSpaceDp,
                (vh - marginDp).coerceAtLeast(marginDp + minViableSpaceDp),
            )
            val bottomPadDp = (vh - bottomEdge).coerceAtLeast(marginDp)
            val topPadDp = marginDp
            val availableH = (vh - topPadDp - bottomPadDp).coerceAtLeast(0f)
            val maxBodyHeightDp = minOf(maxBodyCap, availableH - headerOverheadDp).coerceAtLeast(44f)
            TranslationCardLayout(
                cardWidthDp = cardW,
                startXDp = startXDp,
                placement = TranslationCardPlacement.ABOVE,
                topPadDp = topPadDp,
                bottomPadDp = bottomPadDp,
                maxBodyHeightDp = maxBodyHeightDp,
            )
        }
        else -> {
            val topPadDp = marginDp
            val bottomPadDp = marginDp
            val availableH = (vh - topPadDp - bottomPadDp).coerceAtLeast(0f)
            val maxBodyHeightDp = minOf(maxBodyCap, availableH - headerOverheadDp).coerceAtLeast(44f)
            TranslationCardLayout(
                cardWidthDp = cardW,
                startXDp = startXDp,
                placement = TranslationCardPlacement.FALLBACK,
                topPadDp = topPadDp,
                bottomPadDp = bottomPadDp,
                maxBodyHeightDp = maxBodyHeightDp,
            )
        }
    }
}

@Composable
fun TranslationCard(
    card: TranslationCardState,
    isOffline: Boolean,
    viewportSize: IntSize,
    containerColor: Color,
    contentColor: Color,
    onSelectTargetLang: (String) -> Unit,
    onCopy: (String) -> Unit,
    onRetry: () -> Unit,
    onDismiss: () -> Unit,
) {
    val isZh = java.util.Locale.getDefault().language.startsWith("zh")
    var showLangMenu by remember { mutableStateOf(false) }
    val density = LocalDensity.current
    val viewportWDp = with(density) { viewportSize.width.coerceAtLeast(1).toDp().value }
    val viewportHDp = with(density) { viewportSize.height.coerceAtLeast(1).toDp().value }
    val offlineMsg = stringResource(R.string.translation_offline_msg)
    val bodyTextStyle = MaterialTheme.typography.bodyMedium
    val errorTextStyle = MaterialTheme.typography.bodySmall
    val textMeasurer = rememberTextMeasurer()

    val measureText = card.translatedText
        ?: card.errorMessage?.let { if (isOffline) offlineMsg else it }
        ?: card.sourceText
    val activeStyle = if (card.translatedText == null && card.errorMessage != null) errorTextStyle else bodyTextStyle
    val maxCardInnerPx = with(density) {
        (minOf(380f, (viewportWDp - 32f).coerceAtLeast(160f)) - 28f).coerceAtLeast(1f).dp.toPx()
    }
    val measuredTextWidthDp: Float? = remember(measureText, activeStyle, maxCardInnerPx, density) {
        if (measureText.isEmpty()) {
            null
        } else {
            var maxW = 0f
            var measuredCount = 0
            for (rawLine in measureText.split('\n')) {
                val trimmed = rawLine.trimEnd('\r')
                if (trimmed.isEmpty()) continue
                val sample = if (trimmed.length > 120) trimmed.substring(0, 120) else trimmed
                val w = textMeasurer.measure(
                    text = sample,
                    style = activeStyle,
                    softWrap = false,
                    maxLines = 1,
                ).size.width.toFloat()
                if (w > maxW) maxW = w
                if (maxW >= maxCardInnerPx) break
                measuredCount += 1
                if (measuredCount >= 20) break
            }
            if (maxW > 0f) with(density) { maxW.toDp().value } else null
        }
    }

    val layout = computeTranslationCardLayout(
        viewportWidthDp = viewportWDp,
        viewportHeightDp = viewportHDp,
        anchorX = card.anchorX,
        anchorTopY = card.anchorTopY,
        anchorBottomY = card.anchorBottomY,
        measuredTextWidthDp = measuredTextWidthDp,
    )

    // Non-modal & edge-anchored near the source text: the edge facing the selection never jumps across states.
    Box(modifier = Modifier.fillMaxSize()) {
        val placementModifier = when (layout.placement) {
            TranslationCardPlacement.BELOW -> {
                Modifier
                    .align(Alignment.TopStart)
                    .padding(
                        start = layout.startXDp.dp,
                        top = layout.topPadDp.dp,
                        bottom = layout.bottomPadDp.dp,
                    )
            }
            TranslationCardPlacement.ABOVE, TranslationCardPlacement.FALLBACK -> {
                Modifier
                    .align(Alignment.BottomStart)
                    .padding(
                        start = layout.startXDp.dp,
                        top = layout.topPadDp.dp,
                        bottom = layout.bottomPadDp.dp,
                    )
            }
        }
        Surface(
            modifier = placementModifier
                .width(layout.cardWidthDp.dp)
                .clickable(
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null,
                    onClick = {},
                ),
            shape = RoundedCornerShape(14.dp),
            color = containerColor,
            contentColor = contentColor,
            shadowElevation = 10.dp,
            tonalElevation = 2.dp,
            border = BorderStroke(1.dp, contentColor.copy(alpha = 0.14f)),
        ) {
            Column(modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(modifier = Modifier.weight(1f)) {
                        Text(
                            text = com.eidnoat.reader.ui.settings.TranslationHelpers.targetLangDisplayName(card.targetLang, isZh) + " ▾",
                            style = MaterialTheme.typography.labelLarge,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.primary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier
                                .clickable(enabled = !card.isLoading) { showLangMenu = true }
                                .padding(vertical = 2.dp, horizontal = 2.dp),
                        )
                        DropdownMenu(
                            expanded = showLangMenu,
                            onDismissRequest = { showLangMenu = false },
                        ) {
                            com.eidnoat.reader.ui.settings.TranslationHelpers.COMMON_TARGET_LANGS.forEach { code ->
                                DropdownMenuItem(
                                    text = {
                                        Row(
                                            modifier = Modifier.fillMaxWidth(),
                                            verticalAlignment = Alignment.CenterVertically,
                                        ) {
                                            Text(
                                                com.eidnoat.reader.ui.settings.TranslationHelpers.targetLangDisplayName(code, isZh),
                                                modifier = Modifier.weight(1f),
                                            )
                                            if (code == card.targetLang) {
                                                Icon(
                                                    imageVector = Icons.Outlined.Check,
                                                    contentDescription = null,
                                                    modifier = Modifier.size(18.dp),
                                                )
                                            }
                                        }
                                    },
                                    onClick = {
                                        showLangMenu = false
                                        if (code != card.targetLang) {
                                            onSelectTargetLang(code)
                                        }
                                    },
                                )
                            }
                        }
                    }
                    if (card.translatedText != null) {
                        IconButton(
                            onClick = { onCopy(card.translatedText) },
                            modifier = Modifier.size(28.dp),
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.ContentCopy,
                                contentDescription = stringResource(R.string.selection_copy),
                                tint = contentColor.copy(alpha = 0.8f),
                                modifier = Modifier.size(16.dp),
                            )
                        }
                    }
                    IconButton(
                        onClick = onDismiss,
                        modifier = Modifier.size(28.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Close,
                            contentDescription = stringResource(R.string.action_close),
                            tint = contentColor.copy(alpha = 0.72f),
                            modifier = Modifier.size(17.dp),
                        )
                    }
                }
                HorizontalDivider(
                    modifier = Modifier.padding(vertical = 8.dp),
                    color = contentColor.copy(alpha = 0.12f),
                )
                when {
                    card.isLoading -> {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 18.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            CircularProgressIndicator(modifier = Modifier.size(24.dp), strokeWidth = 2.5.dp)
                        }
                    }
                    card.errorMessage != null -> {
                        val errScrollState = key(card.requestId) { rememberScrollState() }
                        Column(
                            modifier = Modifier.weight(1f, fill = false),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Box(
                                modifier = Modifier
                                    .weight(1f, fill = false)
                                    .fillMaxWidth()
                                    .heightIn(max = (layout.maxBodyHeightDp - 44f).coerceAtLeast(44f).dp)
                                    .verticalScroll(errScrollState),
                            ) {
                                SelectionContainer {
                                    Text(
                                        text = if (isOffline) offlineMsg else card.errorMessage,
                                        style = errorTextStyle,
                                        color = MaterialTheme.colorScheme.error,
                                        modifier = Modifier.fillMaxWidth(),
                                    )
                                }
                            }
                            TextButton(
                                enabled = !isOffline,
                                onClick = onRetry,
                            ) {
                                Text(stringResource(R.string.translation_retry_btn))
                            }
                        }
                    }
                    card.translatedText != null -> {
                        val scrollState = key(card.requestId) { rememberScrollState() }
                        Box(
                            modifier = Modifier
                                .weight(1f, fill = false)
                                .fillMaxWidth()
                                .heightIn(max = layout.maxBodyHeightDp.dp)
                                .verticalScroll(scrollState),
                        ) {
                            SelectionContainer {
                                Text(
                                    text = card.translatedText,
                                    style = bodyTextStyle,
                                    color = contentColor,
                                    modifier = Modifier.fillMaxWidth(),
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
fun InlineFootnotePopover(
    popup: FootnotePopupState,
    viewportSize: IntSize,
    containerColor: Color,
    contentColor: Color,
    onDismiss: () -> Unit,
) {
    val cleanTitle = when {
        popup.title.isBlank() -> stringResource(R.string.footnote_default_title)
        popup.title.startsWith("#") -> "${stringResource(R.string.footnote_default_title)} ${popup.title}"
        else -> popup.title
    }
    var cardSize by remember { mutableStateOf(IntSize.Zero) }
    val density = LocalDensity.current
    val gapPx = with(density) { 8.dp.roundToPx() }
    val marginPx = with(density) { 14.dp.roundToPx() }
    val (offsetX, offsetY) = remember(popup, viewportSize, cardSize, gapPx, marginPx) {
        computeFootnotePopoverOffset(
            viewportW = viewportSize.width,
            viewportH = viewportSize.height,
            cardW = cardSize.width,
            cardH = cardSize.height,
            anchorNormX = popup.anchorX,
            anchorTopNormY = popup.anchorTopY,
            anchorBottomNormY = popup.anchorBottomY,
            gapPx = gapPx,
            marginPx = marginPx,
        )
    }

    Box(modifier = Modifier.fillMaxSize()) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .clickable(
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null,
                    onClick = onDismiss,
                ),
        )
        Surface(
            modifier = Modifier
                .offset { IntOffset(offsetX, offsetY) }
                .widthIn(min = 220.dp, max = 330.dp)
                .onSizeChanged { cardSize = it }
                .clickable(
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null,
                    onClick = {},
                ),
            shape = androidx.compose.foundation.shape.RoundedCornerShape(14.dp),
            color = containerColor,
            contentColor = contentColor,
            shadowElevation = 10.dp,
            tonalElevation = 2.dp,
            border = androidx.compose.foundation.BorderStroke(1.dp, contentColor.copy(alpha = 0.14f)),
        ) {
            Column(modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = cleanTitle,
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.Bold,
                        color = contentColor,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                    Box(
                        modifier = Modifier
                            .clickable(onClick = onDismiss)
                            .padding(start = 8.dp, top = 2.dp, bottom = 2.dp, end = 2.dp),
                    ) {
                        Text(
                            text = stringResource(R.string.action_close),
                            style = MaterialTheme.typography.labelMedium,
                            fontWeight = FontWeight.SemiBold,
                            color = contentColor.copy(alpha = 0.72f),
                        )
                    }
                }
                androidx.compose.material3.HorizontalDivider(
                    modifier = Modifier.padding(vertical = 8.dp),
                    color = contentColor.copy(alpha = 0.12f),
                )
                Text(
                    text = popup.body,
                    style = MaterialTheme.typography.bodyMedium,
                    color = contentColor,
                    modifier = Modifier
                        .heightIn(max = 220.dp)
                        .verticalScroll(rememberScrollState()),
                )
            }
        }
    }
}

@Composable
fun EpubImageLightboxDialog(
    imageUrl: String,
    bookId: String,
    onDismiss: () -> Unit,
) {
    var scale by remember { mutableFloatStateOf(1f) }
    val bitmap by produceState<android.graphics.Bitmap?>(initialValue = null, imageUrl, bookId) {
        value = withContext(Dispatchers.IO) {
            runCatching {
                val uri = Uri.parse(imageUrl)
                val path = uri.path.orEmpty()
                val prefix = "/book/$bookId/epub/"
                if (path.startsWith(prefix)) {
                    val href = Uri.decode(path.removePrefix(prefix))
                    val res = ReaderCoreHolder.engine().readEpubResource(bookId, href)
                    decodeSampledBitmap(res.bytes, maxDim = 2048)
                } else {
                    null
                }
            }.getOrNull()
        }
    }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(Color.Black.copy(alpha = 0.92f))
                .clickable(onClick = onDismiss)
                .pointerInput(Unit) {
                    detectTransformGestures { _, _, zoom, _ ->
                        scale = (scale * zoom).coerceIn(1f, 4f)
                    }
                },
            contentAlignment = Alignment.Center,
        ) {
            val bmp = bitmap
            if (bmp == null) {
                CircularProgressIndicator(color = Color.White)
            } else {
                Image(
                    bitmap = bmp.asImageBitmap(),
                    contentDescription = stringResource(R.string.image_lightbox_desc),
                    contentScale = ContentScale.Fit,
                    modifier = Modifier
                        .fillMaxWidth()
                        .graphicsLayer(scaleX = scale, scaleY = scale),
                )
            }
            IconButton(
                onClick = onDismiss,
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .padding(16.dp),
            ) {
                Icon(
                    Icons.Outlined.Close,
                    contentDescription = stringResource(R.string.image_lightbox_close),
                    tint = Color.White,
                )
            }
        }
    }
}

private fun decodeSampledBitmap(bytes: ByteArray, maxDim: Int): android.graphics.Bitmap? {
    val boundsOpts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, boundsOpts)
    val srcW = boundsOpts.outWidth
    val srcH = boundsOpts.outHeight
    var sampleSize = 1
    if (srcW > maxDim || srcH > maxDim) {
        while ((srcW / sampleSize) > maxDim || (srcH / sampleSize) > maxDim) {
            sampleSize *= 2
        }
    }
    val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
    return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, decodeOpts)
}
