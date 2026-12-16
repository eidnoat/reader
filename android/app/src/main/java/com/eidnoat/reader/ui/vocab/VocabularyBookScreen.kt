package com.eidnoat.reader.ui.vocab

import android.content.Context
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.shape.RoundedCornerShape
import android.widget.Toast
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.VolumeUp
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.GraphicEq
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.StarBorder
import androidx.compose.material.icons.outlined.SwapVert
import androidx.compose.material.icons.outlined.Translate
import androidx.compose.material3.Button
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.Surface
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.eidnoat.reader.R
import com.eidnoat.reader.core.ReaderCoreHolder
import com.eidnoat.reader.ui.reader.ReaderPanelHeader
import com.eidnoat.reader.ui.webdav.WebDavActions
import uniffi.reader_ffi.VocabDictDto
import uniffi.reader_ffi.VocabEntryDto
import uniffi.reader_ffi.VocabWordDto
import kotlinx.coroutines.launch
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

private enum class VocabFilterMode { ALL, LEARNING, MASTERED }
private enum class VocabSortMode { RECENT, ALPHA }

private const val VOCAB_PREFS_NAME = "reader_vocab_prefs"
private const val VOCAB_SORT_PREF_KEY = "sort_mode"

/**
 * Vocabulary book: the collected word list plus a detail pane showing the
 * offline dictionary meaning and every collected sentence with its book.
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun VocabularyBookScreen(
    modifier: Modifier = Modifier,
    onBack: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val prefs = remember(context) {
        context.getSharedPreferences(VOCAB_PREFS_NAME, Context.MODE_PRIVATE)
    }
    val isWide = LocalConfiguration.current.screenWidthDp >= 600
    var words by remember { mutableStateOf<List<VocabWordDto>>(emptyList()) }
    var selected by remember { mutableStateOf<String?>(null) }
    var showPhoneDetail by remember { mutableStateOf(false) }
    var detail by remember { mutableStateOf<VocabDetailState?>(null) }
    var unavailable by remember { mutableStateOf(false) }
    var confirmUnsaveLemma by remember { mutableStateOf<String?>(null) }
    var sortMenuExpanded by remember { mutableStateOf(false) }
    var searchQuery by remember { mutableStateOf("") }
    var filterMode by remember { mutableStateOf(VocabFilterMode.ALL) }
    var sortMode by remember {
        val saved = prefs.getString(VOCAB_SORT_PREF_KEY, VocabSortMode.RECENT.name)
        mutableStateOf(
            runCatching { VocabSortMode.valueOf(saved ?: VocabSortMode.RECENT.name) }
                .getOrDefault(VocabSortMode.RECENT),
        )
    }

    val filteredWords = remember(words, searchQuery, filterMode, sortMode) {
        val q = searchQuery.trim().lowercase()
        val filtered = words.filter { word ->
            val matchesQuery = q.isEmpty() || word.lemma.lowercase().contains(q)
            val matchesFilter = when (filterMode) {
                VocabFilterMode.ALL -> true
                VocabFilterMode.LEARNING -> word.masteredAt == null
                VocabFilterMode.MASTERED -> word.masteredAt != null
            }
            matchesQuery && matchesFilter
        }
        when (sortMode) {
            VocabSortMode.RECENT -> filtered.sortedWith(
                compareByDescending<VocabWordDto> { it.lastCreatedAt }.thenBy { it.lemma },
            )
            VocabSortMode.ALPHA -> filtered.sortedBy { it.lemma.lowercase() }
        }
    }

    /// Pushes one book's vocabulary to the remote after a local change.
    suspend fun syncBook(bookId: String?) {
        if (bookId == null) return
        withContext(Dispatchers.IO) {
            runCatching { WebDavActions.syncBookStateIfEnabled(context, bookId) }
        }
    }

    suspend fun refresh() {
        val engine = ReaderCoreHolder.engine()
        unavailable = !engine.vocabIsAvailable()
        words = runCatching { engine.vocabList() }.getOrDefault(emptyList())
    }

    suspend fun loadDetail(lemma: String) {
        detail = loadVocabDetail(lemma)
    }

    LaunchedEffect(Unit) {
        refresh()
        // Default to the most recently collected word.
        words.firstOrNull()?.let {
            selected = it.lemma
            loadDetail(it.lemma)
        }
    }

    // Keep the detail pane consistent when the selected word loses its last
    // source (e.g. the user deleted every entry) or disappears after filtering.
    LaunchedEffect(filteredWords) {
        val current = selected
        if (current == null || filteredWords.none { it.lemma == current }) {
            val next = filteredWords.firstOrNull()
            selected = next?.lemma
            if (next != null) {
                loadDetail(next.lemma)
            } else {
                detail = null
                showPhoneDetail = false
            }
        }
    }

    Scaffold(
        modifier = modifier.fillMaxSize(),
        topBar = {
            TopAppBar(
                navigationIcon = {
                    IconButton(
                        onClick = {
                            if (!isWide && showPhoneDetail) {
                                showPhoneDetail = false
                            } else {
                                onBack()
                            }
                        },
                    ) {
                        Icon(
                            Icons.AutoMirrored.Outlined.ArrowBack,
                            contentDescription = "Back",
                        )
                    }
                },
                title = {
                    Text(
                        text = if (!isWide && showPhoneDetail && detail != null) {
                            detail!!.lemma
                        } else {
                            stringResource(R.string.nav_vocabulary_book)
                        },
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                },
            )
        },
    ) { padding ->
        if (unavailable) {
            Box(Modifier.fillMaxSize().padding(padding), contentAlignment = Alignment.Center) {
                Text(stringResource(R.string.vocab_dict_unavailable_hint), style = MaterialTheme.typography.bodyMedium)
            }
            return@Scaffold
        }
        if (words.isEmpty()) {
            Box(Modifier.fillMaxSize().padding(padding), contentAlignment = Alignment.Center) {
                Text(stringResource(R.string.vocab_empty), style = MaterialTheme.typography.bodyMedium)
            }
            return@Scaffold
        }

        val listPane: @Composable (Modifier) -> Unit = { listMod ->
            Column(listMod) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    OutlinedTextField(
                        value = searchQuery,
                        onValueChange = { searchQuery = it },
                        modifier = Modifier.fillMaxWidth(),
                        singleLine = true,
                        placeholder = { Text(stringResource(R.string.vocab_search_placeholder)) },
                        leadingIcon = {
                            Icon(
                                Icons.Outlined.Search,
                                contentDescription = null,
                                modifier = Modifier.size(18.dp),
                            )
                        },
                        trailingIcon = {
                            if (searchQuery.isNotEmpty()) {
                                IconButton(onClick = { searchQuery = "" }) {
                                    Icon(
                                        Icons.Outlined.Close,
                                        contentDescription = null,
                                        modifier = Modifier.size(18.dp),
                                    )
                                }
                            }
                        },
                    )
                    FlowRow(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                        itemVerticalAlignment = Alignment.CenterVertically,
                    ) {
                        FilterChip(
                            selected = filterMode == VocabFilterMode.ALL,
                            onClick = { filterMode = VocabFilterMode.ALL },
                            label = { Text(stringResource(R.string.vocab_status_all)) },
                        )
                        FilterChip(
                            selected = filterMode == VocabFilterMode.LEARNING,
                            onClick = { filterMode = VocabFilterMode.LEARNING },
                            label = { Text(stringResource(R.string.vocab_status_learning)) },
                        )
                        FilterChip(
                            selected = filterMode == VocabFilterMode.MASTERED,
                            onClick = { filterMode = VocabFilterMode.MASTERED },
                            label = { Text(stringResource(R.string.vocab_status_mastered)) },
                        )
                        Box {
                            Surface(
                                onClick = { sortMenuExpanded = true },
                                shape = RoundedCornerShape(8.dp),
                                border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline),
                                color = Color.Transparent,
                                modifier = Modifier.height(32.dp),
                            ) {
                                Box(
                                    modifier = Modifier.padding(horizontal = 8.dp),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Icon(
                                        Icons.Outlined.SwapVert,
                                        contentDescription = stringResource(
                                            if (sortMode == VocabSortMode.RECENT) {
                                                R.string.vocab_sort_recent_long
                                            } else {
                                                R.string.vocab_sort_alpha_long
                                            },
                                        ),
                                        modifier = Modifier.size(18.dp),
                                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            }
                            DropdownMenu(
                                expanded = sortMenuExpanded,
                                onDismissRequest = { sortMenuExpanded = false },
                            ) {
                                DropdownMenuItem(
                                    text = { Text(stringResource(R.string.vocab_sort_recent_long)) },
                                    trailingIcon = if (sortMode == VocabSortMode.RECENT) {
                                        { Icon(Icons.Filled.Check, contentDescription = null, modifier = Modifier.size(16.dp)) }
                                    } else null,
                                    onClick = {
                                        sortMenuExpanded = false
                                        sortMode = VocabSortMode.RECENT
                                        prefs.edit().putString(VOCAB_SORT_PREF_KEY, VocabSortMode.RECENT.name).apply()
                                    },
                                )
                                DropdownMenuItem(
                                    text = { Text(stringResource(R.string.vocab_sort_alpha_long)) },
                                    trailingIcon = if (sortMode == VocabSortMode.ALPHA) {
                                        { Icon(Icons.Filled.Check, contentDescription = null, modifier = Modifier.size(16.dp)) }
                                    } else null,
                                    onClick = {
                                        sortMenuExpanded = false
                                        sortMode = VocabSortMode.ALPHA
                                        prefs.edit().putString(VOCAB_SORT_PREF_KEY, VocabSortMode.ALPHA.name).apply()
                                    },
                                )
                            }
                        }
                    }
                }
                HorizontalDivider()
                if (filteredWords.isEmpty()) {
                    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        Text(
                            stringResource(R.string.vocab_search_empty),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                } else {
                    LazyColumn(Modifier.fillMaxSize()) {
                        items(filteredWords, key = { it.lemma }) { word ->
                            WordRow(
                                word = word,
                                selected = word.lemma == selected,
                                onClick = {
                                    selected = word.lemma
                                    if (!isWide) showPhoneDetail = true
                                    scope.launch { loadDetail(word.lemma) }
                                },
                            )
                            HorizontalDivider()
                        }
                    }
                }
            }
        }

        val detailPane: @Composable (Modifier) -> Unit = { detailMod ->
            val current = detail
            if (current == null) {
                Box(detailMod.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Text(stringResource(R.string.vocab_select_hint), style = MaterialTheme.typography.bodySmall)
                }
            } else {
                WordDetail(
                    modifier = detailMod,
                    state = current,
                    showTitle = false,
                    onUnsaveWord = { confirmUnsaveLemma = current.lemma },
                    onToggleMastered = {
                        scope.launch {
                            val next = !current.isMastered
                            val ok = runCatching {
                                ReaderCoreHolder.engine().vocabSetMastered(current.lemma, next)
                            }.getOrDefault(false)
                            if (ok) {
                                WebDavActions.triggerVocabStatusSync(context)
                                refresh()
                                loadDetail(current.lemma)
                            }
                        }
                    },
                    onDeleteEntry = { entryId ->
                        val bookId = current.entries.firstOrNull { it.entryId == entryId }?.bookId
                        scope.launch {
                            val removed = runCatching {
                                ReaderCoreHolder.engine().vocabRemoveEntry(entryId)
                            }.getOrDefault(false)
                            refresh()
                            val currentLemma = selected
                            if (currentLemma != null && words.any { it.lemma == currentLemma }) {
                                loadDetail(currentLemma)
                            } else {
                                val next = filteredWords.firstOrNull()
                                selected = next?.lemma
                                if (next != null) {
                                    loadDetail(next.lemma)
                                } else {
                                    detail = null
                                    showPhoneDetail = false
                                }
                            }
                            if (removed) {
                                syncBook(bookId)
                            }
                        }
                    },
                )
            }
        }

        if (isWide) {
            Row(Modifier.fillMaxSize().padding(padding)) {
                listPane(Modifier.fillMaxWidth(0.36f).fillMaxSize())
                VerticalDivider()
                detailPane(Modifier.weight(1f).fillMaxSize())
            }
        } else {
            Box(Modifier.fillMaxSize().padding(padding)) {
                if (showPhoneDetail && detail != null) {
                    detailPane(Modifier.fillMaxSize())
                } else {
                    listPane(Modifier.fillMaxSize())
                }
            }
        }
    }

    // Removing a word drops all of its sources, so it is confirmed first.
    confirmUnsaveLemma?.let { lemma ->
        AlertDialog(
            onDismissRequest = { confirmUnsaveLemma = null },
            title = { Text(stringResource(R.string.vocab_unsave_confirm_title)) },
            text = { Text(stringResource(R.string.vocab_unsave_confirm_body)) },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmUnsaveLemma = null
                        val entriesSnapshot = detail?.entries.orEmpty()
                        scope.launch {
                            val affectedBookIds = mutableSetOf<String>()
                            entriesSnapshot.forEach { entry ->
                                val removed = runCatching {
                                    ReaderCoreHolder.engine().vocabRemoveEntry(entry.entryId)
                                }.getOrDefault(false)
                                if (removed) {
                                    affectedBookIds.add(entry.bookId)
                                }
                            }
                            refresh()
                            val next = words.firstOrNull()
                            selected = next?.lemma
                            if (next != null) loadDetail(next.lemma) else detail = null
                            Toast.makeText(
                                context,
                                context.getString(R.string.vocab_unsaved_toast),
                                Toast.LENGTH_SHORT,
                            ).show()
                            affectedBookIds.forEach { syncBook(it) }
                        }
                    },
                ) { Text(stringResource(R.string.vocab_unsave_confirm_ok)) }
            },
            dismissButton = {
                TextButton(onClick = { confirmUnsaveLemma = null }) {
                    Text(stringResource(R.string.action_cancel))
                }
            },
        )
    }
}

/** Detail payload shared by the book screen and the in-reader sheet. */
data class VocabDetailState(
    val lemma: String,
    val dict: VocabDictDto?,
    val entries: List<VocabEntryDto>,
    /// True when the card was opened from a selection, so the bookmark can save
    /// that location. Saving is refused when it is already stored or full.
    val canCollectHere: Boolean = false,
    val isMastered: Boolean = false,
) {
    /// The word counts as collected as soon as it has any source.
    val isSaved: Boolean get() = entries.isNotEmpty()
}

/** Loads the detail payload for one lemma. */
suspend fun loadVocabDetail(
    lemma: String,
    canCollectHere: Boolean = false,
): VocabDetailState {
    val engine = ReaderCoreHolder.engine()
    return VocabDetailState(
        lemma = lemma,
        dict = runCatching { engine.vocabLookup(lemma) }.getOrNull(),
        entries = runCatching { engine.vocabEntries(lemma) }.getOrDefault(emptyList()),
        canCollectHere = canCollectHere,
        isMastered = runCatching { engine.vocabIsMastered(lemma) }.getOrDefault(false),
    )
}

@Composable
private fun WordRow(word: VocabWordDto, selected: Boolean, onClick: () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 12.dp),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(
            modifier = Modifier.weight(1f),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(
                word.lemma,
                style = MaterialTheme.typography.bodyMedium,
                fontWeight = if (selected) FontWeight.Bold else FontWeight.Normal,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            if (word.masteredAt != null) {
                Icon(
                    Icons.Filled.CheckCircle,
                    contentDescription = stringResource(R.string.vocab_status_mastered),
                    modifier = Modifier.size(14.dp),
                    tint = MaterialTheme.colorScheme.primary,
                )
            }
        }
        Spacer(Modifier.width(8.dp))
        CountBadge(count = word.count)
    }
}

/** Numeric badge showing total saved sources for this word. */
@Composable
private fun CountBadge(count: UInt) {
    Surface(
        shape = RoundedCornerShape(999.dp),
        color = MaterialTheme.colorScheme.secondaryContainer,
    ) {
        Text(
            text = count.toInt().toString(),
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSecondaryContainer,
            modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.dp),
        )
    }
}

/// Citation line for a source, localized for the current UI language.
@Composable
fun citationFor(entry: VocabEntryDto): String {
    val quoted = when {
        entry.bookTitle.isBlank() -> stringResource(R.string.vocab_book_removed)
        !entry.bookAvailable -> stringResource(R.string.vocab_book_removed_fmt, entry.bookTitle)
        else -> stringResource(R.string.vocab_book_quote_fmt, entry.bookTitle)
    }
    val rawSection = entry.sectionTitle.trim()
    val chapter = localizeSectionTitle(rawSection)
    return if (chapter.isEmpty()) quoted else "$quoted · $chapter"
}

@Composable
private fun localizeSectionTitle(raw: String): String {
    if (raw.isEmpty()) return raw
    val match = Regex("""^(?:Page\s+(\d+)|第\s*(\d+)\s*页)(?:\s*·\s*(.+))?$""").matchEntire(raw)
        ?: return raw
    val pageNum = (match.groupValues[1].ifEmpty { match.groupValues[2] }).toIntOrNull()
        ?: return raw
    val localizedPage = stringResource(R.string.search_page_label_fmt, pageNum)
    val rest = match.groupValues[3].trim()
    return if (rest.isEmpty()) localizedPage else "$localizedPage · $rest"
}

/// Builds the sentence with every occurrence of the collected word emphasised.
///
/// Matches both the lemma and the stored surface form, case-insensitively, and
/// only on whole-word boundaries so `war` does not highlight inside `warning`.
fun highlightedSentence(sentence: String, lemma: String, wordForm: String): AnnotatedString {
    val targets = listOf(lemma, wordForm)
        .filter { it.isNotBlank() }
        .distinctBy { it.lowercase() }
        .sortedByDescending { it.length }
    if (targets.isEmpty()) return AnnotatedString(sentence)

    val bold = SpanStyle(fontWeight = FontWeight.Bold)
    val builder = AnnotatedString.Builder(sentence)
    val lower = sentence.lowercase()

    var i = 0
    while (i < sentence.length) {
        val match = targets.firstOrNull { target ->
            lower.startsWith(target.lowercase(), i) && isWordBoundary(sentence, i, target.length)
        }
        if (match != null) {
            builder.addStyle(bold, i, i + match.length)
            i += match.length
        } else {
            i += 1
        }
    }
    return builder.toAnnotatedString()
}

/// True when `[start, start+len)` sits on word boundaries in `text`.
private fun isWordBoundary(text: String, start: Int, len: Int): Boolean {
    val end = start + len
    val beforeOk = start == 0 || !text[start - 1].isLetterOrDigit()
    val afterOk = end >= text.length || !text[end].isLetterOrDigit()
    return beforeOk && afterOk
}

@Composable
fun WordDetail(
    modifier: Modifier,
    state: VocabDetailState,
    onDeleteEntry: (String) -> Unit,
    /// Book ID of the active reader, used to pick the book's translation
    /// target language for examples and sources.
    currentBookId: String? = null,
    /// True when the active reading context is already saved in `state.entries`.
    isCurrentContextSaved: Boolean = false,
    /// Toggles collection for the active reading context. `null` when the card
    /// has no reading context (for example, inside the vocabulary book list).
    onToggleCurrentContext: (() -> Unit)? = null,
    /// Removes the word entirely; the caller confirms before calling.
    onUnsaveWord: (() -> Unit)? = null,
    /// Toggles the word's mastered status.
    onToggleMastered: (() -> Unit)? = null,
    isCollecting: Boolean = false,
    /// Shows the sheet title. Off inside the book screen, which has its own.
    showTitle: Boolean = true,
) {
    val context = LocalContext.current
    val speaker = rememberVocabSpeaker()
    val coroutineScope = rememberCoroutineScope()
    val translationEnabled by produceState(initialValue = false) {
        value = isVocabTranslationAvailable(context)
    }
    val translations = remember(state.lemma) { mutableStateMapOf<String, String>() }
    val translatingKeys = remember(state.lemma) { mutableStateMapOf<String, Boolean>() }
    val translationErrors = remember(state.lemma) { mutableStateMapOf<String, String>() }

    fun toggleTranslation(key: String, bookId: String, text: String) {
        if (translations.containsKey(key)) {
            translations.remove(key)
            translationErrors.remove(key)
            return
        }
        if (translatingKeys[key] == true) return
        translatingKeys[key] = true
        translationErrors.remove(key)
        coroutineScope.launch {
            val result = translateVocabSentence(context, bookId, text)
            translatingKeys[key] = false
            result.onSuccess { translations[key] = it }
                .onFailure { translationErrors[key] = it.localizedMessage ?: "Translation failed" }
        }
    }

    LazyColumn(
        modifier = modifier.fillMaxSize(),
        contentPadding = PaddingValues(
            start = 20.dp,
            end = 20.dp,
            top = if (showTitle) 0.dp else 8.dp,
            bottom = 8.dp,
        ),
        // The header component supplies its own top and bottom spacing.
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (showTitle) {
            // Shared heading so every sheet lines up the same way.
            item { ReaderPanelHeader(stringResource(R.string.vocab_card_title)) }
        }

        item {
            Column(Modifier.fillMaxWidth()) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Row(
                        modifier = Modifier.weight(1f),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text(
                            state.lemma,
                            style = MaterialTheme.typography.headlineSmall,
                            fontWeight = FontWeight.Bold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false),
                        )
                        IconButton(
                            onClick = { speaker.speak(state.lemma) },
                            modifier = Modifier.size(32.dp),
                        ) {
                            Icon(
                                Icons.AutoMirrored.Outlined.VolumeUp,
                                contentDescription = stringResource(R.string.vocab_speak_word),
                                modifier = Modifier.size(18.dp),
                                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        if (onToggleCurrentContext != null) {
                            IconButton(
                                onClick = onToggleCurrentContext,
                                enabled = !isCollecting,
                                modifier = Modifier.size(32.dp),
                            ) {
                                if (isCollecting) {
                                    CircularProgressIndicator(
                                        modifier = Modifier.size(18.dp),
                                        strokeWidth = 2.dp,
                                    )
                                } else if (isCurrentContextSaved) {
                                    Icon(
                                        Icons.Filled.Star,
                                        contentDescription = stringResource(R.string.vocab_unsave_context),
                                        modifier = Modifier.size(19.dp),
                                        tint = MaterialTheme.colorScheme.primary,
                                    )
                                } else {
                                    Icon(
                                        Icons.Outlined.StarBorder,
                                        contentDescription = stringResource(R.string.vocab_save_context),
                                        modifier = Modifier.size(19.dp),
                                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            }
                        }
                    }
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        if (state.isSaved && onToggleMastered != null) {
                            IconButton(
                                onClick = onToggleMastered,
                                modifier = Modifier.size(32.dp),
                            ) {
                                Icon(
                                    if (state.isMastered) {
                                        Icons.Filled.CheckCircle
                                    } else {
                                        Icons.Outlined.CheckCircle
                                    },
                                    contentDescription = stringResource(
                                        if (state.isMastered) {
                                            R.string.vocab_unmark_mastered
                                        } else {
                                            R.string.vocab_mark_mastered
                                        },
                                    ),
                                    modifier = Modifier.size(19.dp),
                                    tint = if (state.isMastered) {
                                        MaterialTheme.colorScheme.primary
                                    } else {
                                        MaterialTheme.colorScheme.onSurfaceVariant
                                    },
                                )
                            }
                        }
                        if (state.isSaved && onUnsaveWord != null) {
                            IconButton(
                                onClick = onUnsaveWord,
                                modifier = Modifier.size(32.dp),
                            ) {
                                Icon(
                                    Icons.Outlined.DeleteOutline,
                                    contentDescription = stringResource(R.string.vocab_unsave_word),
                                    modifier = Modifier.size(19.dp),
                                    tint = MaterialTheme.colorScheme.error,
                                )
                            }
                        }
                    }
                }
                state.dict?.phonetic?.takeIf { it.isNotBlank() }?.let { rawPhonetic ->
                    val trimmed = rawPhonetic.trim()
                    val formatted = if ((trimmed.startsWith("/") && trimmed.endsWith("/")) ||
                        (trimmed.startsWith("[") && trimmed.endsWith("]"))
                    ) {
                        trimmed
                    } else {
                        "/$trimmed/"
                    }
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                        modifier = Modifier.padding(top = 2.dp),
                    ) {
                        Icon(
                            Icons.Outlined.GraphicEq,
                            contentDescription = null,
                            modifier = Modifier.size(13.dp),
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Text(
                            formatted,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        }

        // Offline dictionary meanings, every sense and part of speech.
        val senses = state.dict?.senses.orEmpty()
        if (senses.isEmpty()) {
            item {
                Text(stringResource(R.string.vocab_dict_unavailable), style = MaterialTheme.typography.bodyMedium)
            }
        } else {
            // `items(List)` avoids relying on the indexed overload, which needs
            // an explicit import and tripped Kotlin's overload resolution.
            items(senses, key = { it.pos + it.meanings.joinToString() }) { sense ->
                val displayPos = if (sense.pos.trim() == "其他" || sense.pos.trim().equals("other", ignoreCase = true)) {
                    stringResource(R.string.vocab_pos_other)
                } else {
                    sense.pos
                }
                Column(Modifier.padding(bottom = 10.dp)) {
                    Text(displayPos, fontWeight = FontWeight.SemiBold)
                    sense.meanings.forEach { meaning ->
                        Text(meaning, style = MaterialTheme.typography.bodyMedium)
                    }
                }
            }
        }

        // Dictionary examples, hidden entirely when the entry has none.
        val examples = state.dict?.examples.orEmpty()
        if (examples.isNotEmpty()) {
            item {
                Text(stringResource(R.string.vocab_examples), fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(top = 8.dp))
            }
            items(examples, key = { it.en }) { example ->
                val exKey = "ex:${example.en}"
                Column(Modifier.padding(top = 6.dp)) {
                    Row(verticalAlignment = Alignment.Top) {
                        Column(Modifier.weight(1f)) {
                            Text(example.en, style = MaterialTheme.typography.bodyMedium)
                            example.zh?.let {
                                Text(it, style = MaterialTheme.typography.bodySmall)
                            }
                            translations[exKey]?.let { translated ->
                                Text(
                                    translated,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.primary,
                                    modifier = Modifier.padding(top = 4.dp),
                                )
                            }
                            translationErrors[exKey]?.let { err ->
                                Text(
                                    err,
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.error,
                                    modifier = Modifier.padding(top = 4.dp),
                                )
                            }
                        }
                        Row(verticalAlignment = Alignment.Top) {
                            IconButton(
                                onClick = { speaker.speak(example.en) },
                                modifier = Modifier.size(28.dp),
                            ) {
                                Icon(
                                    Icons.AutoMirrored.Outlined.VolumeUp,
                                    contentDescription = stringResource(R.string.vocab_speak_sentence),
                                    modifier = Modifier.size(17.dp),
                                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                            if (translationEnabled) {
                                IconButton(
                                    onClick = {
                                        toggleTranslation(exKey, currentBookId.orEmpty(), example.en)
                                    },
                                    modifier = Modifier.size(28.dp),
                                    enabled = translatingKeys[exKey] != true,
                                ) {
                                    if (translatingKeys[exKey] == true) {
                                        CircularProgressIndicator(
                                            modifier = Modifier.size(14.dp),
                                            strokeWidth = 2.dp,
                                        )
                                    } else {
                                        Icon(
                                            Icons.Outlined.Translate,
                                            contentDescription = stringResource(R.string.vocab_translate_sentence),
                                            modifier = Modifier.size(17.dp),
                                            tint = if (translations.containsKey(exKey)) {
                                                MaterialTheme.colorScheme.primary
                                            } else {
                                                MaterialTheme.colorScheme.onSurfaceVariant
                                            },
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Hidden entirely while the word has no sources: an empty "Sources"
        // heading only adds noise to a lookup.
        if (state.entries.isNotEmpty()) {
            item {
                Text(
                    stringResource(R.string.vocab_my_sources),
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.padding(top = 20.dp),
                )
            }
        }

        items(state.entries, key = { it.entryId }) { entry ->
            val srcKey = "src:${entry.entryId}"
            // The quote sits on its own tinted surface so it reads apart from the
            // citation and controls underneath.
            Surface(
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(12.dp),
                color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.05f),
            ) {
                Column(Modifier.padding(start = 14.dp, end = 8.dp, top = 10.dp, bottom = 12.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.Top,
                    ) {
                        Text(
                            citationFor(entry),
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.62f),
                            modifier = Modifier
                                .weight(1f)
                                .padding(top = 4.dp, end = 4.dp),
                        )
                        IconButton(
                            onClick = { speaker.speak(entry.sentence) },
                            modifier = Modifier.size(28.dp),
                        ) {
                            Icon(
                                Icons.AutoMirrored.Outlined.VolumeUp,
                                contentDescription = stringResource(R.string.vocab_speak_sentence),
                                modifier = Modifier.size(17.dp),
                                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        if (translationEnabled) {
                            IconButton(
                                onClick = {
                                    toggleTranslation(
                                        srcKey,
                                        currentBookId ?: entry.bookId,
                                        entry.sentence,
                                    )
                                },
                                modifier = Modifier.size(28.dp),
                                enabled = translatingKeys[srcKey] != true,
                            ) {
                                if (translatingKeys[srcKey] == true) {
                                    CircularProgressIndicator(
                                        modifier = Modifier.size(14.dp),
                                        strokeWidth = 2.dp,
                                    )
                                } else {
                                    Icon(
                                        Icons.Outlined.Translate,
                                        contentDescription = stringResource(R.string.vocab_translate_sentence),
                                        modifier = Modifier.size(17.dp),
                                        tint = if (translations.containsKey(srcKey)) {
                                            MaterialTheme.colorScheme.primary
                                        } else {
                                            MaterialTheme.colorScheme.onSurfaceVariant
                                        },
                                    )
                                }
                            }
                        }
                        IconButton(
                            onClick = { onDeleteEntry(entry.entryId) },
                            modifier = Modifier.size(28.dp),
                        ) {
                            Icon(
                                Icons.Outlined.DeleteOutline,
                                contentDescription = stringResource(R.string.vocab_action_delete),
                                tint = MaterialTheme.colorScheme.error,
                                modifier = Modifier.size(17.dp),
                            )
                        }
                    }
                    Text(
                        highlightedSentence(entry.sentence, entry.lemma, entry.wordForm),
                        style = MaterialTheme.typography.bodyMedium,
                        modifier = Modifier.padding(top = 6.dp, end = 6.dp),
                    )
                    translations[srcKey]?.let { translated ->
                        Text(
                            translated,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.padding(top = 6.dp, end = 6.dp),
                        )
                    }
                    translationErrors[srcKey]?.let { err ->
                        Text(
                            err,
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.error,
                            modifier = Modifier.padding(top = 6.dp, end = 6.dp),
                        )
                    }
                }
            }
        }
    }
}
