use reader_formats::epub::{
    epub_spine_section_weights, evict_epub_cache, extract_epub_spine_plain_text, infer_mime_type,
    inspect_epub, read_epub_resource, read_epub_spine, read_epub_toc, visit_epub_spine_texts,
};
use reader_formats::pdf::{
    extract_pdf_page_plain_text, extract_pdf_page_text, inspect_pdf, inspect_pdf_without_cover,
    is_valid_pdf_header, pdf_drag_selection, pdf_highlight_rects, pdf_hit_test_char,
    pdf_match_words, pdf_page_chars, pdf_paragraph_range_at, pdf_selection_info, pdf_word_range_at,
    render_pdf_page, set_pdfium_search_dir, PdfHighlightRangeRects, PdfPageTextData,
    PdfRenderedPage, PdfTextSelection,
};
/// A collected source together with the book it came from.
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct VocabEntryWithBook {
    pub entry: VocabEntry,
    /// Title of the source book; empty when the row is gone entirely.
    pub book_title: String,
    /// Chapter (or page, for PDF) the source sits in, so the card can show
    /// where the sentence came from.
    pub section_title: String,
    /// False when the book was deleted, in which case jumping is disabled.
    pub book_available: bool,
}

/// A vocabulary hit on a PDF page, ready to draw.
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct VocabPdfMark {
    pub start_char: u32,
    pub end_char: u32,
    pub lemma: String,
    /// 1..=3, drives underline darkness.
    pub depth: u8,
    pub rects: Vec<CorePdfNormalizedRect>,
}

pub use reader_formats::pdf::{
    PdfHighlightRangeRects as CorePdfHighlightRangeRects,
    PdfNormalizedRect as CorePdfNormalizedRect, PdfTextSelection as CorePdfTextSelection,
    PdfWordMatch as CorePdfWordMatch,
};
use reader_formats::txt::{
    decode_txt_slice, index_txt_file, index_txt_file_with_encoding, is_valid_encoding_label,
    read_txt_chapter_plain, render_txt_chapter_xhtml,
};
use reader_formats::{
    convert_chinese_text, convert_xhtml_chinese, detect_format, normalize_xhtml_for_html5,
};
use reader_model::{
    compute_file_book_id, compute_file_sha256, AssetKind, Book, BookFormat, BookNote, BookProgress,
    ChineseConversionMode, CustomAsset, DeviceFormFactor, PdfCropInsets, ReaderError, ReaderResult,
    ReadingStatus, SearchHit, ShelfState, SyncConfig, TocItem, TxtChapterSpan, ViewSettings,
    VocabEntry, VocabLexiconItem, VocabWord,
};
use reader_storage::Storage;
use reader_storage::VocabAddOutcome;
pub use reader_storage::{LibraryQuery, LibrarySort};
pub use reader_sync::SyncOutcome;
pub use reader_translate::TranslateError;
pub mod translation;
use serde::{Deserialize, Serialize};
use std::collections::BTreeSet;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Once};
pub use translation::{TranslationResult, UnlockedTranslation};

static CRYPTO_INIT: Once = Once::new();

fn run_tts_future<F>(fut: F) -> ReaderResult<F::Output>
where
    F: std::future::Future,
{
    if let Ok(handle) = tokio::runtime::Handle::try_current() {
        if handle.runtime_flavor() == tokio::runtime::RuntimeFlavor::MultiThread {
            return Ok(tokio::task::block_in_place(|| handle.block_on(fut)));
        }
    }
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|e| ReaderError::Tts(e.to_string()))?;
    Ok(rt.block_on(fut))
}
const MAX_TXT_FTS_CHAPTERS: usize = 5000;
const MAX_EPUB_FTS_SPINES: usize = 2000;
const MAX_PDF_FTS_PAGES: u32 = 500;
const MAX_SEARCH_HITS: usize = 150;
const MAX_SEARCH_HITS_PER_SECTION: usize = 3;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct CoreHealth {
    pub version: String,
    pub schema_version: u32,
    pub active_books: u32,
    pub data_dir: String,
    pub cache_dir: String,
}

#[derive(Debug, Clone)]
pub struct BookExportInfo {
    pub local_path: String,
    pub suggested_filename: String,
    pub mime_type: String,
}

#[derive(Clone, PartialEq, Eq)]
struct SyncClientCacheKey {
    s3_endpoint: String,
    s3_region: String,
    s3_bucket: String,
    s3_access_key: String,
    s3_secret_key: String,
    s3_path_style: bool,
}

impl SyncClientCacheKey {
    fn from_cfg(cfg: &SyncConfig) -> Self {
        Self {
            s3_endpoint: cfg.s3_endpoint.trim().to_string(),
            s3_region: cfg.s3_region.trim().to_string(),
            s3_bucket: cfg.s3_bucket.trim().to_string(),
            s3_access_key: cfg.s3_access_key.trim().to_string(),
            s3_secret_key: cfg.s3_secret_key.clone(),
            s3_path_style: cfg.s3_path_style,
        }
    }
}

pub struct AppCore {
    data_dir: PathBuf,
    cache_dir: PathBuf,
    storage: Arc<Storage>,
    library_sync_mutex: std::sync::Mutex<()>,
    book_state_locks: reader_sync::BookStateLocks,
    fts_indexing: Arc<std::sync::Mutex<std::collections::HashSet<String>>>,
    download_progress: std::sync::Mutex<std::collections::HashMap<String, (u64, Option<u64>)>>,
    download_cancellations:
        std::sync::Mutex<std::collections::HashMap<String, Arc<std::sync::atomic::AtomicBool>>>,
    cached_sync_client:
        std::sync::Mutex<Option<(SyncClientCacheKey, Arc<reader_sync::RemoteClient>)>>,
    translator: reader_translate::OpenAiCompatibleTranslator,
    translation_cancellations:
        std::sync::Mutex<std::collections::HashMap<String, tokio::sync::watch::Sender<bool>>>,
    /// Offline dictionary; `None` when the resource is missing, which disables
    /// collection rather than failing the app.
    dict: Option<reader_dict::Dictionary>,
    /// Bumped whenever the vocabulary changes so renderers can invalidate
    /// cached markers cheaply.
    vocab_lexicon_version: std::sync::atomic::AtomicU64,
}

/// Maps a character index in a page stream to its UTF-8 byte offset.
///
/// PDF selection offsets count characters of the reconstructed page text, not
/// bytes, so they cannot be used as slice indices directly.
fn pdf_char_index_to_byte(text: &str, char_index: usize) -> Option<usize> {
    if char_index == 0 {
        return Some(0);
    }
    let mut seen = 0usize;
    for (byte_idx, _) in text.char_indices() {
        if seen == char_index {
            return Some(byte_idx);
        }
        seen += 1;
    }
    if seen == char_index {
        Some(text.len())
    } else {
        None
    }
}

/// Parses `range:{start}:{end}` (also `pdf:{page}:{start}:{end}`) into char
/// offsets. Returns `None` when the locator is not a char range.
fn parse_pdf_char_range(locator: &str) -> Option<(usize, usize)> {
    let mut parts = if let Some(rest) = locator.strip_prefix("pdf:") {
        // `pdf:{page}:{start}:{end}` — drop the page, the caller supplies it.
        let mut it = rest.split(':');
        it.next()?;
        it
    } else {
        locator.strip_prefix("range:")?.split(':')
    };
    let start = parts.next()?.parse().ok()?;
    let end = parts.next()?.parse().ok()?;
    Some((start, end))
}

fn now_epoch_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

fn clean_filename_stem(filename: &str) -> String {
    Path::new(filename)
        .file_stem()
        .and_then(|s| s.to_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("未命名书籍")
        .to_string()
}

fn sanitize_filename_component(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    for ch in raw.trim().chars() {
        if matches!(ch, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|') || ch.is_control() {
            out.push('_');
        } else {
            out.push(ch);
        }
    }
    out.trim_matches(|c: char| c == '.' || c.is_whitespace())
        .to_string()
}

/// Upper bound for export file names in UTF-8 bytes, kept below the 255-byte file-name limit of
/// the destination filesystems and the stricter character limits of other platforms.
const MAX_EXPORT_FILENAME_BYTES: usize = 200;

/// Truncates `name` to `max_bytes` UTF-8 bytes on a character boundary, keeping the extension.
fn truncate_filename_bytes(name: &str, max_bytes: usize) -> String {
    if name.len() <= max_bytes {
        return name.to_string();
    }
    let ext_start = name.rfind('.').filter(|&i| {
        i > 0
            && (1..=10).contains(&(name.len() - i - 1))
            && name.as_bytes()[i + 1..]
                .iter()
                .all(u8::is_ascii_alphanumeric)
    });
    let (stem, ext) = match ext_start {
        Some(i) => (&name[..i], &name[i..]),
        None => (name, ""),
    };
    let budget = max_bytes.saturating_sub(ext.len());
    let mut used = 0usize;
    let mut end = 0usize;
    for (i, ch) in stem.char_indices() {
        let len = ch.len_utf8();
        if used + len > budget {
            break;
        }
        used += len;
        end = i + len;
    }
    format!("{}{ext}", &stem[..end])
}

fn build_export_filename(original_filename: &str, title: &str, ext: &str) -> String {
    let suffix = format!(".{ext}");
    let raw_name = Path::new(original_filename)
        .file_name()
        .and_then(|s| s.to_str())
        .map(sanitize_filename_component)
        .unwrap_or_default();
    let candidate = if !raw_name.is_empty() {
        raw_name
    } else {
        let safe_title = sanitize_filename_component(title);
        if safe_title.is_empty() {
            "book".to_string()
        } else {
            safe_title
        }
    };
    let name = if candidate
        .to_ascii_lowercase()
        .ends_with(&suffix.to_ascii_lowercase())
    {
        candidate
    } else {
        format!("{candidate}{suffix}")
    };
    truncate_filename_bytes(&name, MAX_EXPORT_FILENAME_BYTES)
}

fn atomic_copy_if_missing(src: &Path, dst: &Path, expected_size: u64) -> ReaderResult<()> {
    if let Ok(meta) = std::fs::metadata(dst) {
        if meta.len() == expected_size {
            return Ok(());
        }
    }
    let tmp = dst.with_extension("tmp_import");
    let mut reader = std::fs::File::open(src)?;
    let mut writer = std::fs::File::create(&tmp)?;
    std::io::copy(&mut reader, &mut writer)?;
    writer.sync_all()?;
    drop(writer);
    std::fs::rename(&tmp, dst)?;
    Ok(())
}

/// Matches a TOC href against a spine href, tolerating differing prefixes.
///
/// Shared by note titles and vocabulary sources.
fn epub_href_matches_for_toc(toc_href: &str, spine_href: &str) -> bool {
    let clean_a = toc_href
        .split('#')
        .next()
        .unwrap_or("")
        .trim_start_matches("./")
        .trim_start_matches('/');
    let clean_b = spine_href
        .split('#')
        .next()
        .unwrap_or("")
        .trim_start_matches("./")
        .trim_start_matches('/');
    if clean_a.is_empty() || clean_b.is_empty() {
        return false;
    }
    clean_a == clean_b
        || clean_b.ends_with(&format!("/{clean_a}"))
        || clean_a.ends_with(&format!("/{clean_b}"))
}

/// Human-readable chapter label for a section (page + chapter for PDF).
///
/// Shared by note titles and vocabulary sources so both describe a location
/// the same way.
fn resolve_note_section_title(
    format: BookFormat,
    section_index: u32,
    epub_spine: &[String],
    toc: &[TocItem],
) -> String {
    match format {
        BookFormat::Pdf => {
            let mut best_title: Option<&str> = None;
            let mut best_page: u32 = 0;
            let mut has_best = false;
            for item in toc {
                let Some(p) = item.page else { continue };
                let trimmed = item.title.trim();
                if trimmed.is_empty() {
                    continue;
                }
                if p <= section_index && (!has_best || p >= best_page) {
                    best_page = p;
                    best_title = Some(trimmed);
                    has_best = true;
                }
            }
            if let Some(title) = best_title {
                format!("Page {} · {title}", section_index + 1)
            } else {
                format!("Page {}", section_index + 1)
            }
        }
        BookFormat::Epub => {
            if let Some(active_href) = epub_spine.get(section_index as usize) {
                let clean_active = active_href
                    .split('#')
                    .next()
                    .unwrap_or("")
                    .trim_start_matches('/');
                if !clean_active.is_empty() {
                    if let Some(exact) = toc.iter().find(|t| {
                        t.href
                            .split('#')
                            .next()
                            .unwrap_or("")
                            .trim_start_matches('/')
                            == clean_active
                    }) {
                        return exact.title.clone();
                    }
                    if let Some(suffix) = toc
                        .iter()
                        .find(|t| epub_href_matches_for_toc(&t.href, active_href))
                    {
                        return suffix.title.clone();
                    }
                }
                let max_spine = (section_index as usize).min(epub_spine.len().saturating_sub(1));
                for sp_idx in (0..=max_spine).rev() {
                    let sp_href = &epub_spine[sp_idx];
                    if let Some(matched) = toc
                        .iter()
                        .rev()
                        .find(|t| epub_href_matches_for_toc(&t.href, sp_href))
                    {
                        return matched.title.clone();
                    }
                }
            }
            toc.iter()
                .rev()
                .find(|t| t.page.unwrap_or(t.index) <= section_index)
                .map(|t| t.title.clone())
                .unwrap_or_else(|| format!("第 {} 节", section_index + 1))
        }
        BookFormat::Txt => toc
            .iter()
            .rev()
            .find(|t| t.page.unwrap_or(t.index) <= section_index)
            .map(|t| t.title.clone())
            .unwrap_or_else(|| format!("第 {} 节", section_index + 1)),
    }
}

impl AppCore {
    pub fn open(
        data_dir: impl AsRef<Path>,
        cache_dir: impl AsRef<Path>,
        native_lib_dir: Option<PathBuf>,
    ) -> ReaderResult<Self> {
        Self::open_with_dict(data_dir, cache_dir, native_lib_dir, None)
    }

    /// Like [`AppCore::open`] but also loads the offline dictionary from
    /// `dict_path`.
    ///
    /// Platforms must pass a filesystem path the SQLite driver can open: on
    /// Apple targets that is the bundle resource; on Android the asset has to
    /// be extracted from the APK first. `None` (or an unreadable file) disables
    /// the vocabulary collection feature without failing startup.
    pub fn open_with_dict(
        data_dir: impl AsRef<Path>,
        cache_dir: impl AsRef<Path>,
        native_lib_dir: Option<PathBuf>,
        dict_path: Option<PathBuf>,
    ) -> ReaderResult<Self> {
        CRYPTO_INIT.call_once(|| {
            let _ = rustls::crypto::ring::default_provider().install_default();
        });

        if let Some(dir) = native_lib_dir {
            set_pdfium_search_dir(dir);
        }

        let data_dir = data_dir.as_ref().to_path_buf();
        let cache_dir = cache_dir.as_ref().to_path_buf();

        for sub in ["books", "covers", "fonts", "textures"] {
            std::fs::create_dir_all(data_dir.join(sub))?;
        }
        std::fs::create_dir_all(cache_dir.join("tts_cache"))?;

        let db_path = data_dir.join("reader.db");
        let storage = Arc::new(Storage::open(&db_path)?);
        Self::relocate_sandbox_paths(&storage, &data_dir);

        Ok(Self {
            data_dir,
            cache_dir,
            storage,
            library_sync_mutex: std::sync::Mutex::new(()),
            book_state_locks: reader_sync::BookStateLocks::new(),
            fts_indexing: Arc::new(std::sync::Mutex::new(std::collections::HashSet::new())),
            download_progress: std::sync::Mutex::new(std::collections::HashMap::new()),
            download_cancellations: std::sync::Mutex::new(std::collections::HashMap::new()),
            cached_sync_client: std::sync::Mutex::new(None),
            translator: reader_translate::OpenAiCompatibleTranslator::new()?,
            translation_cancellations: std::sync::Mutex::new(std::collections::HashMap::new()),
            dict: dict_path.and_then(|path| reader_dict::Dictionary::open(path).ok().flatten()),
            vocab_lexicon_version: std::sync::atomic::AtomicU64::new(0),
        })
    }

    /// Re-bases stored book/cover/asset absolute paths onto the current `data_dir` when the app's
    /// sandbox container path changes across reinstalls (notably on iOS where every reinstall
    /// generates a new container UUID).
    fn relocate_sandbox_paths(storage: &Storage, data_dir: &Path) {
        const LAST_DATA_DIR_KEY: &str = "core.last_data_dir";
        let current_dir = data_dir.to_string_lossy();
        if let Ok(Some(prev)) = storage.get_sync_kv(LAST_DATA_DIR_KEY) {
            if prev == current_dir.as_ref() {
                return;
            }
        }
        let books_dir = data_dir.join("books");
        let covers_dir = data_dir.join("covers");
        if let Ok(books) = storage.list_books(&LibraryQuery {
            include_deleted: true,
            ..Default::default()
        }) {
            for mut book in books {
                let mut changed = false;
                if let Some(ref raw_local) = book.local_path {
                    if !Path::new(raw_local).exists() {
                        let candidate = Path::new(raw_local)
                            .file_name()
                            .map(|name| books_dir.join(name))
                            .filter(|p| p.exists())
                            .or_else(|| {
                                let ext = match book.format {
                                    BookFormat::Epub => "epub",
                                    BookFormat::Pdf => "pdf",
                                    BookFormat::Txt => "txt",
                                };
                                let fallback = books_dir.join(format!("{}.{ext}", book.book_id));
                                fallback.exists().then_some(fallback)
                            });
                        if let Some(relocated) = candidate {
                            book.local_path = Some(relocated.to_string_lossy().into_owned());
                            changed = true;
                        }
                    }
                }
                if let Some(ref raw_cover) = book.cover_path {
                    if !Path::new(raw_cover).exists() {
                        let candidate = Path::new(raw_cover)
                            .file_name()
                            .map(|name| covers_dir.join(name))
                            .filter(|p| p.exists())
                            .or_else(|| {
                                let fallback = covers_dir.join(format!("{}.jpg", book.book_id));
                                fallback.exists().then_some(fallback)
                            });
                        if let Some(relocated) = candidate {
                            book.cover_path = Some(relocated.to_string_lossy().into_owned());
                            changed = true;
                        }
                    }
                }
                if changed {
                    let _ = storage.upsert_book(&book);
                }
            }
        }

        for (kind, sub) in [(AssetKind::Font, "fonts"), (AssetKind::Texture, "textures")] {
            let dir = data_dir.join(sub);
            if let Ok(assets) = storage.list_custom_assets(kind) {
                for mut asset in assets {
                    if !Path::new(&asset.file_path).exists() {
                        if let Some(name) = Path::new(&asset.file_path).file_name() {
                            let candidate = dir.join(name);
                            if candidate.exists() {
                                asset.file_path = candidate.to_string_lossy().into_owned();
                                let _ = storage.upsert_custom_asset(&asset);
                            }
                        }
                    }
                }
            }
        }
        let _ = storage.set_sync_kv(LAST_DATA_DIR_KEY, current_dir.as_ref());
    }

    pub fn health_check(&self) -> ReaderResult<CoreHealth> {
        Ok(CoreHealth {
            version: env!("CARGO_PKG_VERSION").to_string(),
            schema_version: self.storage.schema_version()?,
            active_books: self.storage.count_active_books()?,
            data_dir: self.data_dir.to_string_lossy().into_owned(),
            cache_dir: self.cache_dir.to_string_lossy().into_owned(),
        })
    }

    fn require_local_book(&self, book_id: &str) -> ReaderResult<(Book, PathBuf)> {
        let book = self
            .storage
            .get_book(book_id)?
            .filter(|b| b.deleted_at.is_none())
            .ok_or_else(|| ReaderError::NotFound(format!("book not found: {book_id}")))?;
        let local_path = book
            .local_path
            .as_deref()
            .filter(|p| Path::new(p).exists())
            .map(PathBuf::from)
            .ok_or_else(|| {
                ReaderError::NotFound(format!("local file missing for book: {book_id}"))
            })?;
        Ok((book, local_path))
    }

    fn save_cover_jpeg(&self, book_id: &str, bytes: &[u8]) -> ReaderResult<(String, String)> {
        let cover_path = self.data_dir.join("covers").join(format!("{book_id}.jpg"));
        let tmp = cover_path.with_extension("jpg.tmp");
        std::fs::write(&tmp, bytes)?;
        std::fs::rename(&tmp, &cover_path)?;
        let sha = compute_file_sha256(&cover_path)?;
        Ok((cover_path.to_string_lossy().into_owned(), sha))
    }

    pub fn import_book(&self, source_path: &Path, original_filename: &str) -> ReaderResult<Book> {
        if !source_path.exists() {
            return Err(ReaderError::NotFound(format!(
                "source file not found: {}",
                source_path.display()
            )));
        }
        let format =
            detect_format(Path::new(original_filename)).or_else(|_| detect_format(source_path))?;

        let file_size = std::fs::metadata(source_path)?.len();
        let book_id = compute_file_book_id(source_path)?;
        let ext = format.as_str().to_ascii_lowercase();
        let dest_path = self.data_dir.join("books").join(format!("{book_id}.{ext}"));
        atomic_copy_if_missing(source_path, &dest_path, file_size)?;

        let mut title = clean_filename_stem(original_filename);
        let mut author = "佚名".to_string();
        let mut language: Option<String> = None;
        let mut description: Option<String> = None;
        let mut page_count: Option<u32> = None;
        let mut cover_path: Option<String> = None;
        let mut cover_sha256: Option<String> = None;
        let mut pending_txt: Option<(String, Vec<TxtChapterSpan>)> = None;
        let mut pdf_pages_for_fts: u32 = 0;

        match format {
            BookFormat::Txt => {
                let indexed = index_txt_file(&dest_path, original_filename, None)?;
                title = indexed.title;
                author = indexed.author;
                description = indexed.description;
                page_count = Some(indexed.chapters.len() as u32);
                pending_txt = Some((indexed.encoding, indexed.chapters));
            }
            BookFormat::Epub => {
                let meta = inspect_epub(&dest_path, original_filename)?;
                title = meta.title;
                author = meta.author;
                language = meta.language;
                description = meta.description;
                page_count = Some(meta.spine.len() as u32);
                if let Some(ref jpeg) = meta.cover_bytes_jpeg {
                    let (p, sha) = self.save_cover_jpeg(&book_id, jpeg)?;
                    cover_path = Some(p);
                    cover_sha256 = Some(sha);
                }
            }
            BookFormat::Pdf => {
                if !is_valid_pdf_header(&dest_path)? {
                    let _ = std::fs::remove_file(&dest_path);
                    return Err(ReaderError::InvalidFormat(
                        "file does not have a valid %PDF- header".to_string(),
                    ));
                }
                if let Ok(pdf_meta) = inspect_pdf(&dest_path) {
                    if let Some(t) = pdf_meta.title {
                        title = t;
                    }
                    if let Some(a) = pdf_meta.author {
                        author = a;
                    }
                    if let Some(d) = pdf_meta.description {
                        description = Some(d);
                    }
                    page_count = Some(pdf_meta.page_count);
                    if let Some(ref jpeg) = pdf_meta.cover_jpeg {
                        let (p, sha) = self.save_cover_jpeg(&book_id, jpeg)?;
                        cover_path = Some(p);
                        cover_sha256 = Some(sha);
                    }
                    pdf_pages_for_fts = pdf_meta.page_count.min(MAX_PDF_FTS_PAGES);
                }
            }
        }

        let now = now_epoch_ms();
        let existing = self.storage.get_book(&book_id)?;
        let was_deleted = existing.as_ref().is_some_and(|b| b.deleted_at.is_some());
        if was_deleted {
            self.storage.purge_book_data(&book_id)?;
        }
        let had_pending_cloud_delete = reader_sync::list_pending_cloud_deletes(&self.storage)
            .map(|ids| ids.iter().any(|id| id == &book_id))
            .unwrap_or(false);
        let active_existing = existing.as_ref().filter(|b| b.deleted_at.is_none());
        let meta_updated_at = existing
            .as_ref()
            .map(|b| now.max(b.meta_updated_at + 1))
            .unwrap_or(now);
        let status_updated_at = match existing.as_ref() {
            Some(b) if b.deleted_at.is_none() => b.status_updated_at,
            Some(b) => now.max(b.status_updated_at + 1),
            None => 0,
        };
        let has_file_on_remote = active_existing
            .map(|b| b.has_file_on_remote)
            .unwrap_or(false);
        let book = Book {
            book_id: book_id.clone(),
            format,
            title,
            author,
            language,
            description,
            page_count,
            file_size,
            original_filename: original_filename.to_string(),
            local_path: Some(dest_path.to_string_lossy().into_owned()),
            cover_path,
            cover_sha256,
            reading_status: active_existing
                .map(|b| b.reading_status)
                .unwrap_or(ReadingStatus::Unread),
            group_name: active_existing.and_then(|b| b.group_name.clone()),
            progress_fraction: active_existing.map(|b| b.progress_fraction).unwrap_or(0.0),
            has_file_on_remote,
            created_at: active_existing.map(|b| b.created_at).unwrap_or(now),
            updated_at: now,
            meta_updated_at,
            status_updated_at,
            deleted_at: None,
        };
        // Persist parent row in `books` before inserting foreign-keyed `txt_meta` / `txt_chapters`.
        self.storage.upsert_book(&book)?;
        if had_pending_cloud_delete {
            let _ = reader_sync::remove_pending_cloud_delete(&self.storage, &book_id);
            let _ = reader_sync::add_pending_cloud_state_reset(&self.storage, &book_id);
        }
        if let Some((ref encoding, ref chapters)) = pending_txt {
            self.storage
                .save_txt_index(&book_id, encoding, None, chapters)?;
            self.index_txt_fts_streaming(&book_id, &dest_path, encoding, chapters)?;
        } else {
            match format {
                BookFormat::Epub => {
                    self.index_epub_fts_streaming(&book_id, &dest_path)?;
                }
                BookFormat::Pdf if pdf_pages_for_fts > 0 => {
                    self.index_pdf_fts_streaming(&book_id, &dest_path, pdf_pages_for_fts)?;
                }
                BookFormat::Txt | BookFormat::Pdf => {}
            }
        }
        Ok(book)
    }

    fn index_txt_fts_streaming(
        &self,
        book_id: &str,
        path: &Path,
        encoding: &str,
        chapters: &[TxtChapterSpan],
    ) -> ReaderResult<()> {
        self.storage
            .replace_book_fts_sections_streaming(book_id, |push| {
                for ch in chapters.iter().take(MAX_TXT_FTS_CHAPTERS) {
                    if let Ok(plain) = read_txt_chapter_plain(path, encoding, ch) {
                        push(ch.chapter_index, &plain)?;
                    }
                }
                Ok(())
            })?;
        Ok(())
    }

    fn index_epub_fts_streaming(&self, book_id: &str, path: &Path) -> ReaderResult<()> {
        self.storage
            .replace_book_fts_sections_streaming(book_id, |push| {
                let empty_skip = BTreeSet::new();
                let mut push_err: Option<ReaderError> = None;
                let _ = visit_epub_spine_texts(path, &empty_skip, |sec_idx, plain| {
                    if (sec_idx as usize) >= MAX_EPUB_FTS_SPINES {
                        return false;
                    }
                    if let Err(err) = push(sec_idx, &plain) {
                        push_err = Some(err);
                        return false;
                    }
                    true
                });
                if let Some(err) = push_err {
                    return Err(err);
                }
                Ok(())
            })?;
        Ok(())
    }

    fn index_pdf_fts_streaming(
        &self,
        book_id: &str,
        path: &Path,
        page_count: u32,
    ) -> ReaderResult<()> {
        let total = page_count.min(MAX_PDF_FTS_PAGES);
        if total == 0 {
            return Ok(());
        }
        self.storage
            .replace_book_fts_sections_streaming(book_id, |push| {
                for page_idx in 0..total {
                    if let Ok(full_text) = extract_pdf_page_plain_text(path, page_idx) {
                        push(page_idx, &full_text)?;
                    }
                }
                Ok(())
            })?;
        Ok(())
    }

    fn spawn_background_fts_index(
        &self,
        book_id: String,
        local_path: PathBuf,
        format: BookFormat,
        page_count: Option<u32>,
    ) {
        if matches!(format, BookFormat::Txt) {
            return;
        }
        if let Ok(mut set) = self.fts_indexing.lock() {
            if !set.insert(book_id.clone()) {
                return;
            }
        }
        let storage = Arc::clone(&self.storage);
        let fts_indexing = Arc::clone(&self.fts_indexing);
        std::thread::spawn(move || {
            struct FtsIndexGuard {
                set: Arc<std::sync::Mutex<std::collections::HashSet<String>>>,
                book_id: String,
            }
            impl Drop for FtsIndexGuard {
                fn drop(&mut self) {
                    if let Ok(mut guard) = self.set.lock() {
                        guard.remove(&self.book_id);
                    }
                }
            }
            let _guard = FtsIndexGuard {
                set: fts_indexing,
                book_id: book_id.clone(),
            };
            if storage.clear_book_fts(&book_id).is_err() {
                return;
            }
            if !storage
                .get_book(&book_id)
                .ok()
                .flatten()
                .is_some_and(|b| b.deleted_at.is_none())
            {
                return;
            }
            const FTS_CHUNK_SIZE: usize = 16;
            let mut batch: Vec<(u32, String)> = Vec::with_capacity(FTS_CHUNK_SIZE);
            match format {
                BookFormat::Epub => {
                    let empty_skip = BTreeSet::new();
                    let _ = visit_epub_spine_texts(&local_path, &empty_skip, |sec_idx, plain| {
                        if (sec_idx as usize) >= MAX_EPUB_FTS_SPINES {
                            return false;
                        }
                        if !plain.trim().is_empty() {
                            batch.push((sec_idx, plain));
                            if batch.len() >= FTS_CHUNK_SIZE {
                                let ok = storage
                                    .append_book_fts_sections(&book_id, &batch)
                                    .unwrap_or(false);
                                batch.clear();
                                if !ok {
                                    return false;
                                }
                            }
                        }
                        true
                    });
                }
                BookFormat::Pdf => {
                    let total = page_count
                        .or_else(|| {
                            inspect_pdf_without_cover(&local_path)
                                .ok()
                                .map(|m| m.page_count)
                        })
                        .unwrap_or(0)
                        .min(MAX_PDF_FTS_PAGES);
                    for page_idx in 0..total {
                        if let Ok(plain) = extract_pdf_page_plain_text(&local_path, page_idx) {
                            if !plain.trim().is_empty() {
                                batch.push((page_idx, plain));
                                if batch.len() >= FTS_CHUNK_SIZE {
                                    let ok = storage
                                        .append_book_fts_sections(&book_id, &batch)
                                        .unwrap_or(false);
                                    batch.clear();
                                    if !ok {
                                        return;
                                    }
                                }
                            }
                        }
                    }
                }
                BookFormat::Txt => {}
            }
            if !batch.is_empty() {
                let _ = storage.append_book_fts_sections(&book_id, &batch);
            }
            storage.shrink_memory();
        });
    }

    pub fn list_books(&self, search: Option<String>) -> ReaderResult<Vec<Book>> {
        self.storage.list_books(&LibraryQuery {
            search,
            ..Default::default()
        })
    }

    pub fn list_books_filtered(&self, query: &LibraryQuery) -> ReaderResult<Vec<Book>> {
        self.storage.list_books(query)
    }

    pub fn get_book(&self, book_id: &str) -> ReaderResult<Option<Book>> {
        Ok(self
            .storage
            .get_book(book_id)?
            .filter(|b| b.deleted_at.is_none()))
    }

    pub fn list_groups(&self) -> ReaderResult<Vec<String>> {
        self.storage.list_groups()
    }

    pub fn load_shelf_state(&self) -> ReaderResult<ShelfState> {
        self.storage.get_shelf_state()
    }

    pub fn save_shelf_state(
        &self,
        selected_group: Option<String>,
        sort_mode: Option<String>,
        is_grid_view: Option<bool>,
    ) -> ReaderResult<ShelfState> {
        let current = self.storage.get_shelf_state()?;
        let state = ShelfState {
            selected_group: selected_group
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty()),
            sort_mode: sort_mode
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty()),
            is_grid_view,
            updated_at: now_epoch_ms().max(current.updated_at + 1),
        };
        self.storage.save_shelf_state(&state)?;
        Ok(state)
    }

    pub fn update_book_meta(
        &self,
        book_id: &str,
        title: String,
        author: String,
        description: Option<String>,
        group_name: Option<String>,
        status: ReadingStatus,
    ) -> ReaderResult<Book> {
        let clean_title = title.trim();
        if clean_title.is_empty() {
            return Err(ReaderError::InvalidFormat(
                "book title cannot be empty".to_string(),
            ));
        }
        let clean_author = if author.trim().is_empty() {
            "佚名"
        } else {
            author.trim()
        };
        self.storage.update_book_metadata(
            book_id,
            clean_title,
            clean_author,
            description.as_deref(),
            group_name.as_deref(),
            status,
            now_epoch_ms(),
        )
    }

    pub fn get_book_export_info(&self, book_id: &str) -> ReaderResult<BookExportInfo> {
        let book = self
            .storage
            .get_book(book_id)?
            .filter(|b| b.deleted_at.is_none())
            .ok_or_else(|| ReaderError::NotFound(format!("book not found: {book_id}")))?;
        let local_path = book
            .local_path
            .as_deref()
            .filter(|p| Path::new(p).is_file())
            .ok_or_else(|| {
                ReaderError::NotFound(format!("local file is not downloaded for book: {book_id}"))
            })?
            .to_string();
        let (ext, mime_type) = match book.format {
            BookFormat::Epub => ("epub", "application/epub+zip"),
            BookFormat::Pdf => ("pdf", "application/pdf"),
            BookFormat::Txt => ("txt", "text/plain"),
        };
        let suggested_filename = build_export_filename(&book.original_filename, &book.title, ext);
        Ok(BookExportInfo {
            local_path,
            suggested_filename,
            mime_type: mime_type.to_string(),
        })
    }

    pub fn update_book_cover(&self, book_id: &str, source_image_path: &Path) -> ReaderResult<Book> {
        if !source_image_path.is_file() {
            return Err(ReaderError::NotFound(format!(
                "cover image not found: {}",
                source_image_path.display()
            )));
        }
        let raw_bytes = std::fs::read(source_image_path)?;
        let normalized = reader_formats::normalize_cover_jpeg_bytes(&raw_bytes);
        let bytes_to_save = normalized.as_deref().unwrap_or(&raw_bytes);
        let (cover_path, cover_sha256) = self.save_cover_jpeg(book_id, bytes_to_save)?;
        self.storage
            .update_book_cover(book_id, &cover_path, &cover_sha256, now_epoch_ms())
    }

    pub fn delete_book(
        &self,
        book_id: &str,
        delete_local_file: bool,
        delete_cloud: bool,
    ) -> ReaderResult<()> {
        if let Some(book) = self.storage.get_book(book_id)? {
            if delete_local_file {
                if let Some(local) = book.local_path {
                    evict_epub_cache(Path::new(&local));
                    let _ = std::fs::remove_file(local);
                }
                if let Some(cover) = book.cover_path {
                    let _ = std::fs::remove_file(cover);
                }
            }
        }
        self.storage.purge_book_data(book_id)?;
        let _ = reader_sync::remove_pending_cloud_state_reset(&self.storage, book_id);
        self.storage
            .soft_delete_book(book_id, now_epoch_ms(), delete_local_file, delete_cloud)?;
        if delete_cloud {
            reader_sync::add_pending_cloud_delete(&self.storage, book_id)?;
        } else {
            let _ = reader_sync::remove_pending_cloud_delete(&self.storage, book_id);
        }
        Ok(())
    }

    pub fn get_book_toc(&self, book_id: &str) -> ReaderResult<Vec<TocItem>> {
        let (book, path) = self.require_local_book(book_id)?;
        match book.format {
            BookFormat::Txt => {
                let mut chapters = self.storage.list_txt_chapters(book_id)?;
                if chapters.is_empty() {
                    let indexed = index_txt_file(&path, &book.original_filename, None)?;
                    self.storage.save_txt_index(
                        book_id,
                        &indexed.encoding,
                        None,
                        &indexed.chapters,
                    )?;
                    chapters = indexed.chapters;
                }
                Ok(chapters
                    .into_iter()
                    .map(|c| TocItem {
                        index: c.chapter_index,
                        title: c.title,
                        href: format!("txt:chapter/{}", c.chapter_index),
                        level: if c.is_volume { 0 } else { 1 },
                        page: Some(c.chapter_index),
                    })
                    .collect())
            }
            BookFormat::Epub => read_epub_toc(&path),
            BookFormat::Pdf => Ok(inspect_pdf_without_cover(&path)?.toc),
        }
    }

    pub fn get_book_toc_converted(
        &self,
        book_id: &str,
        mode: ChineseConversionMode,
    ) -> ReaderResult<Vec<TocItem>> {
        let mut items = self.get_book_toc(book_id)?;
        if mode != ChineseConversionMode::None {
            let book = self.storage.get_book(book_id)?;
            if book
                .as_ref()
                .is_some_and(|b| matches!(b.format, BookFormat::Epub | BookFormat::Txt))
            {
                for item in &mut items {
                    item.title = convert_chinese_text(&item.title, mode);
                }
            }
        }
        Ok(items)
    }

    pub fn get_txt_chapter_xhtml(&self, book_id: &str, chapter_index: u32) -> ReaderResult<String> {
        self.get_txt_chapter_xhtml_converted(book_id, chapter_index, ChineseConversionMode::None)
    }

    pub fn get_txt_chapter_xhtml_converted(
        &self,
        book_id: &str,
        chapter_index: u32,
        mode: ChineseConversionMode,
    ) -> ReaderResult<String> {
        let (book, path) = self.require_local_book(book_id)?;
        if book.format != BookFormat::Txt {
            return Err(ReaderError::InvalidFormat(
                "book is not TXT format".to_string(),
            ));
        }
        let encoding = self
            .storage
            .get_txt_meta(book_id)?
            .map(|(enc, _)| enc)
            .unwrap_or_else(|| "UTF-8".to_string());
        let span = self
            .storage
            .get_txt_chapter(book_id, chapter_index)?
            .ok_or_else(|| {
                ReaderError::NotFound(format!("TXT chapter {chapter_index} not found"))
            })?;
        let plain = read_txt_chapter_plain(&path, &encoding, &span)?;
        let xhtml = render_txt_chapter_xhtml(&span.title, &plain);
        Ok(convert_xhtml_chinese(&xhtml, mode))
    }

    pub fn get_txt_meta(&self, book_id: &str) -> ReaderResult<Option<(String, Option<String>)>> {
        self.storage.get_txt_meta(book_id)
    }

    pub fn set_txt_encoding(
        &self,
        book_id: &str,
        encoding_name: &str,
    ) -> ReaderResult<Vec<TocItem>> {
        let (book, path) = self.require_local_book(book_id)?;
        if book.format != BookFormat::Txt {
            return Err(ReaderError::InvalidFormat(
                "only TXT books support encoding selection".to_string(),
            ));
        }
        let clean_enc = encoding_name.trim();
        if !is_valid_encoding_label(clean_enc) {
            return Err(ReaderError::InvalidFormat(format!(
                "unsupported encoding: {clean_enc}"
            )));
        }
        let existing_regex = self.storage.get_txt_meta(book_id)?.and_then(|(_, r)| r);
        let indexed = index_txt_file_with_encoding(
            &path,
            &book.original_filename,
            existing_regex.as_deref(),
            Some(clean_enc),
        )?;
        self.storage.save_txt_index(
            book_id,
            &indexed.encoding,
            existing_regex.as_deref(),
            &indexed.chapters,
        )?;
        self.index_txt_fts_streaming(book_id, &path, &indexed.encoding, &indexed.chapters)?;

        Ok(indexed
            .chapters
            .into_iter()
            .map(|c| TocItem {
                index: c.chapter_index,
                title: c.title,
                href: format!("txt:chapter/{}", c.chapter_index),
                level: if c.is_volume { 0 } else { 1 },
                page: Some(c.chapter_index),
            })
            .collect())
    }

    pub fn reindex_txt_chapters(
        &self,
        book_id: &str,
        custom_regex: Option<String>,
    ) -> ReaderResult<Vec<TocItem>> {
        let (book, path) = self.require_local_book(book_id)?;
        if book.format != BookFormat::Txt {
            return Err(ReaderError::InvalidFormat(
                "only TXT books support regex chapter reindexing".to_string(),
            ));
        }
        let clean_regex = custom_regex
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty());
        let indexed = index_txt_file(&path, &book.original_filename, clean_regex)?;
        self.storage
            .save_txt_index(book_id, &indexed.encoding, clean_regex, &indexed.chapters)?;

        self.index_txt_fts_streaming(book_id, &path, &indexed.encoding, &indexed.chapters)?;

        Ok(indexed
            .chapters
            .into_iter()
            .map(|c| TocItem {
                index: c.chapter_index,
                title: c.title,
                href: format!("txt:chapter/{}", c.chapter_index),
                level: if c.is_volume { 0 } else { 1 },
                page: Some(c.chapter_index),
            })
            .collect())
    }

    pub fn get_epub_spine(&self, book_id: &str) -> ReaderResult<Vec<String>> {
        let (book, path) = self.require_local_book(book_id)?;
        if book.format != BookFormat::Epub {
            return Err(ReaderError::InvalidFormat(
                "book is not EPUB format".to_string(),
            ));
        }
        let spine = read_epub_spine(&path)?;
        Ok(spine.into_iter().map(|s| s.href).collect())
    }

    pub fn get_book_section_weights(&self, book_id: &str) -> ReaderResult<Vec<u64>> {
        let (book, path) = self.require_local_book(book_id)?;
        match book.format {
            BookFormat::Epub => epub_spine_section_weights(&path),
            BookFormat::Txt => {
                let mut chapters = self.storage.list_txt_chapters(book_id)?;
                if chapters.is_empty() {
                    let indexed = index_txt_file(&path, &book.original_filename, None)?;
                    self.storage.save_txt_index(
                        book_id,
                        &indexed.encoding,
                        None,
                        &indexed.chapters,
                    )?;
                    chapters = indexed.chapters;
                }
                Ok(chapters
                    .into_iter()
                    .map(|c| c.end_byte.saturating_sub(c.start_byte).max(1))
                    .collect())
            }
            BookFormat::Pdf => {
                let count = book.page_count.unwrap_or(1).max(1) as usize;
                Ok(vec![1u64; count])
            }
        }
    }

    pub fn read_epub_resource(&self, book_id: &str, href: &str) -> ReaderResult<(Vec<u8>, String)> {
        self.read_epub_resource_converted(book_id, href, ChineseConversionMode::None)
    }

    pub fn read_epub_resource_converted(
        &self,
        book_id: &str,
        href: &str,
        mode: ChineseConversionMode,
    ) -> ReaderResult<(Vec<u8>, String)> {
        let (book, path) = self.require_local_book(book_id)?;
        if book.format != BookFormat::Epub {
            return Err(ReaderError::InvalidFormat(
                "book is not EPUB format".to_string(),
            ));
        }
        let (bytes, mime) = read_epub_resource(&path, href)?;
        if mime == "application/xhtml+xml" || mime == "text/html" {
            let normalized = normalize_xhtml_for_html5(&bytes);
            let output = if mode != ChineseConversionMode::None {
                convert_xhtml_chinese(&normalized, mode)
            } else {
                normalized
            };
            return Ok((output.into_bytes(), mime));
        }
        Ok((bytes, mime))
    }

    fn require_local_pdf(&self, book_id: &str) -> ReaderResult<PathBuf> {
        let (book, path) = self.require_local_book(book_id)?;
        if book.format != BookFormat::Pdf {
            return Err(ReaderError::InvalidFormat(
                "book is not PDF format".to_string(),
            ));
        }
        Ok(path)
    }

    pub fn render_pdf_page(
        &self,
        book_id: &str,
        page_index: u32,
        target_width_px: u32,
    ) -> ReaderResult<PdfRenderedPage> {
        let path = self.require_local_pdf(book_id)?;
        render_pdf_page(&path, page_index, target_width_px)
    }

    pub fn extract_pdf_page_text(
        &self,
        book_id: &str,
        page_index: u32,
    ) -> ReaderResult<PdfPageTextData> {
        let path = self.require_local_pdf(book_id)?;
        extract_pdf_page_text(&path, page_index)
    }

    pub fn pdf_hit_test_char(
        &self,
        book_id: &str,
        page_index: u32,
        norm_x: f32,
        norm_y: f32,
    ) -> ReaderResult<Option<u32>> {
        let path = self.require_local_pdf(book_id)?;
        pdf_hit_test_char(&path, page_index, norm_x, norm_y)
    }

    pub fn pdf_word_range_at(
        &self,
        book_id: &str,
        page_index: u32,
        norm_x: f32,
        norm_y: f32,
    ) -> ReaderResult<Option<PdfTextSelection>> {
        let path = self.require_local_pdf(book_id)?;
        pdf_word_range_at(&path, page_index, norm_x, norm_y)
    }

    pub fn pdf_paragraph_range_at(
        &self,
        book_id: &str,
        page_index: u32,
        norm_x: f32,
        norm_y: f32,
    ) -> ReaderResult<Option<PdfTextSelection>> {
        let path = self.require_local_pdf(book_id)?;
        pdf_paragraph_range_at(&path, page_index, norm_x, norm_y)
    }

    pub fn pdf_selection_info(
        &self,
        book_id: &str,
        page_index: u32,
        start_char: u32,
        end_char: u32,
    ) -> ReaderResult<PdfTextSelection> {
        let path = self.require_local_pdf(book_id)?;
        pdf_selection_info(&path, page_index, start_char, end_char)
    }

    pub fn pdf_drag_selection(
        &self,
        book_id: &str,
        page_index: u32,
        anchor_start: u32,
        anchor_end: u32,
        norm_x: f32,
        norm_y: f32,
    ) -> ReaderResult<Option<PdfTextSelection>> {
        let path = self.require_local_pdf(book_id)?;
        pdf_drag_selection(&path, page_index, anchor_start, anchor_end, norm_x, norm_y)
    }

    pub fn pdf_highlight_rects(
        &self,
        book_id: &str,
        page_index: u32,
        ranges: Vec<(u32, u32)>,
    ) -> ReaderResult<Vec<PdfHighlightRangeRects>> {
        let path = self.require_local_pdf(book_id)?;
        pdf_highlight_rects(&path, page_index, ranges)
    }

    pub fn search_book(&self, book_id: &str, query: &str) -> ReaderResult<Vec<SearchHit>> {
        let trimmed = query.trim();
        if trimmed.is_empty() {
            return Ok(Vec::new());
        }
        let needle_lower = trimmed.to_lowercase();
        let case_invariant = needle_lower == trimmed
            && !trimmed
                .chars()
                .any(|c| c.to_uppercase().ne(c.to_lowercase()));
        let needle_chars: Vec<char> = needle_lower.chars().collect();
        if needle_chars.is_empty() {
            return Ok(Vec::new());
        }

        let mut hits = Vec::new();
        let Ok((book, path)) = self.require_local_book(book_id) else {
            self.storage
                .visit_book_fts_sections(book_id, |sec_idx, plain| {
                    collect_section_matches(
                        sec_idx,
                        plain,
                        trimmed,
                        &needle_lower,
                        case_invariant,
                        &needle_chars,
                        &mut hits,
                    );
                    hits.len() < MAX_SEARCH_HITS
                })?;
            return Ok(hits);
        };

        match book.format {
            BookFormat::Txt => {
                let mut chapters = self.storage.list_txt_chapters(book_id)?;
                let encoding = if chapters.is_empty() {
                    let indexed = index_txt_file(&path, &book.original_filename, None)?;
                    self.storage.save_txt_index(
                        book_id,
                        &indexed.encoding,
                        None,
                        &indexed.chapters,
                    )?;
                    chapters = indexed.chapters;
                    indexed.encoding
                } else {
                    self.storage
                        .get_txt_meta(book_id)?
                        .map(|(enc, _)| enc)
                        .unwrap_or_else(|| "UTF-8".to_string())
                };
                let mut file = std::fs::File::open(&path)?;
                let mut raw = Vec::new();
                for ch in &chapters {
                    if hits.len() >= MAX_SEARCH_HITS {
                        break;
                    }
                    let byte_len = ch.end_byte.saturating_sub(ch.start_byte) as usize;
                    if byte_len == 0 {
                        continue;
                    }
                    raw.resize(byte_len, 0);
                    file.seek(SeekFrom::Start(ch.start_byte))?;
                    file.read_exact(&mut raw)?;
                    let plain = decode_txt_slice(&raw, &encoding);
                    collect_section_matches(
                        ch.chapter_index,
                        &plain,
                        trimmed,
                        &needle_lower,
                        case_invariant,
                        &needle_chars,
                        &mut hits,
                    );
                }
            }
            BookFormat::Epub => {
                let mut seen_sections = BTreeSet::new();
                self.storage
                    .visit_book_fts_sections(book_id, |sec_idx, plain| {
                        seen_sections.insert(sec_idx);
                        collect_section_matches(
                            sec_idx,
                            plain,
                            trimmed,
                            &needle_lower,
                            case_invariant,
                            &needle_chars,
                            &mut hits,
                        );
                        hits.len() < MAX_SEARCH_HITS
                    })?;
                let expected_spines = book.page_count.unwrap_or(0) as usize;
                if hits.len() < MAX_SEARCH_HITS
                    && (seen_sections.is_empty()
                        || expected_spines == 0
                        || seen_sections.len() < expected_spines)
                {
                    let _ = visit_epub_spine_texts(&path, &seen_sections, |sec_idx, plain| {
                        collect_section_matches(
                            sec_idx,
                            &plain,
                            trimmed,
                            &needle_lower,
                            case_invariant,
                            &needle_chars,
                            &mut hits,
                        );
                        hits.len() < MAX_SEARCH_HITS
                    });
                    hits.sort_by_key(|h| (h.section_index, h.match_offset));
                }
            }
            BookFormat::Pdf => {
                let mut seen_sections = BTreeSet::new();
                self.storage
                    .visit_book_fts_sections(book_id, |page_idx, plain| {
                        seen_sections.insert(page_idx);
                        collect_section_matches(
                            page_idx,
                            plain,
                            trimmed,
                            &needle_lower,
                            case_invariant,
                            &needle_chars,
                            &mut hits,
                        );
                        hits.len() < MAX_SEARCH_HITS
                    })?;
                let total_pages = book.page_count.unwrap_or(0).min(MAX_PDF_FTS_PAGES);
                if hits.len() < MAX_SEARCH_HITS {
                    for page_idx in 0..total_pages {
                        if seen_sections.contains(&page_idx) {
                            continue;
                        }
                        if let Ok(text_data) = extract_pdf_page_text(&path, page_idx) {
                            collect_section_matches(
                                page_idx,
                                &text_data.full_text,
                                trimmed,
                                &needle_lower,
                                case_invariant,
                                &needle_chars,
                                &mut hits,
                            );
                            if hits.len() >= MAX_SEARCH_HITS {
                                break;
                            }
                        }
                    }
                    hits.sort_by_key(|h| (h.section_index, h.match_offset));
                }
            }
        }
        Ok(hits)
    }

    pub fn get_effective_view_settings(
        &self,
        form_factor: DeviceFormFactor,
        book_id: Option<&str>,
    ) -> ReaderResult<ViewSettings> {
        self.storage
            .get_effective_view_settings(form_factor, book_id)
    }

    pub fn save_view_settings(&self, scope: &str, settings: &ViewSettings) -> ReaderResult<()> {
        self.storage
            .save_view_settings(scope, settings, now_epoch_ms())
    }

    pub fn has_book_view_settings(&self, book_id: &str) -> ReaderResult<bool> {
        self.storage.has_book_view_settings(book_id)
    }

    pub fn clear_book_view_settings(&self, book_id: &str) -> ReaderResult<()> {
        self.storage.clear_book_view_settings(book_id)
    }

    pub fn get_or_create_device_id(&self) -> ReaderResult<String> {
        if let Some(existing) = self.storage.get_sync_kv("device_id")? {
            if !existing.trim().is_empty() {
                return Ok(existing);
            }
        }
        let id = uuid::Uuid::new_v4().to_string();
        self.storage.set_sync_kv("device_id", &id)?;
        Ok(id)
    }

    pub fn get_progress(&self, book_id: &str) -> ReaderResult<Option<BookProgress>> {
        self.storage.get_progress(book_id)
    }

    pub fn save_progress(
        &self,
        book_id: &str,
        section_index: u32,
        locator: String,
        fraction: f64,
        page_current: u32,
        page_total: u32,
    ) -> ReaderResult<BookProgress> {
        let clamped_fraction = fraction.clamp(0.0, 1.0);
        let now = now_epoch_ms();
        let device_id = self.get_or_create_device_id()?;
        let progress = BookProgress {
            book_id: book_id.to_string(),
            section_index,
            locator,
            fraction: clamped_fraction,
            page_current: page_current.max(1),
            page_total: page_total.max(1),
            updated_at: now,
            device_id,
        };
        let Some(book) = self.storage.get_book(book_id)? else {
            return Ok(progress);
        };
        if book.deleted_at.is_some() {
            return Ok(progress);
        }
        self.storage.upsert_progress(&progress)?;
        Ok(progress)
    }

    // ---------------------------------------------------------------------
    // Vocabulary book
    // ---------------------------------------------------------------------

    /// True when the offline dictionary loaded, i.e. collecting is possible.
    pub fn vocab_is_available(&self) -> bool {
        self.dict.is_some()
    }

    /// Monotonic counter incremented on every vocabulary mutation.
    pub fn vocab_lexicon_version(&self) -> u64 {
        self.vocab_lexicon_version
            .load(std::sync::atomic::Ordering::SeqCst)
    }

    fn bump_vocab_version(&self) -> u64 {
        self.vocab_lexicon_version
            .fetch_add(1, std::sync::atomic::Ordering::SeqCst)
            + 1
    }

    /// Tests whether a selection may be collected.
    ///
    /// Returns `None` when the dictionary is unavailable, the text is not a
    /// valid English word, or the word is not in the dictionary — in all of
    /// those cases the UI must not show a collect action.
    pub fn vocab_inspect(
        &self,
        book_id: &str,
        section_index: u32,
        locator: &str,
        selected_text: &str,
    ) -> Option<reader_vocab::CollectibleInfo> {
        let vocab = reader_vocab::Vocabulary::new(self.dict.as_ref());
        // PDF selections arrive with surrounding whitespace, so resolve the
        // single word rather than requiring an already-clean token.
        let (lemma, _) = vocab.resolve_single_word(selected_text)?;
        let already = self
            .storage
            .vocab_entries_for_book(book_id, false)
            .map(|entries| {
                entries
                    .iter()
                    .any(|e| e.lemma == lemma && e.locator == locator)
            })
            .unwrap_or(false);
        let _ = section_index;
        vocab.inspect(selected_text, already)
    }

    /// Collects one source.
    ///
    /// `context_text` is the renderer text around the selection and
    /// `context_range` the selection's byte offsets inside it. When both are
    /// absent (or the sentence cannot be derived) the selection text itself is
    /// stored, so collecting never fails just because of context.
    #[allow(clippy::too_many_arguments)]
    pub fn vocab_add_entry(
        &self,
        book_id: &str,
        section_index: u32,
        locator: &str,
        selected_text: &str,
        context_text: Option<&str>,
        context_start: Option<u32>,
        context_end: Option<u32>,
    ) -> ReaderResult<VocabEntry> {
        let vocab = reader_vocab::Vocabulary::new(self.dict.as_ref());
        let (lemma, word_form) = vocab
            .resolve_single_word(selected_text)
            .ok_or_else(|| ReaderError::NotFound("word not collectible".to_string()))?;

        // Sentence capture, in preference order:
        //   1. the renderer's own text window (EPUB/TXT), whose offsets match
        //      the selection exactly;
        //   2. for PDF, the page character stream, which uses the same offsets
        //      as the selection reported by `pdf_selection_info`;
        //   3. the bare selection, so collecting never fails for lack of context.
        let mut sentence = match (context_text, context_start, context_end) {
            // The renderer reports UTF-16 code-unit offsets from a JS string,
            // so they must be converted rather than used as byte offsets.
            (Some(text), Some(start), Some(end)) => {
                reader_vocab::sentence::sentence_at_utf16(text, start as usize, end as usize)
            }
            _ => None,
        };
        if sentence.is_none() {
            sentence = self.pdf_sentence_for_selection(book_id, section_index, locator);
        }
        let sentence = sentence.unwrap_or_else(|| selected_text.trim().to_string());

        let entry_id = uuid::Uuid::new_v4().to_string();
        let now = now_epoch_ms();
        match self.storage.vocab_add_entry(
            &entry_id,
            &lemma,
            &word_form,
            book_id,
            section_index,
            locator,
            &sentence,
            now,
        )? {
            VocabAddOutcome::Inserted(entry) => {
                // Keep site-book rows in sync with the sources that reference
                // them. The normal discovery path is the remote `books/`
                // listing; this covers rows that went missing locally.
                let _ = self.ensure_web_site_books(now);
                self.bump_vocab_version();
                Ok(entry)
            }
            VocabAddOutcome::Duplicate => Err(ReaderError::Storage("vocabDuplicate".to_string())),
            VocabAddOutcome::BookNotFound => {
                Err(ReaderError::NotFound(format!("book {book_id} not found")))
            }
        }
    }

    /// Slices the sentence around a PDF selection from the page's own character
    /// stream. Returns `None` for non-PDF books or unparsable locators.
    fn pdf_sentence_for_selection(
        &self,
        book_id: &str,
        section_index: u32,
        locator: &str,
    ) -> Option<String> {
        // The page number is the PDF section index; the locator only carries
        // character offsets in that page's stream.
        let (start, end) = parse_pdf_char_range(locator)?;
        let path = self.require_local_pdf(book_id).ok()?;
        let chars = pdf_page_chars(&path, section_index).ok()?;
        // `start`/`end` index the page's character array, which drops gaps and
        // may hold multi-byte characters. Map them onto byte offsets first.
        let byte_start = pdf_char_index_to_byte(&chars, start)?;
        let byte_end = pdf_char_index_to_byte(&chars, end)?;
        reader_vocab::sentence::sentence_at(&chars, byte_start, byte_end)
    }

    /// Soft-deletes one source and refreshes the marker version.
    pub fn vocab_remove_entry(&self, entry_id: &str) -> ReaderResult<bool> {
        let removed = self.storage.vocab_remove_entry(entry_id, now_epoch_ms())?;
        if removed {
            self.bump_vocab_version();
        }
        Ok(removed)
    }

    /// Marks or unmarks a lemma as mastered and refreshes the marker version.
    pub fn vocab_set_mastered(&self, lemma: &str, mastered: bool) -> ReaderResult<bool> {
        let changed = self
            .storage
            .vocab_set_mastered(lemma, mastered, now_epoch_ms())?;
        if changed {
            self.bump_vocab_version();
        }
        Ok(changed)
    }

    /// Returns whether `lemma` is currently marked mastered.
    pub fn vocab_is_mastered(&self, lemma: &str) -> ReaderResult<bool> {
        self.storage.vocab_is_mastered(lemma)
    }

    /// Lemmas with at least one live source, newest first.
    pub fn vocab_list(&self) -> ReaderResult<Vec<VocabWord>> {
        self.storage.vocab_list_words()
    }

    /// Live sources for a lemma.
    pub fn vocab_entries(&self, lemma: &str) -> ReaderResult<Vec<VocabEntry>> {
        self.storage.vocab_entries_for_lemma(lemma)
    }

    /// Human-readable chapter for a section, used to label a source.
    fn section_title_for(&self, book: &Book, section_index: u32) -> Option<String> {
        let toc = self.get_book_toc(&book.book_id).ok()?;
        let spine: Vec<String> = if book.format == BookFormat::Epub {
            book.local_path
                .as_deref()
                .and_then(|p| reader_formats::epub::read_epub_spine(Path::new(p)).ok())
                .map(|items| items.into_iter().map(|s| s.href).collect())
                .unwrap_or_default()
        } else {
            Vec::new()
        };
        Some(resolve_note_section_title(
            book.format,
            section_index,
            &spine,
            &toc,
        ))
    }

    /// Live sources for a lemma, each paired with its book's title.
    ///
    /// A source whose book was deleted still reports its title (so history
    /// survives) but `book_available` is false and the UI must not offer to
    /// jump to it.
    pub fn vocab_entries_with_books(&self, lemma: &str) -> ReaderResult<Vec<VocabEntryWithBook>> {
        let entries = self.storage.vocab_entries_for_lemma(lemma)?;
        let mut out = Vec::with_capacity(entries.len());
        for entry in entries {
            let (book_title, book_available, section_title) =
                match self.storage.get_book(&entry.book_id)? {
                    Some(book) => {
                        let title = if reader_model::is_web_site_book(&book) {
                            // Browser sources carry the page title in their
                            // locator. Site books have no TOC, so the reader's
                            // section resolver would report the same "第 1 节"
                            // for every source.
                            reader_model::web_source_title(&entry.locator)
                        } else {
                            self.section_title_for(&book, entry.section_index)
                                .unwrap_or_default()
                        };
                        (book.title, book.deleted_at.is_none(), title)
                    }
                    None => (String::new(), false, String::new()),
                };
            out.push(VocabEntryWithBook {
                entry,
                book_title,
                section_title,
                book_available,
            });
        }
        Ok(out)
    }

    /// Fallback that materializes `books` rows for browser sources whose site
    /// book is missing locally.
    ///
    /// The normal discovery path is the remote `books/` listing performed by
    /// `reader_sync::sync_all`, which runs before any `vocab_entries` write
    /// because `book_id` is a foreign key. This only repairs rows that went
    /// missing out of band (for example a partially restored database).
    ///
    /// Idempotent and O(distinct sites): returns 0 when nothing was missing.
    pub fn ensure_web_site_books(&self, now: i64) -> ReaderResult<usize> {
        let mut created = 0;
        for book_id in self.storage.vocab_distinct_web_book_ids()? {
            if self.storage.get_book(&book_id)?.is_some() {
                continue;
            }
            self.storage
                .upsert_book(&reader_model::web_site_book(&book_id, now))?;
            created += 1;
        }
        Ok(created)
    }

    /// Dictionary entry for a lemma, or `None` when absent/unavailable.
    pub fn vocab_lookup(&self, lemma: &str) -> Option<reader_dict::DictEntry> {
        let dict = self.dict.as_ref()?;
        match dict.lookup(lemma) {
            Ok(entry) => entry,
            Err(err) => {
                tracing::warn!("dictionary lookup failed for {lemma}: {err}");
                None
            }
        }
    }

    /// Marker lexicon: every collected lemma with its depth and surface forms.
    ///
    /// This is intentionally global rather than per-book — a collected word is
    /// highlighted in every book.
    pub fn vocab_mark_lexicon(&self) -> ReaderResult<Vec<VocabLexiconItem>> {
        let words: Vec<VocabWord> = self
            .storage
            .vocab_list_words()?
            .into_iter()
            .filter(|w| w.mastered_at.is_none())
            .collect();
        let vocab = reader_vocab::Vocabulary::new(self.dict.as_ref());
        let lemmas: Vec<String> = words.iter().map(|w| w.lemma.clone()).collect();
        let mut lexicon = vocab.build_lexicon(&lemmas);
        for item in &mut lexicon {
            if let Some(word) = words.iter().find(|w| w.lemma == item.lemma) {
                item.depth = word.depth();
            }
        }
        Ok(lexicon)
    }

    /// Vocabulary markers for one PDF page.
    ///
    /// PDF text has its own coordinate system, so matching happens here on the
    /// page's reconstructed character stream and the drawable rects come back
    /// directly — the UI needs a single call.
    pub fn vocab_pdf_marks(
        &self,
        book_id: &str,
        page_index: u32,
    ) -> ReaderResult<Vec<VocabPdfMark>> {
        let path = self.require_local_pdf(book_id)?;
        let lexicon = self.vocab_mark_lexicon()?;
        if lexicon.is_empty() {
            return Ok(Vec::new());
        }
        let mut depth_by_lemma: std::collections::HashMap<String, u8> =
            std::collections::HashMap::new();
        let mut forms: Vec<(String, String)> = Vec::new();
        for item in lexicon {
            depth_by_lemma.insert(item.lemma.clone(), item.depth);
            for form in item.forms {
                forms.push((form, item.lemma.clone()));
            }
        }
        let matches = pdf_match_words(&path, page_index, forms)?;
        Ok(matches
            .into_iter()
            .map(|m| VocabPdfMark {
                depth: depth_by_lemma.get(&m.lemma).copied().unwrap_or(1),
                start_char: m.start_char,
                end_char: m.end_char,
                lemma: m.lemma,
                rects: m.rects,
            })
            .collect())
    }

    pub fn list_notes(&self, book_id: &str) -> ReaderResult<Vec<BookNote>> {
        self.storage.list_notes(book_id, false)
    }

    pub fn upsert_note(&self, mut note: BookNote) -> ReaderResult<BookNote> {
        let now = now_epoch_ms();
        if note.note_id.trim().is_empty() {
            note.note_id = uuid::Uuid::new_v4().to_string();
        }
        if note.created_at <= 0 {
            note.created_at = now;
        }
        note.updated_at = now;
        note.deleted_at = None;
        self.storage.upsert_note(&note)?;
        Ok(note)
    }

    pub fn delete_note(&self, note_id: &str) -> ReaderResult<()> {
        self.storage.soft_delete_note(note_id, now_epoch_ms())
    }

    pub fn import_custom_asset(
        &self,
        kind: AssetKind,
        source_path: &Path,
        display_name: &str,
    ) -> ReaderResult<CustomAsset> {
        if !source_path.exists() {
            return Err(ReaderError::NotFound(format!(
                "asset file not found: {}",
                source_path.display()
            )));
        }
        let ext = source_path
            .extension()
            .and_then(|s| s.to_str())
            .map(str::to_ascii_lowercase)
            .ok_or_else(|| ReaderError::InvalidFormat("asset missing file extension".into()))?;

        let allowed = match kind {
            AssetKind::Font => matches!(ext.as_str(), "ttf" | "otf" | "woff" | "woff2"),
            AssetKind::Texture => matches!(ext.as_str(), "png" | "jpg" | "jpeg" | "webp" | "svg"),
        };
        if !allowed {
            return Err(ReaderError::InvalidFormat(format!(
                "unsupported {} extension: .{ext}",
                kind.as_str()
            )));
        }

        let asset_id = compute_file_book_id(source_path)?;
        let subdir = match kind {
            AssetKind::Font => "fonts",
            AssetKind::Texture => "textures",
        };
        let dest = self.data_dir.join(subdir).join(format!("{asset_id}.{ext}"));
        let size = std::fs::metadata(source_path)?.len();
        atomic_copy_if_missing(source_path, &dest, size)?;

        let clean_name = clean_filename_stem(display_name);
        let family = if kind == AssetKind::Font {
            Some(format!("ReaderCustom_{}", &asset_id[..8]))
        } else {
            None
        };
        let asset = CustomAsset {
            asset_id,
            kind,
            name: clean_name,
            family,
            file_path: dest.to_string_lossy().into_owned(),
            created_at: now_epoch_ms(),
        };
        self.storage.upsert_custom_asset(&asset)?;
        Ok(asset)
    }

    pub fn list_custom_assets(&self, kind: AssetKind) -> ReaderResult<Vec<CustomAsset>> {
        self.storage.list_custom_assets(kind)
    }

    pub fn delete_custom_asset(&self, asset_id: &str) -> ReaderResult<()> {
        if let Some(asset) = self.storage.get_custom_asset(asset_id)? {
            let _ = std::fs::remove_file(asset.file_path);
        }
        self.storage.delete_custom_asset(asset_id)
    }

    pub fn read_custom_asset_bytes(&self, asset_id: &str) -> ReaderResult<(Vec<u8>, String)> {
        let asset = self
            .storage
            .get_custom_asset(asset_id)?
            .ok_or_else(|| ReaderError::NotFound(format!("asset not found: {asset_id}")))?;
        let bytes = std::fs::read(&asset.file_path)?;
        let mime = infer_mime_type(&asset.file_path).to_string();
        Ok((bytes, mime))
    }
}

const SYNC_CONFIG_KEY: &str = "cloud_sync.config";
const LEGACY_WEBDAV_CONFIG_KEY: &str = "webdav.config";

impl AppCore {
    fn sync_with_device(&self, mut cfg: SyncConfig) -> ReaderResult<SyncConfig> {
        cfg.device_id = self.get_or_create_device_id()?;
        Ok(cfg)
    }

    /// Persist cloud sync settings. Plaintext secrets are never stored here.
    pub fn save_sync_settings(&self, mut cfg: SyncConfig) -> ReaderResult<()> {
        cfg.s3_secret_key = String::new();
        cfg.device_id = String::new();
        cfg.sync_progress = true;
        cfg.sync_bookmarks = true;
        cfg.sync_notes = true;
        cfg.sync_shelf = true;
        // Vocabulary always syncs: the toggle is gone from every client and the
        // field stays so stored configurations keep deserializing.
        cfg.sync_vocabulary = true;
        cfg.sync_books = true;
        cfg.conflict_policy = reader_model::ConflictPolicy::Silent;
        self.storage
            .set_sync_kv(SYNC_CONFIG_KEY, &serde_json::to_string(&cfg)?)?;
        self.storage.delete_sync_kv(LEGACY_WEBDAV_CONFIG_KEY)
    }

    /// Removes the stored cloud sync configuration.
    ///
    /// Turning sync off is a full clear: the next load returns the default
    /// configuration and the user must enter their storage details again.
    /// Secrets live in the platform credential stores and are cleared there.
    pub fn clear_sync_settings(&self) -> ReaderResult<()> {
        self.storage.delete_sync_kv(SYNC_CONFIG_KEY)?;
        self.storage.delete_sync_kv(LEGACY_WEBDAV_CONFIG_KEY)?;
        if let Ok(mut guard) = self.cached_sync_client.lock() {
            *guard = None;
        }
        Ok(())
    }

    pub fn load_sync_settings(&self) -> ReaderResult<SyncConfig> {
        let raw = match self.storage.get_sync_kv(SYNC_CONFIG_KEY)? {
            Some(s) => Some(s),
            None => match self.storage.get_sync_kv(LEGACY_WEBDAV_CONFIG_KEY)? {
                Some(legacy) => {
                    let was_s3 = serde_json::from_str::<serde_json::Value>(&legacy)
                        .ok()
                        .and_then(|v| {
                            v.get("backend")
                                .and_then(|b| b.as_str())
                                .map(|b| b.trim().eq_ignore_ascii_case("s3"))
                        })
                        .unwrap_or(false);
                    self.storage.delete_sync_kv(LEGACY_WEBDAV_CONFIG_KEY)?;
                    if was_s3 {
                        self.storage.set_sync_kv(SYNC_CONFIG_KEY, &legacy)?;
                        Some(legacy)
                    } else {
                        None
                    }
                }
                None => None,
            },
        };
        let mut cfg: SyncConfig = match raw {
            Some(s) => serde_json::from_str(&s)?,
            None => SyncConfig::default(),
        };
        cfg.sync_progress = true;
        cfg.sync_bookmarks = true;
        cfg.sync_notes = true;
        cfg.sync_shelf = true;
        // A configuration saved while the toggle existed may still say false;
        // treat it as on, so vocabulary sync cannot be left silently disabled.
        cfg.sync_vocabulary = true;
        cfg.sync_books = true;
        cfg.conflict_policy = reader_model::ConflictPolicy::Silent;
        self.sync_with_device(cfg)
    }

    pub fn get_sync_logs(&self) -> Vec<String> {
        reader_sync::read_log(&self.storage)
    }

    fn get_or_create_sync_client(
        &self,
        cfg: &SyncConfig,
    ) -> ReaderResult<Arc<reader_sync::RemoteClient>> {
        let key = SyncClientCacheKey::from_cfg(cfg);
        if let Ok(guard) = self.cached_sync_client.lock() {
            if let Some((cached_key, client)) = guard.as_ref() {
                if *cached_key == key {
                    return Ok(Arc::clone(client));
                }
            }
        }
        let client = Arc::new(reader_sync::RemoteClient::new(cfg)?);
        if let Ok(mut guard) = self.cached_sync_client.lock() {
            *guard = Some((key, Arc::clone(&client)));
        }
        Ok(client)
    }

    pub fn sync_test_connection(&self, cfg: SyncConfig) -> ReaderResult<()> {
        reader_sync::test_connection(&cfg)
    }

    pub fn sync_cloud(&self, cfg: SyncConfig) -> ReaderResult<reader_sync::SyncOutcome> {
        let _guard = self
            .library_sync_mutex
            .lock()
            .map_err(|_| ReaderError::Storage("library sync mutex poisoned".to_string()))?;
        let cfg = self.sync_with_device(cfg)?;
        let client = self.get_or_create_sync_client(&cfg)?;
        match reader_sync::sync_all_with_locks(
            &self.storage,
            &cfg,
            &client,
            &self.data_dir,
            &self.book_state_locks,
        ) {
            Ok(o) => Ok(o),
            Err(e) => {
                reader_sync::append_log(&self.storage, &format!("sync failed: {e}"));
                Err(e)
            }
        }
    }

    pub fn sync_cloud_library(&self, cfg: SyncConfig) -> ReaderResult<reader_sync::SyncOutcome> {
        let _guard = self
            .library_sync_mutex
            .lock()
            .map_err(|_| ReaderError::Storage("library sync mutex poisoned".to_string()))?;
        let cfg = self.sync_with_device(cfg)?;
        let client = self.get_or_create_sync_client(&cfg)?;
        match reader_sync::sync_library_changes_with_locks(
            &self.storage,
            &cfg,
            &client,
            &self.data_dir,
            &self.book_state_locks,
        ) {
            Ok(o) => Ok(o),
            Err(e) => {
                reader_sync::append_log(&self.storage, &format!("library sync failed: {e}"));
                Err(e)
            }
        }
        .inspect(|_| {
            // A merge may have added, removed, or trimmed vocabulary sources on
            // this device. Bump the version after a successful sync so open
            // readers re-fetch the marker lexicon; the extra bump costs nothing
            // because renderers only redraw on a value change.
            if cfg.sync_vocabulary {
                self.bump_vocab_version();
            }
        })
    }

    pub fn sync_cloud_book_state(
        &self,
        cfg: SyncConfig,
        book_id: &str,
    ) -> ReaderResult<reader_sync::SyncOutcome> {
        let cfg = self.sync_with_device(cfg)?;
        let client = self.get_or_create_sync_client(&cfg)?;
        let outcome = reader_sync::sync_book_state_with_locks(
            &self.storage,
            &cfg,
            &client,
            book_id,
            Some(&self.book_state_locks),
        )?;
        if cfg.sync_vocabulary {
            self.bump_vocab_version();
        }
        Ok(outcome)
    }

    pub fn sync_cloud_vocab_status(&self, cfg: SyncConfig) -> ReaderResult<()> {
        let cfg = self.sync_with_device(cfg)?;
        let client = self.get_or_create_sync_client(&cfg)?;
        reader_sync::sync_vocab_status_with_client(&self.storage, &cfg, &client)?;
        if cfg.sync_vocabulary {
            self.bump_vocab_version();
        }
        Ok(())
    }

    pub fn delete_remote_book(&self, cfg: SyncConfig, book_id: &str) -> ReaderResult<()> {
        let _guard = self
            .library_sync_mutex
            .lock()
            .map_err(|_| ReaderError::Storage("library sync mutex poisoned".to_string()))?;
        let cfg = self.sync_with_device(cfg)?;
        let client = self.get_or_create_sync_client(&cfg)?;
        reader_sync::delete_remote_book_with_locks(
            &self.storage,
            &cfg,
            &client,
            book_id,
            Some(&self.book_state_locks),
        )
    }

    pub fn resolve_sync_conflict(
        &self,
        cfg: SyncConfig,
        book_id: &str,
        use_remote: bool,
    ) -> ReaderResult<()> {
        let cfg = self.sync_with_device(cfg)?;
        let client = self.get_or_create_sync_client(&cfg)?;
        reader_sync::resolve_conflict_with_locks(
            &self.storage,
            &cfg,
            &client,
            book_id,
            use_remote,
            Some(&self.book_state_locks),
        )
    }

    pub fn get_download_progress(&self, book_id: &str) -> Option<(u64, Option<u64>)> {
        self.download_progress
            .lock()
            .ok()
            .and_then(|map| map.get(book_id).copied())
    }

    pub fn cancel_download(&self, book_id: &str) {
        if let Ok(map) = self.download_cancellations.lock() {
            if let Some(flag) = map.get(book_id) {
                flag.store(true, std::sync::atomic::Ordering::Relaxed);
            }
        }
    }

    pub fn download_remote_book(&self, cfg: SyncConfig, book_id: &str) -> ReaderResult<Book> {
        struct ProgressGuard<'a> {
            map: &'a std::sync::Mutex<std::collections::HashMap<String, (u64, Option<u64>)>>,
            cancellations: &'a std::sync::Mutex<
                std::collections::HashMap<String, Arc<std::sync::atomic::AtomicBool>>,
            >,
            book_id: String,
        }
        impl Drop for ProgressGuard<'_> {
            fn drop(&mut self) {
                if let Ok(mut m) = self.map.lock() {
                    m.remove(&self.book_id);
                }
                if let Ok(mut c) = self.cancellations.lock() {
                    c.remove(&self.book_id);
                }
            }
        }

        let cancel_flag = Arc::new(std::sync::atomic::AtomicBool::new(false));
        if let Ok(mut m) = self.download_progress.lock() {
            m.insert(book_id.to_string(), (0, None));
        }
        if let Ok(mut c) = self.download_cancellations.lock() {
            c.insert(book_id.to_string(), Arc::clone(&cancel_flag));
        }
        let _guard = ProgressGuard {
            map: &self.download_progress,
            cancellations: &self.download_cancellations,
            book_id: book_id.to_string(),
        };

        let cfg = self.sync_with_device(cfg)?;
        let client = self.get_or_create_sync_client(&cfg)?;
        let local_path = reader_sync::download_book_with_client(
            &self.storage,
            &cfg,
            &client,
            book_id,
            &self.data_dir.join("books"),
            &cancel_flag,
            |downloaded, total| {
                if let Ok(mut m) = self.download_progress.lock() {
                    m.insert(book_id.to_string(), (downloaded, total));
                }
            },
        )?;
        let mut book = self
            .storage
            .get_book(book_id)?
            .ok_or_else(|| ReaderError::NotFound(book_id.to_string()))?;

        match book.format {
            BookFormat::Txt => {
                if self.storage.list_txt_chapters(book_id)?.is_empty() {
                    let indexed = index_txt_file(&local_path, &book.original_filename, None)?;
                    let chapter_count = indexed.chapters.len() as u32;
                    self.storage.save_txt_index(
                        book_id,
                        &indexed.encoding,
                        None,
                        &indexed.chapters,
                    )?;
                    if book.page_count.is_none() {
                        book.page_count = Some(chapter_count);
                        self.storage.upsert_book(&book)?;
                    }
                }
            }
            BookFormat::Epub => {
                if book.page_count.is_none() {
                    if let Ok(spine) = read_epub_spine(&local_path) {
                        book.page_count = Some(spine.len() as u32);
                        self.storage.upsert_book(&book)?;
                    }
                }
                self.spawn_background_fts_index(
                    book_id.to_string(),
                    local_path,
                    BookFormat::Epub,
                    book.page_count,
                );
            }
            BookFormat::Pdf => {
                if book.page_count.is_none() {
                    if let Ok(pdf_meta) = inspect_pdf_without_cover(&local_path) {
                        book.page_count = Some(pdf_meta.page_count);
                        self.storage.upsert_book(&book)?;
                    }
                }
                self.spawn_background_fts_index(
                    book_id.to_string(),
                    local_path,
                    BookFormat::Pdf,
                    book.page_count,
                );
            }
        }
        Ok(book)
    }
}

fn build_clean_search_snippet(chars: &[char], match_start: usize, match_end: usize) -> String {
    let win_start = match_start.saturating_sub(24);
    let win_end = (match_end + 48).min(chars.len());
    let mut body = String::with_capacity((win_end - win_start) * 3);
    let mut prev_ws = true;
    for &ch in &chars[win_start..win_end] {
        if ch.is_whitespace() {
            if !prev_ws {
                body.push(' ');
                prev_ws = true;
            }
        } else {
            body.push(ch);
            prev_ws = false;
        }
    }
    let trimmed = body.trim();
    let mut out = String::with_capacity(trimmed.len() + 6);
    if win_start > 0 {
        out.push('…');
    }
    out.push_str(trimmed);
    if win_end < chars.len() {
        out.push('…');
    }
    out
}

fn collect_section_matches(
    section_index: u32,
    text: &str,
    query_trimmed: &str,
    needle_lower: &str,
    case_invariant: bool,
    needle_chars: &[char],
    out: &mut Vec<SearchHit>,
) {
    if out.len() >= MAX_SEARCH_HITS || text.is_empty() || needle_chars.is_empty() {
        return;
    }
    if case_invariant {
        if !text.contains(query_trimmed) {
            return;
        }
    } else if !text.to_lowercase().contains(needle_lower) {
        return;
    }

    let chars: Vec<char> = text.chars().collect();
    let (haystack, folded_to_orig): (Vec<char>, Option<Vec<usize>>) = if case_invariant {
        (chars.clone(), None)
    } else {
        let mut folded = Vec::with_capacity(chars.len());
        let mut map = Vec::with_capacity(chars.len());
        for (orig_idx, &ch) in chars.iter().enumerate() {
            for lc in ch.to_lowercase() {
                folded.push(lc);
                map.push(orig_idx);
            }
        }
        (folded, Some(map))
    };

    let n_len = needle_chars.len();
    if haystack.len() < n_len {
        return;
    }

    let mut pos = 0usize;
    let mut section_hits = 0usize;
    while pos + n_len <= haystack.len()
        && section_hits < MAX_SEARCH_HITS_PER_SECTION
        && out.len() < MAX_SEARCH_HITS
    {
        if haystack[pos..pos + n_len] == *needle_chars {
            let orig_start = folded_to_orig.as_ref().map_or(pos, |m| m[pos]);
            let orig_end = folded_to_orig
                .as_ref()
                .map_or(pos + n_len, |m| m[pos + n_len - 1] + 1)
                .min(chars.len());
            let snippet = build_clean_search_snippet(&chars, orig_start, orig_end);
            out.push(SearchHit {
                section_index,
                snippet,
                match_offset: orig_start as u32,
            });
            section_hits += 1;
            pos += n_len.max(1);
        } else {
            pos += 1;
        }
    }
}

const TTS_CACHE_MAX_BYTES: u64 = 300 * 1024 * 1024;

impl AppCore {
    pub fn tts_voices(&self) -> Vec<reader_model::TtsVoice> {
        reader_tts::curated_default_voices()
    }

    /// Returns the per-book TTS playback rate, defaulting to `1.0`.
    pub fn get_book_tts_rate(&self, book_id: &str) -> ReaderResult<f64> {
        let rate = self
            .storage
            .get_book_tts_rate(book_id)?
            .map(|(r, _)| r)
            .unwrap_or(1.0);
        if rate.is_finite() {
            Ok(rate.clamp(0.5, 3.0))
        } else {
            Ok(1.0)
        }
    }

    /// Persists the per-book TTS playback rate (clamped to `[0.5, 3.0]`).
    pub fn set_book_tts_rate(&self, book_id: &str, rate: f64) -> ReaderResult<()> {
        let sanitized = if rate.is_finite() {
            rate.clamp(0.5, 3.0)
        } else {
            1.0
        };
        self.storage
            .save_book_tts_rate(book_id, sanitized, now_epoch_ms())
    }

    fn is_active_book(&self, book_id: &str) -> ReaderResult<bool> {
        Ok(self
            .storage
            .get_book(book_id)?
            .is_some_and(|b| b.deleted_at.is_none()))
    }

    pub fn get_book_chinese_conversion(
        &self,
        book_id: &str,
    ) -> ReaderResult<Option<ChineseConversionMode>> {
        Ok(self
            .storage
            .get_book_chinese_conversion(book_id)?
            .map(|(mode, _)| mode))
    }

    pub fn set_book_chinese_conversion(
        &self,
        book_id: &str,
        mode: ChineseConversionMode,
    ) -> ReaderResult<()> {
        if !self.is_active_book(book_id)? {
            return Ok(());
        }
        self.storage
            .save_book_chinese_conversion(book_id, mode, now_epoch_ms())
    }

    pub fn get_book_pdf_crop(
        &self,
        book_id: &str,
        is_scrolled: bool,
    ) -> ReaderResult<Option<PdfCropInsets>> {
        Ok(self
            .storage
            .get_book_pdf_crop(book_id, is_scrolled)?
            .map(|(crop, _)| crop.clamped()))
    }

    pub fn set_book_pdf_crop(
        &self,
        book_id: &str,
        is_scrolled: bool,
        crop: PdfCropInsets,
    ) -> ReaderResult<()> {
        if !self.is_active_book(book_id)? {
            return Ok(());
        }
        self.storage
            .save_book_pdf_crop(book_id, is_scrolled, crop.clamped(), now_epoch_ms())
    }

    pub fn migrate_book_pdf_crop(
        &self,
        book_id: &str,
        is_scrolled: bool,
        crop: PdfCropInsets,
    ) -> ReaderResult<()> {
        if !self.is_active_book(book_id)? {
            return Ok(());
        }
        let clamped = crop.clamped();
        if clamped.is_empty() {
            return Ok(());
        }
        self.storage
            .migrate_book_pdf_crop_if_absent(book_id, is_scrolled, clamped)
    }

    /// Plain text of a reading section (TXT chapter / EPUB spine item / PDF page) split into sentences.
    pub fn tts_section_sentences(
        &self,
        book_id: &str,
        section_index: u32,
    ) -> ReaderResult<Vec<String>> {
        let (book, path) = self.require_local_book(book_id)?;
        let conv_mode =
            if let Some((mode, _)) = self.storage.get_book_chinese_conversion(book_id)? {
                mode
            } else {
                self.storage
                    .get_effective_view_settings(DeviceFormFactor::Phone, Some(book_id))
                    .map(|s| s.chinese_conversion)
                    .unwrap_or(ChineseConversionMode::None)
            };
        let text = match book.format {
            BookFormat::Txt => {
                let encoding = self
                    .storage
                    .get_txt_meta(book_id)?
                    .map(|(enc, _)| enc)
                    .unwrap_or_else(|| "UTF-8".to_string());
                let span = self
                    .storage
                    .get_txt_chapter(book_id, section_index)?
                    .ok_or_else(|| {
                        ReaderError::NotFound(format!("TXT chapter {section_index} not found"))
                    })?;
                let plain = read_txt_chapter_plain(&path, &encoding, &span)?;
                if conv_mode != ChineseConversionMode::None {
                    convert_chinese_text(&plain, conv_mode)
                } else {
                    plain
                }
            }
            BookFormat::Epub => {
                let plain = extract_epub_spine_plain_text(&path, section_index)?;
                if conv_mode != ChineseConversionMode::None {
                    convert_chinese_text(&plain, conv_mode)
                } else {
                    plain
                }
            }
            BookFormat::Pdf => {
                return Err(ReaderError::InvalidFormat(
                    "TTS is not supported for PDF".to_string(),
                ));
            }
        };
        Ok(reader_tts::split_sentences(&text, 90))
    }

    /// Synthesize (or fetch from the disk LRU cache) one sentence at fixed 1.0x rate.
    pub fn tts_synthesize(
        &self,
        text: &str,
        voice_id: &str,
        lang: &str,
        _rate: f64,
    ) -> ReaderResult<reader_model::TtsAudioArtifact> {
        let cache_key = reader_tts::compute_tts_cache_key(voice_id, lang, text);
        if let Some(hit) = self.storage.get_tts_cache(&cache_key, now_epoch_ms())? {
            if Path::new(&hit.audio_path).is_file() {
                return Ok(hit);
            }
        }
        const BACKOFF_MS: [u64; 2] = [250, 600];
        let mut last_err = None;
        let mut audio = None;
        for attempt in 0..3 {
            match run_tts_future(reader_tts::synthesize(text, voice_id, lang, 1.0)) {
                Ok(Ok(a)) => {
                    audio = Some(a);
                    break;
                }
                Ok(Err(e)) | Err(e) => {
                    last_err = Some(e);
                    if let Some(&delay_ms) = BACKOFF_MS.get(attempt) {
                        std::thread::sleep(std::time::Duration::from_millis(delay_ms));
                    }
                }
            }
        }
        let audio = audio.ok_or_else(|| {
            last_err.unwrap_or_else(|| ReaderError::Tts("synthesis failed".to_string()))
        })?;
        let dir = self.cache_dir.join("tts_cache");
        std::fs::create_dir_all(&dir)?;
        let file = dir.join(format!("{cache_key}.mp3"));
        let tmp = dir.join(format!("{cache_key}.{}.tmp", std::process::id()));
        std::fs::write(&tmp, &audio.mp3)?;
        if let Err(err) = std::fs::rename(&tmp, &file) {
            let _ = std::fs::remove_file(&tmp);
            return Err(err.into());
        }
        let artifact = reader_model::TtsAudioArtifact {
            cache_key,
            audio_path: file.to_string_lossy().to_string(),
            boundaries: audio.boundaries,
        };
        let evicted = self.storage.put_tts_cache(
            &artifact,
            voice_id,
            audio.mp3.len() as u64,
            now_epoch_ms(),
            TTS_CACHE_MAX_BYTES,
        )?;
        for p in evicted {
            let _ = std::fs::remove_file(p);
        }
        Ok(artifact)
    }

    pub fn tts_cache_stats(&self) -> ReaderResult<(u64, u32)> {
        self.storage.get_tts_cache_stats()
    }

    pub fn clear_tts_cache(&self) -> ReaderResult<u32> {
        let paths = self.storage.clear_tts_cache()?;
        let mut removed = 0u32;
        for p in paths {
            if std::fs::remove_file(&p).is_ok() {
                removed += 1;
            }
        }
        let cache_dir = self.cache_dir.join("tts_cache");
        if let Ok(entries) = std::fs::read_dir(&cache_dir) {
            for entry in entries.flatten() {
                if std::fs::remove_file(entry.path()).is_ok() {
                    removed += 1;
                }
            }
        }
        Ok(removed)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use reader_storage::LibrarySort;
    use std::io::Write;
    use zip::write::SimpleFileOptions;
    use zip::{CompressionMethod, ZipWriter};

    fn test_root(tag: &str) -> PathBuf {
        std::env::temp_dir().join(format!("reader-core-test-{}-{tag}", std::process::id()))
    }

    #[test]
    fn sync_settings_always_keep_vocabulary_sync_on() {
        let root = test_root("sync_vocab_always_on");
        let _ = std::fs::remove_dir_all(&root);
        let core = AppCore::open(root.join("data"), root.join("cache"), None).unwrap();

        // Saving a configuration with the flag off stores it as on: the toggle is
        // gone from every client.
        let cfg = reader_model::SyncConfig {
            sync_vocabulary: false,
            ..Default::default()
        };
        core.save_sync_settings(cfg).unwrap();
        assert!(core.load_sync_settings().unwrap().sync_vocabulary);

        // A configuration an older build wrote with the flag off is also read as
        // on, so vocabulary sync cannot stay silently disabled after the upgrade.
        let stale = reader_model::SyncConfig {
            sync_vocabulary: false,
            ..Default::default()
        };
        core.storage
            .set_sync_kv(SYNC_CONFIG_KEY, &serde_json::to_string(&stale).unwrap())
            .unwrap();
        assert!(core.load_sync_settings().unwrap().sync_vocabulary);

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn clearing_sync_settings_removes_the_stored_configuration() {
        let root = test_root("clear_sync_settings");
        let _ = std::fs::remove_dir_all(&root);
        let core = AppCore::open(root.join("data"), root.join("cache"), None).unwrap();

        let cfg = reader_model::SyncConfig {
            enabled: true,
            s3_endpoint: "https://s3.example.com".to_string(),
            s3_bucket: "reader".to_string(),
            s3_access_key: "key".to_string(),
            ..Default::default()
        };
        core.save_sync_settings(cfg).unwrap();
        assert!(!core.load_sync_settings().unwrap().s3_endpoint.is_empty());

        core.clear_sync_settings().unwrap();
        let cleared = core.load_sync_settings().unwrap();
        assert!(!cleared.enabled);
        assert!(cleared.s3_endpoint.is_empty());
        assert!(cleared.s3_access_key.is_empty());

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn legacy_config_migrates_s3_but_drops_webdav() {
        let root = test_root("legacy_config");
        let _ = std::fs::remove_dir_all(&root);
        let core = AppCore::open(root.join("data"), root.join("cache"), None).unwrap();

        let legacy_s3 = r#"{"enabled":true,"backend":"s3","serverUrl":"","username":"u","password":"p","rootPath":"/","s3Endpoint":"https://s3.example.com","s3Region":"auto","s3Bucket":"reader","s3AccessKey":"ak","s3PathStyle":true,"syncProgress":true,"syncBookmarks":true,"syncNotes":true,"syncShelf":true,"syncBooks":true,"conflictPolicy":"silent","deviceId":""}"#;
        core.storage
            .set_sync_kv(LEGACY_WEBDAV_CONFIG_KEY, legacy_s3)
            .unwrap();
        let migrated = core.load_sync_settings().unwrap();
        assert!(migrated.enabled);
        assert_eq!(migrated.s3_endpoint, "https://s3.example.com");
        assert_eq!(migrated.s3_access_key, "ak");
        assert!(core
            .storage
            .get_sync_kv(LEGACY_WEBDAV_CONFIG_KEY)
            .unwrap()
            .is_none());
        assert!(core.storage.get_sync_kv(SYNC_CONFIG_KEY).unwrap().is_some());

        let legacy_webdav = r#"{"enabled":true,"backend":"webdav","serverUrl":"https://dav.example.com","username":"u","password":"p","rootPath":"/","syncProgress":true,"conflictPolicy":"silent","deviceId":""}"#;
        core.clear_sync_settings().unwrap();
        core.storage
            .set_sync_kv(LEGACY_WEBDAV_CONFIG_KEY, legacy_webdav)
            .unwrap();
        let dropped = core.load_sync_settings().unwrap();
        assert!(!dropped.enabled);
        assert!(dropped.s3_endpoint.is_empty());
        assert!(core
            .storage
            .get_sync_kv(LEGACY_WEBDAV_CONFIG_KEY)
            .unwrap()
            .is_none());

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn app_core_bootstraps_directories_and_db() {
        let root = test_root("bootstrap");
        let _ = std::fs::remove_dir_all(&root);
        let core = AppCore::open(root.join("data"), root.join("cache"), None).unwrap();
        let health = core.health_check().unwrap();
        assert_eq!(health.schema_version, 6);
        assert_eq!(health.active_books, 0);
        assert!(root.join("data/reader.db").exists());
        assert!(root.join("data/books").exists());
        assert!(root.join("cache/tts_cache").exists());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn imports_searches_updates_and_deletes_txt_and_epub() {
        let root = test_root("library_e2e");
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        let core = AppCore::open(root.join("data"), root.join("cache"), None).unwrap();

        let txt_src = root.join("src_novel.txt");
        std::fs::write(
            &txt_src,
            "书名：云端风起\n作者：陈墨\n第一章 启程\n清晨的机场薄雾弥漫。\n第二章 相逢\nCoffee shop near the harbor.\n",
        )
        .unwrap();

        let epub_src = root.join("src_book.epub");
        {
            let f = std::fs::File::create(&epub_src).unwrap();
            let mut zip = ZipWriter::new(f);
            let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
            let deflated =
                SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
            zip.start_file("mimetype", stored).unwrap();
            zip.write_all(b"application/epub+zip").unwrap();
            zip.start_file("META-INF/container.xml", deflated).unwrap();
            zip.write_all(
                br#"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#,
            ).unwrap();
            zip.start_file("content.opf", deflated).unwrap();
            zip.write_all(
                br#"<?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>EPUB Core Test</dc:title><dc:creator>Ada</dc:creator></metadata><manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/></spine></package>"#,
            ).unwrap();
            zip.start_file("ch1.xhtml", deflated).unwrap();
            zip.write_all(
                b"<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>UniqueEpubKeyword appears here.</p></body></html>",
            ).unwrap();
            zip.finish().unwrap();
        }

        let txt_book = core.import_book(&txt_src, "云端风起.txt").unwrap();
        assert_eq!(txt_book.format, BookFormat::Txt);
        assert_eq!(txt_book.title, "云端风起");
        assert_eq!(txt_book.author, "陈墨");

        let epub_book = core.import_book(&epub_src, "src_book.epub").unwrap();
        assert_eq!(epub_book.format, BookFormat::Epub);
        assert_eq!(epub_book.title, "EPUB Core Test");

        let toc = core.get_book_toc(&txt_book.book_id).unwrap();
        assert_eq!(toc.len(), 2);
        let xhtml = core.get_txt_chapter_xhtml(&txt_book.book_id, 1).unwrap();
        assert!(xhtml.contains("Coffee shop near the harbor"));

        let epub_spine = core.get_epub_spine(&epub_book.book_id).unwrap();
        assert_eq!(epub_spine, vec!["ch1.xhtml"]);

        let txt_weights = core.get_book_section_weights(&txt_book.book_id).unwrap();
        assert_eq!(txt_weights.len(), 2);
        assert!(txt_weights.iter().all(|&w| w > 0));
        let epub_weights = core.get_book_section_weights(&epub_book.book_id).unwrap();
        assert_eq!(epub_weights.len(), 1);
        assert!(epub_weights[0] > 0);

        assert_eq!(
            core.search_book(&txt_book.book_id, "harbor").unwrap().len(),
            1
        );
        assert_eq!(
            core.search_book(&epub_book.book_id, "UniqueEpubKeyword")
                .unwrap()
                .len(),
            1
        );
        assert!(matches!(
            core.pdf_hit_test_char(&epub_book.book_id, 0, 0.5, 0.5),
            Err(ReaderError::InvalidFormat(_))
        ));
        assert!(matches!(
            core.pdf_drag_selection(&epub_book.book_id, 0, 0, 1, 0.5, 0.5),
            Err(ReaderError::InvalidFormat(_))
        ));

        let updated = core
            .update_book_meta(
                &txt_book.book_id,
                "云端风起（修订）".to_string(),
                "陈墨".to_string(),
                Some("一部关于云端世界的科幻小说。".to_string()),
                Some("科幻".to_string()),
                ReadingStatus::Reading,
            )
            .unwrap();
        assert_eq!(
            updated.description.as_deref(),
            Some("一部关于云端世界的科幻小说。")
        );
        assert_eq!(updated.group_name.as_deref(), Some("科幻"));
        assert_eq!(core.list_groups().unwrap(), vec!["科幻".to_string()]);
        let export_info = core.get_book_export_info(&txt_book.book_id).unwrap();
        assert!(Path::new(&export_info.local_path).is_file());
        assert_eq!(export_info.mime_type, "text/plain");
        assert!(export_info.suggested_filename.ends_with(".txt"));

        let filtered = core
            .list_books_filtered(&LibraryQuery {
                format: Some(BookFormat::Txt),
                group_name: Some("科幻".to_string()),
                sort: LibrarySort::TitleAsc,
                ..Default::default()
            })
            .unwrap();
        assert_eq!(filtered.len(), 1);
        assert_eq!(filtered[0].book_id, txt_book.book_id);

        core.delete_book(&txt_book.book_id, true, false).unwrap();
        assert!(core.get_book(&txt_book.book_id).unwrap().is_none());
        assert!(!Path::new(txt_book.local_path.as_ref().unwrap()).exists());

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn m3_progress_notes_assets_encoding_and_zhconv() {
        let root = test_root("m3_features");
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        let core = AppCore::open(root.join("data"), root.join("cache"), None).unwrap();

        let txt_src = root.join("conv.txt");
        let gbk_text = "第一章 简体起步\n我们在图书馆阅读电子书。\n";
        let (encoded, _, _) = encoding_rs::GB18030.encode(gbk_text);
        std::fs::write(&txt_src, encoded.as_ref()).unwrap();

        let book = core.import_book(&txt_src, "conv.txt").unwrap();
        core.set_txt_encoding(&book.book_id, "GB18030").unwrap();
        let (enc, _) = core.get_txt_meta(&book.book_id).unwrap().unwrap();
        assert_eq!(enc.to_uppercase(), "GB18030");

        let trad_html = core
            .get_txt_chapter_xhtml_converted(&book.book_id, 0, ChineseConversionMode::S2T)
            .unwrap();
        assert!(trad_html.contains("圖書館"));

        let before_progress = core.get_book(&book.book_id).unwrap().unwrap();
        let saved_p = core
            .save_progress(&book.book_id, 0, "char:10".to_string(), 0.5, 2, 4)
            .unwrap();
        assert_eq!(saved_p.page_current, 2);
        assert_eq!(
            core.get_progress(&book.book_id).unwrap().unwrap().locator,
            "char:10"
        );
        let after_progress = core.get_book(&book.book_id).unwrap().unwrap();
        assert_eq!(
            after_progress.status_updated_at,
            before_progress.status_updated_at
        );
        assert_eq!(after_progress.group_name, before_progress.group_name);

        let note = core
            .upsert_note(BookNote {
                note_id: String::new(),
                book_id: book.book_id.clone(),
                note_type: reader_model::NoteType::Note,
                section_index: 0,
                locator: "range:0:8".to_string(),
                quote_text: Some("在图书馆阅读".to_string()),
                note_text: Some("重点段落".to_string()),
                color: "yellow".to_string(),
                style: reader_model::HighlightStyle::Highlight,
                created_at: 0,
                updated_at: 0,
                deleted_at: None,
            })
            .unwrap();
        assert_eq!(core.list_notes(&book.book_id).unwrap().len(), 1);
        core.delete_note(&note.note_id).unwrap();
        assert!(core.list_notes(&book.book_id).unwrap().is_empty());

        let font_src = root.join("CustomFont.ttf");
        std::fs::write(&font_src, b"dummy-ttf-bytes").unwrap();
        let asset = core
            .import_custom_asset(AssetKind::Font, &font_src, "My Serif.ttf")
            .unwrap();
        assert!(core.list_custom_assets(AssetKind::Font).unwrap().len() == 1);
        let (bytes, mime) = core.read_custom_asset_bytes(&asset.asset_id).unwrap();
        assert_eq!(bytes, b"dummy-ttf-bytes");
        assert_eq!(mime, "font/ttf");
        core.delete_custom_asset(&asset.asset_id).unwrap();
        assert!(core.list_custom_assets(AssetKind::Font).unwrap().is_empty());

        assert!(!core.has_book_view_settings(&book.book_id).unwrap());
        core.save_view_settings(
            &format!("book:{}", book.book_id),
            &ViewSettings::default_for_phone(),
        )
        .unwrap();
        assert!(core.has_book_view_settings(&book.book_id).unwrap());
        core.clear_book_view_settings(&book.book_id).unwrap();
        assert!(!core.has_book_view_settings(&book.book_id).unwrap());

        let new_cover = root.join("cover.png");
        std::fs::write(&new_cover, b"fake-cover-jpeg-bytes").unwrap();
        let covered = core.update_book_cover(&book.book_id, &new_cover).unwrap();
        assert!(covered.cover_path.is_some());
        assert!(covered.cover_sha256.is_some());

        let (bytes, count) = core.tts_cache_stats().unwrap();
        assert_eq!((bytes, count), (0, 0));
        let cleared = core.clear_tts_cache().unwrap();
        assert_eq!(cleared, 0);

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn delete_and_reimport_resets_progress_notes_and_metadata() {
        let root = test_root("delete_reimport");
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        let core = AppCore::open(root.join("data"), root.join("cache"), None).unwrap();

        let txt_src = root.join("reimport_sample.txt");
        std::fs::write(
            &txt_src,
            "第一章 开始\n第一段测试正文内容足够长以供记录阅读进度与笔记。\n",
        )
        .unwrap();

        let original = core.import_book(&txt_src, "reimport_sample.txt").unwrap();
        core.update_book_meta(
            &original.book_id,
            "自定义标题".to_string(),
            "自定义作者".to_string(),
            Some("自定义简介".to_string()),
            Some("小说".to_string()),
            ReadingStatus::Reading,
        )
        .unwrap();
        core.save_progress(&original.book_id, 0, "char:18".to_string(), 0.75, 3, 4)
            .unwrap();
        core.upsert_note(BookNote {
            note_id: String::new(),
            book_id: original.book_id.clone(),
            note_type: reader_model::NoteType::Note,
            section_index: 0,
            locator: "range:0:6".to_string(),
            quote_text: Some("第一段".to_string()),
            note_text: Some("测试笔记".to_string()),
            color: "yellow".to_string(),
            style: reader_model::HighlightStyle::Highlight,
            created_at: 0,
            updated_at: 0,
            deleted_at: None,
        })
        .unwrap();
        core.save_view_settings(
            &format!("book:{}", original.book_id),
            &ViewSettings::default_for_phone(),
        )
        .unwrap();

        // Delete locally + queue cloud delete.
        core.delete_book(&original.book_id, true, true).unwrap();
        assert!(core.get_book(&original.book_id).unwrap().is_none());
        assert!(core.get_progress(&original.book_id).unwrap().is_none());
        assert!(core.list_notes(&original.book_id).unwrap().is_empty());
        assert!(!core.has_book_view_settings(&original.book_id).unwrap());

        // Late save_progress flush after deletion must be a no-op.
        let _ = core
            .save_progress(&original.book_id, 0, "char:20".to_string(), 0.9, 4, 4)
            .unwrap();
        assert!(core.get_progress(&original.book_id).unwrap().is_none());

        // Re-import the exact same file: all progress, status, group, notes, and per-book settings start clean.
        std::thread::sleep(std::time::Duration::from_millis(2));
        let reimported = core.import_book(&txt_src, "reimport_sample.txt").unwrap();
        assert_eq!(reimported.book_id, original.book_id);
        assert_eq!(reimported.reading_status, ReadingStatus::Unread);
        assert!(reimported.group_name.is_none());
        assert_eq!(reimported.progress_fraction, 0.0);
        assert!(reimported.created_at > original.created_at);
        assert!(core.get_progress(&reimported.book_id).unwrap().is_none());
        assert!(core.list_notes(&reimported.book_id).unwrap().is_empty());
        assert!(!core.has_book_view_settings(&reimported.book_id).unwrap());
        assert_eq!(
            reader_sync::list_pending_cloud_state_resets(&core.storage).unwrap(),
            vec![reimported.book_id.clone()]
        );

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn search_book_supports_single_cjk_char_cjk_substrings_and_case_insensitive_ascii() {
        let root = test_root("search_cjk_substring");
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        let core = AppCore::open(root.join("data"), root.join("cache"), None).unwrap();

        let txt_src = root.join("search_sample.txt");
        let mut txt_body = String::from("第一章 起风\n清晨薄雾。\n");
        for i in 2..=600 {
            if i == 550 {
                txt_body.push_str(&format!(
                    "第{i}章 深山\n许芝觉得自己快被烤化了，许公子也无可奈何。\n"
                ));
            } else {
                txt_body.push_str(&format!("第{i}章 过客\n山风吹过松林。\n"));
            }
        }
        std::fs::write(&txt_src, txt_body).unwrap();
        let txt_book = core.import_book(&txt_src, "search_sample.txt").unwrap();

        let single_hits = core.search_book(&txt_book.book_id, "许").unwrap();
        assert_eq!(single_hits.len(), 2);
        assert_eq!(single_hits[0].section_index, 549);
        assert_eq!(single_hits[1].section_index, 549);
        assert!(single_hits[1].match_offset > single_hits[0].match_offset);
        assert!(!single_hits[0].snippet.contains('['));

        let pair_hits = core.search_book(&txt_book.book_id, "许芝").unwrap();
        assert_eq!(pair_hits.len(), 1);
        assert_eq!(pair_hits[0].section_index, 549);
        assert!(pair_hits[0].snippet.contains("许芝"));

        let epub_src = root.join("cjk_search.epub");
        {
            let f = std::fs::File::create(&epub_src).unwrap();
            let mut zip = ZipWriter::new(f);
            let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
            let deflated =
                SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
            zip.start_file("mimetype", stored).unwrap();
            zip.write_all(b"application/epub+zip").unwrap();
            zip.start_file("META-INF/container.xml", deflated).unwrap();
            zip.write_all(
                br#"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#,
            )
            .unwrap();
            zip.start_file("content.opf", deflated).unwrap();
            zip.write_all(
                br#"<?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Search EPUB</dc:title><dc:creator>Ada</dc:creator></metadata><manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/></spine></package>"#,
            )
            .unwrap();
            zip.start_file("ch1.xhtml", deflated).unwrap();
            zip.write_all(
                "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>许芝觉得Coffee香气四溢。</p></body></html>"
                    .as_bytes(),
            )
            .unwrap();
            zip.finish().unwrap();
        }
        let epub_book = core.import_book(&epub_src, "cjk_search.epub").unwrap();
        assert_eq!(core.search_book(&epub_book.book_id, "许").unwrap().len(), 1);
        assert_eq!(
            core.search_book(&epub_book.book_id, "COFFEE")
                .unwrap()
                .len(),
            1
        );

        let compat_epub = root.join("xhtml_compat.epub");
        {
            let f = std::fs::File::create(&compat_epub).unwrap();
            let mut zip = ZipWriter::new(f);
            let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
            let deflated =
                SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
            zip.start_file("mimetype", stored).unwrap();
            zip.write_all(b"application/epub+zip").unwrap();
            zip.start_file("META-INF/container.xml", deflated).unwrap();
            zip.write_all(
                br#"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#,
            )
            .unwrap();
            zip.start_file("content.opf", deflated).unwrap();
            zip.write_all(
                br#"<?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Compat EPUB</dc:title><dc:creator>Ada</dc:creator></metadata><manifest><item id="c1" href="ch1.xml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/></spine></package>"#,
            )
            .unwrap();
            zip.start_file("ch1.xml", deflated).unwrap();
            zip.write_all(
                r#"<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd" [
  <!ENTITY nbsp "&#160;">
]>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title/><style><![CDATA[p { color: black; }]]></style></head><body><p>简体测试</p></body></html>"#.as_bytes(),
            )
            .unwrap();
            zip.finish().unwrap();
        }
        let compat_book = core.import_book(&compat_epub, "xhtml_compat.epub").unwrap();
        let (raw_norm, compat_mime) = core
            .read_epub_resource(&compat_book.book_id, "ch1.xml")
            .unwrap();
        assert_eq!(compat_mime, "application/xhtml+xml");
        let norm_str = String::from_utf8(raw_norm).unwrap();
        assert!(norm_str.starts_with("<!DOCTYPE html>"));
        assert!(!norm_str.contains("<?xml"));
        assert!(!norm_str.contains("ENTITY"));
        assert!(norm_str.contains("<title></title>"));
        assert!(norm_str.contains("<style>p { color: black; }</style>"));

        let (conv_norm, _) = core
            .read_epub_resource_converted(
                &compat_book.book_id,
                "ch1.xml",
                ChineseConversionMode::S2T,
            )
            .unwrap();
        let conv_str = String::from_utf8(conv_norm).unwrap();
        assert!(conv_str.contains("<p>簡體測試</p>"));

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn resolve_note_section_title_maps_epub_spine_href_instead_of_toc_index() {
        let spine = vec![
            "Text/cover.xhtml".to_string(),
            "Text/preface.xhtml".to_string(),
            "Text/ch01.xhtml".to_string(),
            "Text/ch01_sub.xhtml".to_string(),
            "Text/ch06.xhtml".to_string(),
        ];
        // Note: TOC skips cover/preface and maps index 0 -> ch01, index 1 -> ch01#s2, index 2 -> ch06!
        let toc = vec![
            TocItem {
                index: 0,
                title: "第一章 為什麼我們是人？".to_string(),
                href: "Text/ch01.xhtml".to_string(),
                level: 0,
                page: None,
            },
            TocItem {
                index: 1,
                title: "1.1 延伸小节".to_string(),
                href: "Text/ch01.xhtml#sec2".to_string(),
                level: 1,
                page: None,
            },
            TocItem {
                index: 2,
                title: "第六章 基因的自私算盤".to_string(),
                href: "Text/ch06.xhtml".to_string(),
                level: 0,
                page: None,
            },
        ];

        // Spine index 2 ("Text/ch01.xhtml") must resolve to Chapter 1, NOT TOC index 2 ("第六章")!
        assert_eq!(
            resolve_note_section_title(BookFormat::Epub, 2, &spine, &toc),
            "第一章 為什麼我們是人？"
        );
        // Unlisted spine 3 ("Text/ch01_sub.xhtml") falls back to owning chapter (ch01 / 1.1)
        assert_eq!(
            resolve_note_section_title(BookFormat::Epub, 3, &spine, &toc),
            "1.1 延伸小节"
        );
        assert_eq!(
            resolve_note_section_title(BookFormat::Epub, 4, &spine, &toc),
            "第六章 基因的自私算盤"
        );
    }

    #[test]
    fn resolve_note_section_title_formats_pdf_chapter_and_fallbacks() {
        let toc = vec![
            TocItem {
                index: 0,
                title: "Chapter 1".to_string(),
                href: "page:5".to_string(),
                level: 0,
                page: Some(5),
            },
            TocItem {
                index: 1,
                title: "Inputs to Intrinsic Valuation".to_string(),
                href: "page:30".to_string(),
                level: 0,
                page: Some(30),
            },
            TocItem {
                index: 2,
                title: "Cover Link".to_string(),
                href: "page:0".to_string(),
                level: 0,
                page: Some(0),
            },
        ];

        assert_eq!(
            resolve_note_section_title(BookFormat::Pdf, 39, &[], &toc),
            "Page 40 · Inputs to Intrinsic Valuation"
        );
        assert_eq!(
            resolve_note_section_title(BookFormat::Pdf, 0, &[], &toc[..2]),
            "Page 1"
        );
        assert_eq!(
            resolve_note_section_title(BookFormat::Pdf, 39, &[], &[]),
            "Page 40"
        );
    }

    #[test]
    fn build_export_filename_keeps_short_names_untouched() {
        assert_eq!(
            build_export_filename("三体.epub", "ignored", "epub"),
            "三体.epub"
        );
        assert_eq!(
            build_export_filename("三体", "ignored", "epub"),
            "三体.epub"
        );
        assert_eq!(
            build_export_filename("", "书名/子书", "txt"),
            "书名_子书.txt"
        );
    }

    #[test]
    fn build_export_filename_caps_long_names_in_utf8_bytes() {
        let long_chinese = format!("{}.txt", "三体".repeat(120));
        let out = build_export_filename(&long_chinese, "", "txt");
        assert!(
            out.len() <= MAX_EXPORT_FILENAME_BYTES,
            "{} bytes",
            out.len()
        );
        assert!(out.ends_with(".txt"));
        assert!(out.starts_with("三体"));

        let long_ascii = format!("{}.epub", "a".repeat(300));
        let out = build_export_filename(&long_ascii, "", "epub");
        assert!(out.len() <= MAX_EXPORT_FILENAME_BYTES);
        assert!(out.ends_with(".epub"));
    }

    #[test]
    fn build_export_filename_falls_back_to_title_when_capped() {
        let long_title = "长".repeat(100);
        let out = build_export_filename("", &long_title, "txt");
        assert!(out.len() <= MAX_EXPORT_FILENAME_BYTES);
        assert!(out.ends_with(".txt"));
        assert!(out.starts_with('长'));
    }

    #[test]
    fn truncate_filename_bytes_never_splits_a_code_point() {
        // "é" is 2 UTF-8 bytes: a 9-byte budget must leave a 5-byte stem of 2 chars, not a broken one.
        let out = truncate_filename_bytes(&format!("{}.pdf", "é".repeat(10)), 9);
        assert_eq!(out, "éé.pdf");
        assert!(std::str::from_utf8(out.as_bytes()).is_ok());
    }

    #[test]
    fn get_book_toc_converted_follows_the_chinese_mode() {
        let root = std::env::temp_dir().join(format!(
            "reader_toc_conv_test_{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&root).unwrap();
        let src_txt = root.join("trad.txt");
        std::fs::write(&src_txt, "第一章 為什麼我們是人？\n這是測試正文。\n").unwrap();

        let core = AppCore::open(root.join("data"), root.join("cache"), None).unwrap();
        let book = core.import_book(&src_txt, "trad.txt").unwrap();

        let orig_toc = core
            .get_book_toc_converted(&book.book_id, ChineseConversionMode::None)
            .unwrap();
        assert_eq!(orig_toc[0].title, "第一章 為什麼我們是人？");

        let simp_toc = core
            .get_book_toc_converted(&book.book_id, ChineseConversionMode::T2S)
            .unwrap();
        assert_eq!(simp_toc[0].title, "第一章 为什么我们是人？");

        let roundtrip_toc = core
            .get_book_toc_converted(&book.book_id, ChineseConversionMode::S2T)
            .unwrap();
        assert_eq!(roundtrip_toc[0].title, "第一章 為什麼我們是人？");

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn run_tts_future_executes_without_runtime_or_inside_tokio_runtime() {
        let plain = run_tts_future(async { 42u32 }).unwrap();
        assert_eq!(plain, 42);

        let rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(1)
            .enable_all()
            .build()
            .unwrap();

        let from_blocking = rt.block_on(async {
            tokio::task::spawn_blocking(|| run_tts_future(async { 99u32 }).unwrap())
                .await
                .unwrap()
        });
        assert_eq!(from_blocking, 99);

        let from_worker = rt.block_on(async { run_tts_future(async { 7u32 }).unwrap() });
        assert_eq!(from_worker, 7);
    }

    #[test]
    fn book_state_sync_runs_concurrently_while_library_upload_is_blocked() {
        use std::io::{Read, Write};
        use std::net::TcpListener;
        use std::sync::mpsc;

        let root = std::env::temp_dir().join(format!(
            "reader_concurrent_state_sync_{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&root).unwrap();
        let core = Arc::new(AppCore::open(root.join("data"), root.join("cache"), None).unwrap());

        let up_txt = root.join("upload.txt");
        let other_txt = root.join("other.txt");
        std::fs::write(&up_txt, b"book to upload").unwrap();
        std::fs::write(&other_txt, b"other book content").unwrap();
        let bk_upload = core.import_book(&up_txt, "upload.txt").unwrap();
        let bk_other = core.import_book(&other_txt, "other.txt").unwrap();

        let (upload_started_tx, upload_started_rx) = mpsc::channel::<()>();
        let (release_upload_tx, release_upload_rx) = mpsc::channel::<()>();
        let release_upload_rx = Arc::new(std::sync::Mutex::new(release_upload_rx));
        let upload_started_tx = Arc::new(std::sync::Mutex::new(Some(upload_started_tx)));

        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let files = Arc::new(std::sync::Mutex::new(std::collections::BTreeMap::<
            String,
            Vec<u8>,
        >::new()));
        let upload_target_suffix = format!("/{}.txt", bk_upload.book_id);

        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let files = Arc::clone(&files);
                let release_rx = Arc::clone(&release_upload_rx);
                let started_tx = Arc::clone(&upload_started_tx);
                let upload_suffix = upload_target_suffix.clone();
                std::thread::spawn(move || {
                    let mut buf = Vec::new();
                    let mut tmp = [0u8; 4096];
                    let header_end;
                    loop {
                        let n = stream.read(&mut tmp).unwrap_or(0);
                        if n == 0 {
                            return;
                        }
                        buf.extend_from_slice(&tmp[..n]);
                        if let Some(p) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
                            header_end = p + 4;
                            break;
                        }
                    }
                    let head = String::from_utf8_lossy(&buf[..header_end]).to_string();
                    let mut parts = head.lines().next().unwrap_or("").split(' ');
                    let method = parts.next().unwrap_or("").to_string();
                    let raw_target = parts.next().unwrap_or("");
                    let (raw_path, query) = raw_target.split_once('?').unwrap_or((raw_target, ""));
                    let path = raw_path
                        .strip_prefix("/reader")
                        .unwrap_or(raw_path)
                        .trim_end_matches('/')
                        .to_string();
                    let len: usize = head
                        .lines()
                        .find_map(|l| {
                            l.to_lowercase()
                                .strip_prefix("content-length:")
                                .and_then(|v| v.trim().parse().ok())
                        })
                        .unwrap_or(0);
                    while buf.len() < header_end + len {
                        let n = stream.read(&mut tmp).unwrap_or(0);
                        if n == 0 {
                            break;
                        }
                        buf.extend_from_slice(&tmp[..n]);
                    }
                    let body = buf[header_end..(header_end + len).min(buf.len())].to_vec();

                    if method == "PUT" && path.ends_with(&upload_suffix) {
                        if let Some(tx) = started_tx.lock().unwrap().take() {
                            let _ = tx.send(());
                        }
                        let _ = release_rx.lock().unwrap().recv();
                    }

                    let (status, resp) = match method.as_str() {
                        "PUT" => {
                            files.lock().unwrap().insert(path, body);
                            ("200 OK", Vec::new())
                        }
                        "GET" if path.is_empty() || query.contains("list-type=2") => (
                            "200 OK",
                            b"<?xml version=\"1.0\"?><ListBucketResult xmlns=\"http://s3.amazonaws.com/doc/2006-03-01/\"><IsTruncated>false</IsTruncated></ListBucketResult>".to_vec(),
                        ),
                        "GET" => match files.lock().unwrap().get(&path) {
                            Some(b) => ("200 OK", b.clone()),
                            None => ("404 Not Found", Vec::new()),
                        },
                        _ => ("200 OK", Vec::new()),
                    };
                    let reply = format!(
                        "HTTP/1.1 {status}\r\nETag: \"1\"\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                        resp.len()
                    );
                    let _ = stream.write_all(reply.as_bytes());
                    let _ = stream.write_all(&resp);
                });
            }
        });

        let cfg = SyncConfig {
            enabled: true,
            s3_endpoint: format!("http://127.0.0.1:{port}"),
            s3_bucket: "reader".into(),
            s3_access_key: "ak".into(),
            s3_secret_key: "sk".into(),
            root_path: "/sync".into(),
            sync_progress: true,
            sync_bookmarks: true,
            sync_notes: true,
            sync_shelf: true,
            sync_books: true,
            conflict_policy: reader_model::ConflictPolicy::Silent,
            ..SyncConfig::default()
        };

        let core_sync = Arc::clone(&core);
        let cfg_sync = cfg.clone();
        let sync_thread = std::thread::spawn(move || core_sync.sync_cloud(cfg_sync));

        upload_started_rx
            .recv_timeout(std::time::Duration::from_secs(5))
            .expect("upload did not start in time");

        // While `sync_cloud` is blocked uploading `bk_upload`, updating and syncing `bk_other`'s
        // state must complete promptly without waiting on `library_sync_mutex`.
        core.save_progress(&bk_other.book_id, 0, "char:42".to_string(), 0.5, 5, 10)
            .unwrap();
        let (done_tx, done_rx) = mpsc::channel();
        let core_state = Arc::clone(&core);
        let cfg_state = cfg.clone();
        let other_id = bk_other.book_id.clone();
        std::thread::spawn(move || {
            let res = core_state.sync_cloud_book_state(cfg_state, &other_id);
            let _ = done_tx.send(res);
        });

        let state_res = done_rx
            .recv_timeout(std::time::Duration::from_secs(2))
            .expect("sync_cloud_book_state blocked on library upload!")
            .unwrap();
        assert_eq!(state_res.result.states_uploaded, 1);

        // Now release the blocked upload and verify full sync succeeds too.
        release_upload_tx.send(()).unwrap();
        let full_res = sync_thread.join().unwrap().unwrap();
        assert_eq!(full_res.result.files_uploaded, 2);

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn spawn_background_fts_index_populates_active_epub_and_skips_deleted() {
        use zip::write::SimpleFileOptions;
        use zip::{CompressionMethod, ZipWriter};

        let root = std::env::temp_dir().join(format!(
            "reader_bg_fts_test_{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&root).unwrap();
        let core = AppCore::open(root.join("data"), root.join("cache"), None).unwrap();

        let epub_path = root.join("bg_fts.epub");
        {
            let f = std::fs::File::create(&epub_path).unwrap();
            let mut zip = ZipWriter::new(f);
            let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
            let deflated =
                SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
            zip.start_file("mimetype", stored).unwrap();
            zip.write_all(b"application/epub+zip").unwrap();
            zip.start_file("META-INF/container.xml", deflated).unwrap();
            zip.write_all(
                br#"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#,
            ).unwrap();
            zip.start_file("content.opf", deflated).unwrap();
            zip.write_all(
                br#"<?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Async FTS</dc:title></metadata><manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/><item id="c2" href="ch2.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/><itemref idref="c2"/></spine></package>"#,
            ).unwrap();
            zip.start_file("ch1.xhtml", deflated).unwrap();
            zip.write_all(
                b"<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>AlphaAsyncKeyword</p></body></html>",
            ).unwrap();
            zip.start_file("ch2.xhtml", deflated).unwrap();
            zip.write_all(
                b"<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>BetaAsyncKeyword</p></body></html>",
            ).unwrap();
            zip.finish().unwrap();
        }

        let active_book = Book {
            book_id: "bg_epub_active".into(),
            format: BookFormat::Epub,
            title: "Async FTS".into(),
            author: "Tester".into(),
            language: None,
            description: None,
            page_count: Some(2),
            file_size: 100,
            original_filename: "bg_fts.epub".into(),
            local_path: Some(epub_path.to_string_lossy().to_string()),
            cover_path: None,
            cover_sha256: None,
            reading_status: ReadingStatus::Unread,
            group_name: None,
            progress_fraction: 0.0,
            has_file_on_remote: true,
            created_at: 10,
            updated_at: 10,
            meta_updated_at: 10,
            status_updated_at: 0,
            deleted_at: None,
        };
        core.storage.upsert_book(&active_book).unwrap();

        core.spawn_background_fts_index(
            active_book.book_id.clone(),
            epub_path.clone(),
            BookFormat::Epub,
            active_book.page_count,
        );

        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
        loop {
            let sections = core
                .storage
                .list_book_fts_sections(&active_book.book_id)
                .unwrap();
            let indexing_done = !core
                .fts_indexing
                .lock()
                .unwrap()
                .contains(&active_book.book_id);
            if sections.len() == 2 && indexing_done {
                assert!(sections[0].1.contains("AlphaAsyncKeyword"));
                assert!(sections[1].1.contains("BetaAsyncKeyword"));
                break;
            }
            assert!(
                std::time::Instant::now() < deadline,
                "background FTS did not finish in time: {sections:?}"
            );
            std::thread::sleep(std::time::Duration::from_millis(20));
        }

        let mut deleted_book = active_book;
        deleted_book.book_id = "bg_epub_deleted".into();
        deleted_book.deleted_at = Some(100);
        core.storage.upsert_book(&deleted_book).unwrap();

        core.spawn_background_fts_index(
            deleted_book.book_id.clone(),
            epub_path,
            BookFormat::Epub,
            deleted_book.page_count,
        );

        let deadline_del = std::time::Instant::now() + std::time::Duration::from_secs(3);
        loop {
            let indexing_done = !core
                .fts_indexing
                .lock()
                .unwrap()
                .contains(&deleted_book.book_id);
            if indexing_done {
                assert!(core
                    .storage
                    .list_book_fts_sections(&deleted_book.book_id)
                    .unwrap()
                    .is_empty());
                break;
            }
            assert!(std::time::Instant::now() < deadline_del);
            std::thread::sleep(std::time::Duration::from_millis(20));
        }

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn per_book_chinese_conversion_and_pdf_crop_persist_and_overlay_settings() {
        let root = test_root("book_prefs_sync");
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        let core = AppCore::open(root.join("data"), root.join("cache"), None).unwrap();

        let txt_src = root.join("sample.txt");
        std::fs::write(&txt_src, "第一章\n我们在图书馆读书。\n").unwrap();
        let book = core.import_book(&txt_src, "sample.txt").unwrap();

        // Synced Chinese conversion overlays global defaults without creating a layout override.
        assert_eq!(
            core.get_book_chinese_conversion(&book.book_id).unwrap(),
            None
        );
        core.set_book_chinese_conversion(&book.book_id, ChineseConversionMode::S2T)
            .unwrap();
        assert!(!core.has_book_view_settings(&book.book_id).unwrap());
        assert_eq!(
            core.get_book_chinese_conversion(&book.book_id).unwrap(),
            Some(ChineseConversionMode::S2T)
        );
        let eff = core
            .get_effective_view_settings(DeviceFormFactor::Phone, Some(&book.book_id))
            .unwrap();
        assert_eq!(eff.chinese_conversion, ChineseConversionMode::S2T);

        // Clearing device-local book view settings preserves synced Chinese conversion.
        core.save_view_settings(
            &format!("book:{}", book.book_id),
            &ViewSettings::default_for_phone(),
        )
        .unwrap();
        core.clear_book_view_settings(&book.book_id).unwrap();
        assert_eq!(
            core.get_effective_view_settings(DeviceFormFactor::Phone, Some(&book.book_id))
                .unwrap()
                .chinese_conversion,
            ChineseConversionMode::S2T
        );

        // PDF crop migration & overwrite round-trip cleanly.
        assert_eq!(core.get_book_pdf_crop(&book.book_id, false).unwrap(), None);
        let migrated = PdfCropInsets {
            top: 0.1,
            bottom: 0.05,
            left: 0.02,
            right: 0.03,
        };
        core.migrate_book_pdf_crop(&book.book_id, false, migrated)
            .unwrap();
        assert_eq!(
            core.get_book_pdf_crop(&book.book_id, false).unwrap(),
            Some(migrated)
        );
        let updated = PdfCropInsets {
            top: 0.9,
            bottom: 0.4,
            left: 0.1,
            right: 0.1,
        };
        core.set_book_pdf_crop(&book.book_id, false, updated)
            .unwrap();
        assert_eq!(
            core.get_book_pdf_crop(&book.book_id, false).unwrap(),
            Some(updated.clamped())
        );

        // Soft-deleted or missing books safely no-op.
        core.set_book_chinese_conversion("missing-id", ChineseConversionMode::T2S)
            .unwrap();
        core.set_book_pdf_crop("missing-id", true, migrated)
            .unwrap();

        let _ = std::fs::remove_dir_all(&root);
    }
}

#[cfg(test)]
mod vocab_tests {
    use super::*;
    use reader_model::{Book, BookFormat, ReadingStatus};
    use std::path::PathBuf;

    fn test_root(tag: &str) -> PathBuf {
        std::env::temp_dir().join(format!("reader-core-vocab-{}-{tag}", std::process::id()))
    }

    fn sample_book(id: &str) -> Book {
        Book {
            book_id: id.to_string(),
            format: BookFormat::Epub,
            title: format!("Title {id}"),
            author: "Author".to_string(),
            language: None,
            description: None,
            page_count: None,
            file_size: 1,
            original_filename: "b.epub".to_string(),
            local_path: None,
            cover_path: None,
            cover_sha256: None,
            reading_status: ReadingStatus::Unread,
            group_name: None,
            progress_fraction: 0.0,
            has_file_on_remote: false,
            created_at: 1,
            updated_at: 1,
            meta_updated_at: 1,
            status_updated_at: 1,
            deleted_at: None,
        }
    }

    /// Writes a temporary dictionary and returns its path.
    fn write_dict(root: &Path) -> PathBuf {
        let path = root.join("dict.sqlite");
        if path.exists() {
            return path;
        }
        let dict = reader_dict::Dictionary::open_in_memory().unwrap();
        for (word, translation, rank) in [
            ("run", "v. 跑", 10),
            ("rose", "n. 玫瑰", 20),
            ("rise", "v. 上升", 30),
        ] {
            dict.insert_raw(word, None, translation, None, rank)
                .unwrap();
        }
        for (form, lemma) in [("running", "run"), ("ran", "run"), ("rose", "rise")] {
            dict.insert_form(form, lemma).unwrap();
        }
        // Persist the in-memory database to disk for the real open path.
        let snapshot = root.join("dict-src.sqlite");
        dict.backup_to(&snapshot).unwrap();
        std::fs::rename(&snapshot, &path).unwrap();
        path
    }

    fn core_with_dict(root: &Path) -> AppCore {
        let _ = std::fs::remove_dir_all(root);
        std::fs::create_dir_all(root).unwrap();
        let dict_path = write_dict(root);
        AppCore::open_with_dict(root.join("data"), root.join("cache"), None, Some(dict_path))
            .unwrap()
    }

    #[test]
    fn without_a_dictionary_nothing_is_collectible() {
        let root = test_root("nodict");
        let _ = std::fs::remove_dir_all(&root);
        let core = AppCore::open(root.join("data"), root.join("cache"), None).unwrap();
        assert!(!core.vocab_is_available());
        assert!(core.vocab_inspect("b1", 0, "range:1:4", "run").is_none());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn collect_mark_and_store_the_sentence_end_to_end() {
        let root = test_root("e2e");
        let core = core_with_dict(&root);
        core.storage.upsert_book(&sample_book("b1")).unwrap();
        assert!(core.vocab_is_available());

        let info = core
            .vocab_inspect("b1", 0, "range:10:17", "running")
            .unwrap();
        assert_eq!(info.lemma, "run");
        assert!(info.can_collect());

        let context = "He was running fast. Next sentence.";
        let start = context.find("running").unwrap() as u32;
        let entry = core
            .vocab_add_entry(
                "b1",
                0,
                "range:10:17",
                "running",
                Some(context),
                Some(start),
                Some(start + 7),
            )
            .unwrap();
        assert_eq!(entry.lemma, "run");
        assert_eq!(entry.sentence, "He was running fast.");

        // Markers cover every inflection of the lemma.
        let lexicon = core.vocab_mark_lexicon().unwrap();
        assert_eq!(lexicon.len(), 1);
        assert_eq!(lexicon[0].lemma, "run");
        assert_eq!(lexicon[0].depth, 1);
        assert!(lexicon[0].forms.contains(&"ran".to_string()));
    }

    #[test]
    fn duplicate_is_rejected_while_multiple_contexts_succeed() {
        let root = test_root("limits");
        let core = core_with_dict(&root);
        for id in ["b1", "b2", "b3", "b4"] {
            core.storage.upsert_book(&sample_book(id)).unwrap();
        }

        core.vocab_add_entry("b1", 0, "range:1:4", "run", None, None, None)
            .unwrap();
        let dup = core
            .vocab_add_entry("b1", 0, "range:1:4", "run", None, None, None)
            .unwrap_err();
        assert!(dup.to_string().contains("vocabDuplicate"));

        core.vocab_add_entry("b2", 0, "range:1:4", "run", None, None, None)
            .unwrap();
        core.vocab_add_entry("b3", 0, "range:1:4", "run", None, None, None)
            .unwrap();
        core.vocab_add_entry("b4", 0, "range:1:4", "run", None, None, None)
            .unwrap();

        let info = core.vocab_inspect("b4", 0, "range:9:12", "run").unwrap();
        assert!(info.can_collect());
    }

    #[test]
    fn removing_a_source_lowers_the_marker_depth_and_bumps_the_version() {
        let root = test_root("depth");
        let core = core_with_dict(&root);
        for id in ["b1", "b2"] {
            core.storage.upsert_book(&sample_book(id)).unwrap();
        }

        let v0 = core.vocab_lexicon_version();
        let e1 = core
            .vocab_add_entry("b1", 0, "range:1:4", "run", None, None, None)
            .unwrap();
        core.vocab_add_entry("b2", 0, "range:1:4", "run", None, None, None)
            .unwrap();
        assert!(core.vocab_lexicon_version() > v0);

        assert_eq!(core.vocab_mark_lexicon().unwrap()[0].depth, 2);

        core.vocab_remove_entry(&e1.entry_id).unwrap();
        assert_eq!(core.vocab_mark_lexicon().unwrap()[0].depth, 1);

        // Removing the last source drops the lemma from the lexicon entirely.
        let remaining = core.vocab_entries("run").unwrap();
        core.vocab_remove_entry(&remaining[0].entry_id).unwrap();
        assert!(core.vocab_mark_lexicon().unwrap().is_empty());
    }

    #[test]
    fn mastered_words_hide_from_lexicon_but_stay_in_vocab_list() {
        let root = test_root("mastered");
        let core = core_with_dict(&root);
        for id in ["b1", "b2"] {
            core.storage.upsert_book(&sample_book(id)).unwrap();
        }
        core.vocab_add_entry("b1", 0, "range:1:4", "run", None, None, None)
            .unwrap();
        assert!(core.vocab_set_mastered("run", true).unwrap());
        assert!(core.vocab_is_mastered("run").unwrap());
        assert!(core.vocab_mark_lexicon().unwrap().is_empty());

        let listed = core.vocab_list().unwrap();
        assert_eq!(listed.len(), 1);
        assert!(listed[0].mastered_at.is_some());

        // Re-collecting a mastered word brings it back into active study.
        core.vocab_add_entry("b2", 0, "range:1:4", "run", None, None, None)
            .unwrap();
        assert!(!core.vocab_is_mastered("run").unwrap());
        assert_eq!(core.vocab_mark_lexicon().unwrap().len(), 1);
    }

    #[test]
    fn senses_are_looked_up_offline_as_whole_pages() {
        let root = test_root("lookup");
        let core = core_with_dict(&root);
        let entry = core.vocab_lookup("run").unwrap();
        assert_eq!(entry.senses[0].pos, "v.");
        assert!(core.vocab_lookup("nonexistent").is_none());
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[cfg(test)]
mod vocab_locator_tests {
    use super::parse_pdf_char_range;

    #[test]
    fn parses_plain_char_ranges() {
        assert_eq!(parse_pdf_char_range("range:10:17"), Some((10, 17)));
        assert_eq!(parse_pdf_char_range("char:5"), None);
        assert_eq!(parse_pdf_char_range(""), None);
    }

    #[test]
    fn parses_pdf_page_prefixed_ranges_ignoring_the_page() {
        // The page is supplied separately (it is the PDF section index).
        assert_eq!(parse_pdf_char_range("pdf:3:10:17"), Some((10, 17)));
    }

    #[test]
    fn maps_pdf_char_indices_to_byte_offsets() {
        use super::pdf_char_index_to_byte;

        // ASCII: indices and byte offsets coincide.
        let ascii = "abc def";
        assert_eq!(pdf_char_index_to_byte(ascii, 0), Some(0));
        assert_eq!(pdf_char_index_to_byte(ascii, 4), Some(4));
        assert_eq!(pdf_char_index_to_byte(ascii, 7), Some(7));

        // Multi-byte characters shift the byte offsets.
        let cjk = "页 run";
        let run_index = cjk.chars().position(|c| c == 'r').unwrap();
        assert_eq!(
            pdf_char_index_to_byte(cjk, run_index),
            Some(cjk.find('r').unwrap())
        );
        assert_eq!(
            pdf_char_index_to_byte(cjk, cjk.chars().count()),
            Some(cjk.len())
        );

        // Out of range reports None instead of a wrong slice.
        assert_eq!(pdf_char_index_to_byte(ascii, 99), None);
    }
}

#[cfg(test)]
mod vocab_book_tests {
    use super::*;
    use reader_model::{Book, BookFormat, ReadingStatus};

    fn sample_book(id: &str, title: &str) -> Book {
        Book {
            book_id: id.to_string(),
            format: BookFormat::Epub,
            title: title.to_string(),
            author: "A".to_string(),
            language: None,
            description: None,
            page_count: None,
            file_size: 1,
            original_filename: "b.epub".to_string(),
            local_path: None,
            cover_path: None,
            cover_sha256: None,
            reading_status: ReadingStatus::Unread,
            group_name: None,
            progress_fraction: 0.0,
            has_file_on_remote: false,
            created_at: 1,
            updated_at: 1,
            meta_updated_at: 1,
            status_updated_at: 1,
            deleted_at: None,
        }
    }

    fn core_with_dict(tag: &str) -> (AppCore, std::path::PathBuf) {
        let root = std::env::temp_dir().join(format!(
            "reader-core-vocabbook-{}-{tag}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();

        let dict_path = root.join("dict.sqlite");
        let dict = reader_dict::Dictionary::open_in_memory().unwrap();
        dict.insert_raw("run", None, "v. 跑", None, 10).unwrap();
        dict.insert_raw("be", None, "v. 是", None, 5).unwrap();
        dict.insert_form("running", "run").unwrap();
        dict.insert_form("was", "be").unwrap();
        dict.insert_form("been", "be").unwrap();
        dict.insert_form("is", "be").unwrap();
        dict.backup_to(&dict_path).unwrap();

        let core =
            AppCore::open_with_dict(root.join("data"), root.join("cache"), None, Some(dict_path))
                .unwrap();
        (core, root)
    }

    #[test]
    fn entries_report_their_book_title_and_availability() {
        let (core, root) = core_with_dict("title");
        core.storage
            .upsert_book(&sample_book("b1", "Trade Wars"))
            .unwrap();
        core.vocab_add_entry("b1", 0, "range:1:4", "run", None, None, None)
            .unwrap();

        let entries = core.vocab_entries_with_books("run").unwrap();
        assert_eq!(entries.len(), 1);
        // The title must be filled in, or the card shows "book removed" for a
        // book that clearly still exists.
        assert_eq!(entries[0].book_title, "Trade Wars");
        assert!(entries[0].book_available);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn a_deleted_book_reports_unavailable_but_keeps_its_title() {
        let (core, root) = core_with_dict("deleted");
        core.storage
            .upsert_book(&sample_book("b1", "Old Title"))
            .unwrap();
        core.vocab_add_entry("b1", 0, "range:1:4", "run", None, None, None)
            .unwrap();

        let mut deleted = sample_book("b1", "Old Title");
        deleted.deleted_at = Some(9);
        core.storage.upsert_book(&deleted).unwrap();

        let entries = core.vocab_entries_with_books("run").unwrap();
        assert_eq!(entries[0].book_title, "Old Title");
        assert!(!entries[0].book_available, "jumping must be disabled");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn web_sources_report_the_page_title_as_their_section() {
        let (core, root) = core_with_dict("websource");
        core.storage
            .upsert_book(&reader_model::web_site_book("web:medium.com", 10))
            .unwrap();
        let context = "It was ubiquitous in the codebase.";
        core.vocab_add_entry(
            "web:medium.com",
            0,
            "web|https://medium.com/@u/post|p3f2a1b8|How I Learned Rust",
            "running",
            Some(context),
            Some(7),
            Some(17),
        )
        .unwrap();

        let entries = core.vocab_entries_with_books("run").unwrap();
        assert_eq!(entries.len(), 1);
        // The domain is the book, the page title is the "section" slot.
        assert_eq!(entries[0].book_title, "medium.com");
        assert_eq!(entries[0].section_title, "How I Learned Rust");
        assert!(entries[0].book_available);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn web_source_without_a_title_falls_back_to_the_url_path() {
        let (core, root) = core_with_dict("websourcepath");
        core.storage
            .upsert_book(&reader_model::web_site_book("web:example.org", 10))
            .unwrap();
        core.vocab_add_entry(
            "web:example.org",
            0,
            "web|https://example.org/docs/setup||",
            "run",
            None,
            None,
            None,
        )
        .unwrap();

        let entries = core.vocab_entries_with_books("run").unwrap();
        assert_eq!(entries[0].book_title, "example.org");
        assert_eq!(entries[0].section_title, "docs/setup");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn ensure_web_site_books_is_idempotent_when_rows_already_exist() {
        let (core, root) = core_with_dict("websitefix");
        core.storage
            .upsert_book(&reader_model::web_site_book("web:repair.io", 10))
            .unwrap();
        core.vocab_add_entry(
            "web:repair.io",
            0,
            "web|https://repair.io/a|p1|T",
            "run",
            None,
            None,
            None,
        )
        .unwrap();

        // Every referenced site already has a row, so nothing is created.
        assert_eq!(core.ensure_web_site_books(20).unwrap(), 0);
        let row = core.storage.get_book("web:repair.io").unwrap().unwrap();
        assert_eq!(row.title, "repair.io");
        assert_eq!(
            row.group_name.as_deref(),
            Some(reader_model::WEB_SITE_GROUP)
        );
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn removing_an_entry_drops_it_from_the_list() {
        let (core, root) = core_with_dict("remove");
        core.storage.upsert_book(&sample_book("b1", "B")).unwrap();
        let entry = core
            .vocab_add_entry("b1", 0, "range:1:4", "run", None, None, None)
            .unwrap();

        assert_eq!(core.vocab_entries_with_books("run").unwrap().len(), 1);
        assert!(core.vocab_remove_entry(&entry.entry_id).unwrap());
        assert!(core.vocab_entries_with_books("run").unwrap().is_empty());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn every_inflection_of_a_lemma_is_marked() {
        // `was` / `been` / `is` all fold to `be`; the lexicon must carry all of
        // them or some occurrences stay unmarked.
        let (core, root) = core_with_dict("forms");
        core.storage.upsert_book(&sample_book("b1", "B")).unwrap();
        core.vocab_add_entry("b1", 0, "range:1:4", "was", None, None, None)
            .unwrap();

        let lexicon = core.vocab_mark_lexicon().unwrap();
        assert_eq!(lexicon.len(), 1);
        assert_eq!(lexicon[0].lemma, "be");
        for form in ["be", "was", "been", "is"] {
            assert!(
                lexicon[0].forms.contains(&form.to_string()),
                "missing form {form} in {:?}",
                lexicon[0].forms
            );
        }
        let _ = std::fs::remove_dir_all(&root);
    }
}
