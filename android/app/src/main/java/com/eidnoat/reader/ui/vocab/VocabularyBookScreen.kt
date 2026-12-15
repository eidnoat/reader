package com.eidnoat.reader.ui.vocab

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material3.Card
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.eidnoat.reader.core.ReaderCoreHolder
import uniffi.reader_ffi.VocabDictDto
import uniffi.reader_ffi.VocabEntryDto
import uniffi.reader_ffi.VocabWordDto
import kotlinx.coroutines.launch

/**
 * Vocabulary book: the collected word list plus a detail pane showing the
 * offline dictionary meaning and every collected sentence with its book.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun VocabularyBookScreen(
    modifier: Modifier = Modifier,
    onBack: () -> Unit,
    onOpenSource: (bookId: String, sectionIndex: Int, locator: String) -> Unit = { _, _, _ -> },
) {
    val scope = rememberCoroutineScope()
    var words by remember { mutableStateOf<List<VocabWordDto>>(emptyList()) }
    var selected by remember { mutableStateOf<String?>(null) }
    var detail by remember { mutableStateOf<VocabDetailState?>(null) }
    var unavailable by remember { mutableStateOf(false) }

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
    // source (e.g. the user deleted every entry) or disappears after a sync.
    LaunchedEffect(words) {
        val current = selected ?: return@LaunchedEffect
        if (words.none { it.lemma == current }) {
            val next = words.firstOrNull()
            selected = next?.lemma
            if (next != null) loadDetail(next.lemma) else detail = null
        }
    }

    Scaffold(
        modifier = modifier.fillMaxSize(),
        topBar = {
            TopAppBar(
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(
                            Icons.AutoMirrored.Outlined.ArrowBack,
                            contentDescription = "Back",
                        )
                    }
                },
                title = { Text("单词本", fontWeight = FontWeight.SemiBold) },
            )
        },
    ) { padding ->
        if (unavailable) {
            Box(Modifier.fillMaxSize().padding(padding), contentAlignment = Alignment.Center) {
                Text("词典不可用，暂时无法查看单词本", style = MaterialTheme.typography.bodyMedium)
            }
            return@Scaffold
        }
        if (words.isEmpty()) {
            Box(Modifier.fillMaxSize().padding(padding), contentAlignment = Alignment.Center) {
                Text("还没有收藏的单词", style = MaterialTheme.typography.bodyMedium)
            }
            return@Scaffold
        }

        Row(Modifier.fillMaxSize().padding(padding)) {
            // Word list (newest first, exactly as the core returns it).
            LazyColumn(Modifier.fillMaxWidth(0.36f)) {
                items(words, key = { it.lemma }) { word ->
                    WordRow(
                        word = word,
                        selected = word.lemma == selected,
                        onClick = {
                            selected = word.lemma
                            scope.launch { loadDetail(word.lemma) }
                        },
                    )
                    HorizontalDivider()
                }
            }

            val current = detail
            if (current == null) {
                Box(Modifier.weight(1f).fillMaxSize(), contentAlignment = Alignment.Center) {
                    Text("选择一个单词查看详情", style = MaterialTheme.typography.bodySmall)
                }
            } else {
                WordDetail(
                    modifier = Modifier.weight(1f),
                    state = current,
                    onOpenSource = onOpenSource,
                    onDeleteEntry = { entryId ->
                        scope.launch {
                            runCatching { ReaderCoreHolder.engine().vocabRemoveEntry(entryId) }
                            refresh()
                            selected?.let { loadDetail(it) }
                        }
                    },
                )
            }
        }
    }
}

/** Detail payload shared by the book screen and the in-reader sheet. */
data class VocabDetailState(
    val lemma: String,
    val dict: VocabDictDto?,
    val entries: List<VocabEntryDto>,
)

/** Loads the detail payload for one lemma. */
suspend fun loadVocabDetail(lemma: String): VocabDetailState {
    val engine = ReaderCoreHolder.engine()
    return VocabDetailState(
        lemma = lemma,
        dict = runCatching { engine.vocabLookup(lemma) }.getOrNull(),
        entries = runCatching { engine.vocabEntries(lemma) }.getOrDefault(emptyList()),
    )
}

@Composable
private fun WordRow(word: VocabWordDto, selected: Boolean, onClick: () -> Unit) {
    Column(
        Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 4.dp),
    ) {
        Row(
            Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            TextButton(onClick = onClick) {
                Text(
                    word.lemma,
                    fontWeight = if (selected) FontWeight.Bold else FontWeight.Normal,
                )
            }
            DepthBadge(depth = word.depth)
        }
    }
}

/** Three-dot indicator mirroring the underline depth used in the reader. */
@Composable
private fun DepthBadge(depth: UByte) {
    val dots = depth.toInt().coerceIn(1, 3)
    Row(horizontalArrangement = Arrangement.spacedBy(2.dp)) {
        repeat(dots) {
            Text("●", style = MaterialTheme.typography.labelSmall)
        }
    }
}

@Composable
fun WordDetail(
    modifier: Modifier,
    state: VocabDetailState,
    onOpenSource: (String, Int, String) -> Unit,
    onDeleteEntry: (String) -> Unit,
) {
    LazyColumn(modifier.fillMaxSize().padding(20.dp)) {
        item {
            Text(state.lemma, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
            state.dict?.phonetic?.let {
                Text(it, style = MaterialTheme.typography.bodySmall)
            }
            HorizontalDivider(Modifier.padding(vertical = 12.dp))
        }

        // Offline dictionary meanings, every sense and part of speech.
        val senses = state.dict?.senses.orEmpty()
        if (senses.isEmpty()) {
            item {
                Text("词典不可用", style = MaterialTheme.typography.bodyMedium)
            }
        } else {
            // `items(List)` avoids relying on the indexed overload, which needs
            // an explicit import and tripped Kotlin's overload resolution.
            items(senses, key = { it.pos + it.meanings.joinToString() }) { sense ->
                Column(Modifier.padding(bottom = 10.dp)) {
                    Text(sense.pos, fontWeight = FontWeight.SemiBold)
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
                Text("词典例句", fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(top = 8.dp))
            }
            items(examples, key = { it.en }) { example ->
                Column(Modifier.padding(top = 6.dp)) {
                    Text(example.en, style = MaterialTheme.typography.bodyMedium)
                    example.zh?.let {
                        Text(it, style = MaterialTheme.typography.bodySmall)
                    }
                }
            }
        }

        item {
            Text("我的出处", fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(top = 20.dp))
            if (state.entries.size >= 3) {
                Text(
                    "已达 3 条上限，删除后可添加",
                    style = MaterialTheme.typography.bodySmall,
                )
            }
        }

        items(state.entries, key = { it.entryId }) { entry ->
            Card(Modifier.fillMaxWidth().padding(vertical = 6.dp)) {
                Column(Modifier.padding(12.dp)) {
                    Text(entry.sentence, style = MaterialTheme.typography.bodyMedium)
                    Text(
                        when {
                            entry.bookTitle.isBlank() -> "书籍已移除"
                            !entry.bookAvailable -> "${entry.bookTitle}（书籍已移除）"
                            else -> entry.bookTitle
                        },
                        style = MaterialTheme.typography.labelSmall,
                        modifier = Modifier.padding(top = 6.dp),
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        TextButton(
                            onClick = {
                                onOpenSource(entry.bookId, entry.sectionIndex.toInt(), entry.locator)
                            },
                            // Jumping needs the book to still exist.
                            enabled = entry.bookAvailable,
                        ) { Text("跳转") }
                        TextButton(onClick = { onDeleteEntry(entry.entryId) }) { Text("删除") }
                    }
                }
            }
        }
    }
}
