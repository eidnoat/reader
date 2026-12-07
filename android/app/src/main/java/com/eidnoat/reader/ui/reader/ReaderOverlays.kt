package com.eidnoat.reader.ui.reader

import android.graphics.BitmapFactory
import android.net.Uri
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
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
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material.icons.outlined.Bookmark
import androidx.compose.material.icons.outlined.BorderColor
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.EditNote
import androidx.compose.material.icons.outlined.FormatUnderlined
import androidx.compose.material.icons.outlined.IosShare
import androidx.compose.material.icons.outlined.RecordVoiceOver
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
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
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.widthIn
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.eidnoat.reader.R
import com.eidnoat.reader.core.ReaderCoreHolder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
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
            Text(
                text = stringResource(R.string.toc_title_count_fmt, toc.size),
                style = MaterialTheme.typography.titleMedium,
                fontWeight = FontWeight.SemiBold,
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
                style = MaterialTheme.typography.titleMedium,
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
    onExportMarkdown: () -> Unit,
    onDismiss: () -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = false)
    var filterTab by remember { mutableStateOf("all") }
    val highlightCount = remember(notes) { notes.count { it.noteType != "bookmark" } }
    val noteCount = remember(notes) { notes.count { !it.noteText.isNullOrBlank() } }
    val bookmarkCount = remember(notes) { notes.count { it.noteType == "bookmark" } }
    val filteredNotes = remember(notes, filterTab) {
        when (filterTab) {
            "highlights" -> notes.filter { it.noteType != "bookmark" }
            "notes" -> notes.filter { !it.noteText.isNullOrBlank() }
            "bookmarks" -> notes.filter { it.noteType == "bookmark" }
            else -> notes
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
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = stringResource(R.string.notes_title_count_fmt, notes.size),
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                )
                TextButton(onClick = onExportMarkdown, enabled = notes.isNotEmpty()) {
                    Icon(Icons.Outlined.IosShare, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(4.dp))
                    Text(stringResource(R.string.notes_export_markdown))
                }
            }
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                FilterChip(
                    selected = filterTab == "all",
                    onClick = { filterTab = "all" },
                    label = { Text(stringResource(R.string.notes_filter_all_fmt, notes.size)) },
                )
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

private enum class SelectionMenuMode {
    Capsule,
    Colors,
    Expanded,
}

@Composable
fun SelectionActionPill(
    containerColor: Color = MaterialTheme.colorScheme.surfaceContainerHigh,
    contentColor: Color = MaterialTheme.colorScheme.onSurface,
    hasOverlappingHighlight: Boolean = false,
    onHighlightColor: (String, String) -> Unit,
    onAddNote: () -> Unit,
    onSearch: () -> Unit = {},
    onReadFromHere: (() -> Unit)? = null,
    onCopy: () -> Unit,
    onDeleteHighlight: () -> Unit = {},
    @Suppress("UNUSED_PARAMETER") onDismiss: () -> Unit = {},
) {
    var menuMode by remember { mutableStateOf(SelectionMenuMode.Capsule) }
    var underlineMode by remember { mutableStateOf(false) }
    val frostedBg = containerColor.copy(alpha = 0.94f)
    val borderStroke = BorderStroke(0.75.dp, contentColor.copy(alpha = 0.15f))

    when (menuMode) {
        SelectionMenuMode.Capsule -> {
            Surface(
                shape = RoundedCornerShape(999.dp),
                color = frostedBg,
                contentColor = contentColor,
                border = borderStroke,
                tonalElevation = 4.dp,
                shadowElevation = 10.dp,
            ) {
                Row(
                    modifier = Modifier
                        .height(38.dp)
                        .horizontalScroll(rememberScrollState())
                        .padding(horizontal = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    CapsuleActionButton(
                        title = stringResource(R.string.selection_highlight),
                        onClick = { menuMode = SelectionMenuMode.Colors },
                    )
                    CapsuleVerticalDivider(contentColor)
                    CapsuleActionButton(
                        title = stringResource(R.string.selection_add_note),
                        onClick = onAddNote,
                    )
                    CapsuleVerticalDivider(contentColor)
                    CapsuleActionButton(
                        title = stringResource(R.string.reader_hud_search),
                        onClick = onSearch,
                    )
                    CapsuleVerticalDivider(contentColor)
                    CapsuleActionButton(
                        title = stringResource(R.string.selection_copy),
                        onClick = onCopy,
                    )
                    CapsuleVerticalDivider(contentColor)
                    Box(
                        modifier = Modifier
                            .width(32.dp)
                            .fillMaxHeight()
                            .clickable { menuMode = SelectionMenuMode.Expanded },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            imageVector = Icons.AutoMirrored.Outlined.KeyboardArrowRight,
                            contentDescription = stringResource(R.string.selection_more),
                            modifier = Modifier.size(18.dp),
                        )
                    }
                }
            }
        }
        SelectionMenuMode.Colors -> {
            Surface(
                shape = RoundedCornerShape(999.dp),
                color = frostedBg,
                contentColor = contentColor,
                border = borderStroke,
                tonalElevation = 4.dp,
                shadowElevation = 10.dp,
            ) {
                Row(
                    modifier = Modifier
                        .horizontalScroll(rememberScrollState())
                        .padding(horizontal = 8.dp, vertical = 5.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Box(
                        modifier = Modifier
                            .size(28.dp)
                            .clip(CircleShape)
                            .clickable { menuMode = SelectionMenuMode.Capsule },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            imageVector = Icons.AutoMirrored.Outlined.KeyboardArrowLeft,
                            contentDescription = stringResource(R.string.selection_back),
                            modifier = Modifier.size(18.dp),
                        )
                    }
                    CapsuleVerticalDivider(contentColor)
                    HIGHLIGHT_COLORS.forEach { (id, color) ->
                        Box(
                            modifier = Modifier
                                .heightIn(min = 28.dp)
                                .clickable {
                                    onHighlightColor(id, if (underlineMode) "underline" else "highlight")
                                },
                            contentAlignment = Alignment.Center,
                        ) {
                            Column(
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(2.dp),
                            ) {
                                Box(
                                    modifier = Modifier
                                        .size(22.dp)
                                        .clip(CircleShape)
                                        .background(color)
                                        .border(0.75.dp, contentColor.copy(alpha = 0.20f), CircleShape),
                                )
                                if (underlineMode) {
                                    Box(
                                        modifier = Modifier
                                            .width(14.dp)
                                            .height(2.5.dp)
                                            .clip(RoundedCornerShape(999.dp))
                                            .background(color),
                                    )
                                }
                            }
                        }
                    }
                    CapsuleVerticalDivider(contentColor)
                    Box(
                        modifier = Modifier
                            .size(30.dp)
                            .clip(RoundedCornerShape(8.dp))
                            .background(if (underlineMode) contentColor.copy(alpha = 0.16f) else Color.Transparent)
                            .clickable { underlineMode = !underlineMode },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.FormatUnderlined,
                            contentDescription = stringResource(R.string.selection_underline),
                            modifier = Modifier.size(18.dp),
                        )
                    }
                    if (hasOverlappingHighlight) {
                        Box(
                            modifier = Modifier
                                .size(28.dp)
                                .clip(CircleShape)
                                .clickable(onClick = onDeleteHighlight),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.Delete,
                                contentDescription = stringResource(R.string.selection_delete_highlight),
                                tint = MaterialTheme.colorScheme.error,
                                modifier = Modifier.size(18.dp),
                            )
                        }
                    }
                }
            }
        }
        SelectionMenuMode.Expanded -> {
            Surface(
                shape = RoundedCornerShape(14.dp),
                color = frostedBg,
                contentColor = contentColor,
                border = borderStroke,
                tonalElevation = 4.dp,
                shadowElevation = 12.dp,
            ) {
                Column(modifier = Modifier.width(228.dp)) {
                    ExpandedSelectionMenuRow(
                        title = stringResource(R.string.selection_highlight),
                        icon = Icons.Outlined.BorderColor,
                        contentColor = contentColor,
                        onClick = { menuMode = SelectionMenuMode.Colors },
                    )
                    HorizontalDivider(thickness = 0.5.dp, color = contentColor.copy(alpha = 0.12f))
                    ExpandedSelectionMenuRow(
                        title = stringResource(R.string.selection_add_note),
                        icon = Icons.Outlined.EditNote,
                        contentColor = contentColor,
                        onClick = onAddNote,
                    )
                    if (hasOverlappingHighlight) {
                        HorizontalDivider(thickness = 0.5.dp, color = contentColor.copy(alpha = 0.12f))
                        ExpandedSelectionMenuRow(
                            title = stringResource(R.string.selection_delete_highlight),
                            icon = Icons.Outlined.Delete,
                            contentColor = contentColor,
                            tint = MaterialTheme.colorScheme.error,
                            onClick = onDeleteHighlight,
                        )
                    }

                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(6.dp)
                            .background(contentColor.copy(alpha = 0.08f)),
                    )

                    ExpandedSelectionMenuRow(
                        title = stringResource(R.string.selection_copy),
                        icon = Icons.Outlined.ContentCopy,
                        contentColor = contentColor,
                        onClick = onCopy,
                    )
                    HorizontalDivider(thickness = 0.5.dp, color = contentColor.copy(alpha = 0.12f))
                    ExpandedSelectionMenuRow(
                        title = stringResource(R.string.reader_hud_search),
                        icon = Icons.Outlined.Search,
                        contentColor = contentColor,
                        onClick = onSearch,
                    )
                    if (onReadFromHere != null) {
                        HorizontalDivider(thickness = 0.5.dp, color = contentColor.copy(alpha = 0.12f))
                        ExpandedSelectionMenuRow(
                            title = stringResource(R.string.selection_read_from_here),
                            icon = Icons.Outlined.RecordVoiceOver,
                            contentColor = contentColor,
                            onClick = onReadFromHere,
                        )
                    }

                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(6.dp)
                            .background(contentColor.copy(alpha = 0.08f)),
                    )

                    ExpandedSelectionMenuRow(
                        title = stringResource(R.string.selection_back),
                        icon = Icons.AutoMirrored.Outlined.KeyboardArrowLeft,
                        contentColor = contentColor,
                        onClick = { menuMode = SelectionMenuMode.Capsule },
                    )
                }
            }
        }
    }
}

@Composable
private fun CapsuleActionButton(
    title: String,
    onClick: () -> Unit,
) {
    Box(
        modifier = Modifier
            .fillMaxHeight()
            .clickable(onClick = onClick)
            .padding(horizontal = 10.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = title,
            style = MaterialTheme.typography.labelMedium,
            fontWeight = FontWeight.Medium,
            maxLines = 1,
        )
    }
}

@Composable
private fun CapsuleVerticalDivider(contentColor: Color) {
    Box(
        modifier = Modifier
            .width(0.75.dp)
            .height(18.dp)
            .background(contentColor.copy(alpha = 0.16f)),
    )
}

@Composable
private fun ExpandedSelectionMenuRow(
    title: String,
    icon: ImageVector,
    contentColor: Color,
    tint: Color? = null,
    onClick: () -> Unit,
) {
    val labelColor = tint ?: contentColor
    val iconColor = tint ?: contentColor.copy(alpha = 0.82f)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(
            text = title,
            style = MaterialTheme.typography.bodyMedium,
            color = labelColor,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        Spacer(Modifier.width(8.dp))
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = iconColor,
            modifier = Modifier.size(18.dp),
        )
    }
}

@Composable
fun NoteEditorDialog(
    quote: String?,
    existingNote: BookNoteDto?,
    isPageNote: Boolean = false,
    defaultTitle: String? = null,
    onDismiss: () -> Unit,
    onSave: (title: String?, color: String, style: String, noteText: String?) -> Unit,
    onDeleteExisting: (() -> Unit)?,
) {
    var titleText by remember(existingNote?.noteId, isPageNote) {
        mutableStateOf(if (isPageNote) existingNote?.quoteText.orEmpty() else "")
    }
    var noteText by remember(existingNote?.noteId) { mutableStateOf(existingNote?.noteText.orEmpty()) }
    var color by remember(existingNote?.noteId) { mutableStateOf(existingNote?.color ?: "yellow") }
    var style by remember(existingNote?.noteId) { mutableStateOf(existingNote?.style ?: "highlight") }
    val activeSwatchColor = HIGHLIGHT_COLORS.firstOrNull { it.first == color }?.second ?: Color(0xFFFFD54F)

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Surface(
            modifier = Modifier
                .imePadding()
                .fillMaxWidth(0.92f)
                .heightIn(min = 360.dp, max = 520.dp),
            shape = RoundedCornerShape(18.dp),
            tonalElevation = 6.dp,
            shadowElevation = 12.dp,
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    TextButton(
                        onClick = onDismiss,
                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 4.dp),
                    ) {
                        Text(stringResource(R.string.action_cancel))
                    }
                    Text(
                        text = stringResource(if (existingNote == null) R.string.note_editor_new else R.string.note_editor_edit),
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                        textAlign = TextAlign.Center,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                    Button(
                        onClick = { onSave(if (isPageNote) titleText else null, color, style, noteText) },
                        shape = RoundedCornerShape(999.dp),
                        contentPadding = PaddingValues(horizontal = 14.dp, vertical = 6.dp),
                    ) {
                        Text(stringResource(R.string.action_save))
                    }
                }

                if (isPageNote) {
                    OutlinedTextField(
                        value = titleText,
                        onValueChange = { titleText = it },
                        placeholder = {
                            Text(defaultTitle ?: stringResource(R.string.note_editor_title_hint))
                        },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(10.dp),
                    )
                } else {
                    val qText = (existingNote?.quoteText ?: quote)?.trim().orEmpty()
                    if (qText.isNotEmpty()) {
                        Surface(
                            shape = RoundedCornerShape(8.dp),
                            color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f),
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .height(IntrinsicSize.Min)
                                    .padding(horizontal = 10.dp, vertical = 7.dp),
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                verticalAlignment = Alignment.Top,
                            ) {
                                Box(
                                    modifier = Modifier
                                        .width(3.dp)
                                        .fillMaxHeight()
                                        .clip(RoundedCornerShape(999.dp))
                                        .background(activeSwatchColor),
                                )
                                Text(
                                    text = qText,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f),
                                )
                            }
                        }
                    }
                }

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
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .weight(1f),
                )

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        HIGHLIGHT_COLORS.forEach { (id, c) ->
                            val selected = color == id
                            Box(
                                modifier = Modifier
                                    .size(24.dp)
                                    .clip(CircleShape)
                                    .clickable { color = id },
                                contentAlignment = Alignment.Center,
                            ) {
                                Box(
                                    modifier = Modifier
                                        .size(20.dp)
                                        .clip(CircleShape)
                                        .background(c)
                                        .border(
                                            width = if (selected) 2.dp else 0.75.dp,
                                            color = MaterialTheme.colorScheme.onSurface.copy(
                                                alpha = if (selected) 0.85f else 0.16f,
                                            ),
                                            shape = CircleShape,
                                        ),
                                )
                            }
                        }
                    }

                    Row(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (!isPageNote) {
                            Surface(
                                shape = RoundedCornerShape(999.dp),
                                color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.65f),
                            ) {
                                Row(
                                    modifier = Modifier.padding(2.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    listOf(
                                        "highlight" to stringResource(R.string.note_editor_style_highlight),
                                        "underline" to stringResource(R.string.note_editor_style_underline),
                                    ).forEach { (styleId, label) ->
                                        val selected = style == styleId
                                        Surface(
                                            shape = RoundedCornerShape(999.dp),
                                            color = if (selected) MaterialTheme.colorScheme.surface else Color.Transparent,
                                            shadowElevation = if (selected) 1.dp else 0.dp,
                                            modifier = Modifier
                                                .clip(RoundedCornerShape(999.dp))
                                                .clickable { style = styleId },
                                        ) {
                                            Text(
                                                text = label,
                                                style = MaterialTheme.typography.labelSmall,
                                                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                                                color = if (selected) {
                                                    MaterialTheme.colorScheme.onSurface
                                                } else {
                                                    MaterialTheme.colorScheme.onSurfaceVariant
                                                },
                                                maxLines = 1,
                                                modifier = Modifier.padding(horizontal = 9.dp, vertical = 5.dp),
                                            )
                                        }
                                    }
                                }
                            }
                        }
                        if (onDeleteExisting != null) {
                            IconButton(
                                onClick = onDeleteExisting,
                                modifier = Modifier.size(32.dp),
                            ) {
                                Icon(
                                    imageVector = Icons.Outlined.Delete,
                                    contentDescription = stringResource(R.string.action_delete),
                                    tint = MaterialTheme.colorScheme.error,
                                    modifier = Modifier.size(18.dp),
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
                    BitmapFactory.decodeByteArray(res.bytes, 0, res.bytes.size)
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
