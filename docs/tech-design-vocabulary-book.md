# 单词本与重点词标记技术设计文档

## 1. 架构分层总览

```text
+-------------------------------------------------------------------+
| UI 层                                                             |
|  - Android: ReaderScreen / PdfReaderView / VocabularyBookScreen   |
|  - Apple:   ReaderView / PdfReaderView / WordDetailSheet /        |
|             VocabularyBookView                                    |
|  - Shared WebView Bridge: bridge.js / bridge.css                  |
+-------------------------------------------------------------------+
                                | UniFFI (reader-ffi)
+-------------------------------------------------------------------+
| 核心服务层 (reader-core)                                          |
|  - vocab_inspect / vocab_add_entry / vocab_remove_entry           |
|  - vocab_list / vocab_entries / vocab_lookup                      |
|  - vocab_mark_lexicon / vocab_pdf_marks / pdf_sentence_for_sel    |
+-------------------------------------------------------------------+
        |                       |                       |
+---------------+     +-------------------+     +-------------------+
| reader-vocab  |     | reader-storage    |     | reader-formats    |
| 词形/句子提取 |     | SQLite 持久化     |     | PDF 字符流与匹配  |
+---------------+     +-------------------+     +-------------------+
```

---

## 2. 数据模型与存储（Rust）

### 2.1 模型定义（`crates/reader-model/src/vocab.rs`）
- `VocabWord`：`lemma`、`count`、`created_at`、`updated_at`。
- `MAX_VOCAB_ENTRIES_PER_LEMMA = 3` 仅作为视觉分级上限常量用于 `VocabWord::depth()`：
  ```rust
  pub fn depth(&self) -> u8 {
      self.count.clamp(1, MAX_VOCAB_ENTRIES_PER_LEMMA) as u8
  }
  ```
- `VocabLexiconItem`：`{ lemma: String, depth: u8, forms: Vec<String> }`，序列化为 JSON 传给 WebView 渲染器。

### 2.2 存储与去重（`crates/reader-storage/src/vocab.rs`）
- 表结构：`vocab_words` 与 `vocab_entries`（通过 `deleted_at` 软删除支持 WebDAV 增量同步）。
- **唯一性约束**：`vocab_add_entry` 仅检查 `(lemma, book_id, locator)` 在 `deleted_at IS NULL` 下是否已存在；若存在返回 `VocabAddOutcome::Duplicate`（核心层映射为 `vocabDuplicate`）。
- **无限收集**：已移除 `live_count >= 3` 的写入限制；`vocab_enforce_lemma_limit` 保留签名并作为 no-op 返回空列表，保证多端同步合并（`reader-sync`）不会误删第 4 条及以上的来源。

### 2.3 可收集检查与句子提取（`crates/reader-vocab`、`crates/reader-core`、`crates/reader-formats`）
- `Vocabulary::inspect`：`limit_reached` 恒为 `false`，`can_collect()` 仅由 `!already_collected` 决定。
- **句子提取优先级（`ReaderCore::vocab_add_entry`）**：
  1. **EPUB / TXT**：使用渲染器传入的 `context_text`、`context_start`、`context_end`（UTF-16 偏移），调用 `reader_vocab::sentence::sentence_at_utf16` 提取完整句子。
  2. **PDF**：当未传 `context_text` 时，调用 `pdf_sentence_for_selection(book_id, section_index, locator)`，读取 `pdf_page_chars(&path, section_index)` 并通过 `pdf_char_index_to_byte` 映射到字节偏移后调用 `sentence_at`。
  3. **索引对齐保障（`crates/reader-formats/src/pdf.rs`）**：`PdfCommand::PageChars` 对 `cached.chars` 逐项映射（`ch: None` 或 `\0`/`\u{FFFE}`/`\u{FFFF}` 映射为空格 `' '`），确保返回的字符流与 `word_range_at` / `selection_info` 的 `start_char`、`end_char` 保持严格 1:1 字符索引对齐。
  4. 兜底回退：`selected_text.trim()`。

---

## 3. 阅读器标点渲染与翻页预加载

### 3.1 EPUB / TXT（`android/app/src/main/assets/reader_bridge/bridge.js` & `bridge.css`）
- `applyVocabMarksInternal(lexicon)` 遍历 `contentEl` 文本节点，用 `VOCAB_TOKEN_RE` 分词后按表查词形，插入 `<mark class="reader-vocab vocab-d{1|2|3}" data-vocab-lemma="...">`。
- `bridge.css` 使用 `mark.reader-vocab::after` 绝对定位在单词底部正中（`bottom: -2px`），通过 `background-image: radial-gradient(...)` 绘制 1 / 2 / 3 个 `3px` 圆点（间距 `6px` 中心距），`pointer-events: none`，不改变行高与文本选区。

### 3.2 PDF（Android `PdfReaderView.kt` & Apple `PdfReaderView.swift`）
- **Android 端按页缓存与预取**：
  - `PdfReaderView` 内部维护 `vocabMarksCache: SnapshotStateMap<Int, Pair<String, List<PdfVocabMarkDto>>>`，以 `pageIndex` 为键并附带 `vocabLexiconJson` 版本标签。
  - `HorizontalPager`（`beyondViewportPageCount = 1`）中每个可见页及相邻离屏页在组合阶段即加载各自页的标记；同时 `LaunchedEffect(spreadIndex, ...)` 预取前后各 2 页，取消 `pageSpread.leftPage == currentPage` 渲染门控，消除翻页过程中标记“从无到有”的延迟闪烁，并支持双页模式的左右两页各自渲染与点击命中。
- **圆点绘制**：Android 使用 `Canvas.drawCircle`（半径 `1.6.dp`，间距 `4.2.dp`），Apple 使用 `Circle()`（直径 `3.2pt`，间距 `4.4pt`），均按 `mark.depth.coerceIn(1, 3)` 居中绘制在单词矩形底部。

---

## 4. `onVocabTap` 上下文对齐与卡片双状态分离

### 4.1 点击已标记单词的上下文透传
为保持 `onVocabTap: (String) -> Unit` 接口兼容，点击正文已标记单词时统一透传 JSON 负载（同时兼容纯 `lemma` 字符串）：

```json
{
  "lemma": "multiple",
  "quote": "multiples",
  "startChar": 120,
  "endChar": 129,
  "sectionIndex": 3,
  "contextText": "...",
  "contextStart": 40,
  "contextEnd": 49
}
```

- **WebView (`bridge.js`)**：`vocabTapPayload(mark)` 计算 `<mark>` 在 `contentEl` 文本流中的 UTF-16 `startChar..endChar` 并通过 `vocabContextFor` 截取前后 600 字符窗口。
- **PDF (Android & Apple)**：`hitTestVocabMark` 命中 `PdfVocabMarkDto` 后，直接以 `mark.lemma`、命中页 `pIdx`、`mark.startChar`、`mark.endChar` 构造上述 JSON（Apple 侧由 `encodePdfVocabTapPayload` 生成）。
- **解析还原**：
  - Android：`ReaderViewModel.onVocabTap` 解析为 `vocabTapSource: SelectionPayload?`，`ReaderScreen` 在 `vocabDetailLemma != null` 时合并 `vocabCardSource ?: state.vocabTapSource` 作为 `cardSource`，且 `collectVocab` 优先使用 `pendingSource.sectionIndex`。
  - Apple：`ReaderView.openVocabFromTap` 解析为 `vocabCardSource: SelectionPayload?` 并弹出 `WordDetailSheet`。

### 4.2 卡片双状态 UI 拆分
- **单词旁全局胶囊（`entries.isNotEmpty()` 时展示）**：
  - 文案：`Saved · N` / `已收录 · N`（`N = entries.size`）。
  - 点击行为：触发 `onUnsaveWord`，弹出确认框后循环调用 `vocabRemoveEntry` 删除该词元全部来源，刷新词表与渲染器标记。
- **右侧书签按钮（仅在存在有效 `pendingSource` 时展示）**：
  - 匹配规则：在 `entries` 中查找 `bookId == activeBookId && sectionIndex == activeSection && locator == "range:${startChar}:${endChar}"`。
  - 命中（实心书签）：点击仅调用 `vocabRemoveEntry(matchingEntry.entryId)` 删除当前上下文来源，保留其余来源；若原本通过划词/点词打开，卡片关闭前保留 `cardSource` 快照，可随时点击空心书签重新收藏。
  - 未命中（空心书签）：点击调用 `vocabAddEntry` 追加当前上下文为新来源。

---

## 5. 验证方式
- Rust 核心与存储/词形/句子单测：`cargo test --workspace --exclude reader-ffi --quiet`。
- Android / Apple 原生构建与单测：通过 GitHub Actions `Build & Test` 工作流在 CI 环境完成编译与单测验证。
