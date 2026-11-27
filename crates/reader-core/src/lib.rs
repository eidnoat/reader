use reader_formats::detect_format;
use reader_formats::epub::{extract_epub_spine_plain_text, inspect_epub, read_epub_resource};
use reader_formats::pdf::{
    extract_pdf_page_text, inspect_pdf, is_valid_pdf_header, render_pdf_page,
    set_pdfium_search_dir, PdfPageTextData, PdfRenderedPage,
};
use reader_formats::txt::{index_txt_file, read_txt_chapter_plain, render_txt_chapter_xhtml};
use reader_model::{
    compute_file_book_id, compute_file_sha256, Book, BookFormat, DeviceFormFactor, ReaderError,
    ReaderResult, ReadingStatus, SearchHit, TocItem, TxtChapterSpan, ViewSettings,
};
use reader_storage::Storage;
pub use reader_storage::{LibraryQuery, LibrarySort};
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Once};

static CRYPTO_INIT: Once = Once::new();
const MAX_TXT_FTS_CHAPTERS: usize = 500;
const MAX_EPUB_FTS_SPINES: usize = 300;
const MAX_PDF_FTS_PAGES: u32 = 100;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct CoreHealth {
    pub version: String,
    pub schema_version: u32,
    pub active_books: u32,
    pub data_dir: String,
    pub cache_dir: String,
}

pub struct AppCore {
    data_dir: PathBuf,
    cache_dir: PathBuf,
    storage: Arc<Storage>,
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

impl AppCore {
    pub fn open(
        data_dir: impl AsRef<Path>,
        cache_dir: impl AsRef<Path>,
        native_lib_dir: Option<PathBuf>,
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

        Ok(Self {
            data_dir,
            cache_dir,
            storage,
        })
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
        let mut fts_sections: Vec<(u32, String)> = Vec::new();

        match format {
            BookFormat::Txt => {
                let indexed = index_txt_file(&dest_path, original_filename, None)?;
                title = indexed.title;
                author = indexed.author;
                description = indexed.description;
                page_count = Some(indexed.chapters.len() as u32);
                for ch in indexed.chapters.iter().take(MAX_TXT_FTS_CHAPTERS) {
                    if let Ok(plain) = read_txt_chapter_plain(&dest_path, &indexed.encoding, ch) {
                        fts_sections.push((ch.chapter_index, plain));
                    }
                }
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
                for spine in meta.spine.iter().take(MAX_EPUB_FTS_SPINES) {
                    if let Ok(plain) = extract_epub_spine_plain_text(&dest_path, spine.index) {
                        fts_sections.push((spine.index, plain));
                    }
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
                    page_count = Some(pdf_meta.page_count);
                    if let Some(ref jpeg) = pdf_meta.cover_jpeg {
                        let (p, sha) = self.save_cover_jpeg(&book_id, jpeg)?;
                        cover_path = Some(p);
                        cover_sha256 = Some(sha);
                    }
                    for page_idx in 0..pdf_meta.page_count.min(MAX_PDF_FTS_PAGES) {
                        if let Ok(text_data) = extract_pdf_page_text(&dest_path, page_idx) {
                            fts_sections.push((page_idx, text_data.full_text));
                        }
                    }
                }
            }
        }

        let now = now_epoch_ms();
        let existing = self.storage.get_book(&book_id)?;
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
            reading_status: existing
                .as_ref()
                .map(|b| b.reading_status)
                .unwrap_or(ReadingStatus::Unread),
            group_name: existing.as_ref().and_then(|b| b.group_name.clone()),
            progress_fraction: existing
                .as_ref()
                .map(|b| b.progress_fraction)
                .unwrap_or(0.0),
            has_file_on_remote: existing
                .as_ref()
                .map(|b| b.has_file_on_remote)
                .unwrap_or(false),
            created_at: existing.as_ref().map(|b| b.created_at).unwrap_or(now),
            updated_at: now,
            meta_updated_at: now,
            status_updated_at: existing
                .as_ref()
                .map(|b| b.status_updated_at)
                .unwrap_or(now),
            deleted_at: None,
        };
        // Persist parent row in `books` before inserting foreign-keyed `txt_meta` / `txt_chapters`.
        self.storage.upsert_book(&book)?;
        if let Some((encoding, chapters)) = pending_txt {
            self.storage
                .save_txt_index(&book_id, &encoding, None, &chapters)?;
        }
        if !fts_sections.is_empty() || format != BookFormat::Pdf {
            self.storage
                .replace_book_fts_sections(&book_id, &fts_sections)?;
        }
        Ok(book)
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

    pub fn update_book_meta(
        &self,
        book_id: &str,
        title: String,
        author: String,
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
            group_name.as_deref(),
            status,
            now_epoch_ms(),
        )
    }

    pub fn delete_book(&self, book_id: &str, delete_local_file: bool) -> ReaderResult<()> {
        if delete_local_file {
            if let Some(book) = self.storage.get_book(book_id)? {
                if let Some(local) = book.local_path {
                    let _ = std::fs::remove_file(local);
                }
            }
            self.storage.clear_book_fts(book_id)?;
        }
        self.storage.soft_delete_book(book_id, now_epoch_ms())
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
            BookFormat::Epub => Ok(inspect_epub(&path, &book.original_filename)?.toc),
            BookFormat::Pdf => Ok(inspect_pdf(&path)?.toc),
        }
    }

    pub fn get_txt_chapter_xhtml(&self, book_id: &str, chapter_index: u32) -> ReaderResult<String> {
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
        let chapters: Vec<TxtChapterSpan> = self.storage.list_txt_chapters(book_id)?;
        let span = chapters
            .into_iter()
            .find(|c| c.chapter_index == chapter_index)
            .ok_or_else(|| {
                ReaderError::NotFound(format!("TXT chapter {chapter_index} not found"))
            })?;
        let plain = read_txt_chapter_plain(&path, &encoding, &span)?;
        Ok(render_txt_chapter_xhtml(&span.title, &plain))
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

        let mut fts_sections = Vec::new();
        for ch in indexed.chapters.iter().take(MAX_TXT_FTS_CHAPTERS) {
            if let Ok(plain) = read_txt_chapter_plain(&path, &indexed.encoding, ch) {
                fts_sections.push((ch.chapter_index, plain));
            }
        }
        self.storage
            .replace_book_fts_sections(book_id, &fts_sections)?;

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
        let meta = inspect_epub(&path, &book.original_filename)?;
        Ok(meta.spine.into_iter().map(|s| s.href).collect())
    }

    pub fn read_epub_resource(&self, book_id: &str, href: &str) -> ReaderResult<(Vec<u8>, String)> {
        let (book, path) = self.require_local_book(book_id)?;
        if book.format != BookFormat::Epub {
            return Err(ReaderError::InvalidFormat(
                "book is not EPUB format".to_string(),
            ));
        }
        read_epub_resource(&path, href)
    }

    pub fn render_pdf_page(
        &self,
        book_id: &str,
        page_index: u32,
        target_width_px: u32,
    ) -> ReaderResult<PdfRenderedPage> {
        let (book, path) = self.require_local_book(book_id)?;
        if book.format != BookFormat::Pdf {
            return Err(ReaderError::InvalidFormat(
                "book is not PDF format".to_string(),
            ));
        }
        render_pdf_page(&path, page_index, target_width_px)
    }

    pub fn extract_pdf_page_text(
        &self,
        book_id: &str,
        page_index: u32,
    ) -> ReaderResult<PdfPageTextData> {
        let (book, path) = self.require_local_book(book_id)?;
        if book.format != BookFormat::Pdf {
            return Err(ReaderError::InvalidFormat(
                "book is not PDF format".to_string(),
            ));
        }
        extract_pdf_page_text(&path, page_index)
    }

    pub fn search_book(&self, book_id: &str, query: &str) -> ReaderResult<Vec<SearchHit>> {
        self.storage.search_book_fts(book_id, query)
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
    fn app_core_bootstraps_directories_and_db() {
        let root = test_root("bootstrap");
        let _ = std::fs::remove_dir_all(&root);
        let core = AppCore::open(root.join("data"), root.join("cache"), None).unwrap();
        let health = core.health_check().unwrap();
        assert_eq!(health.schema_version, 1);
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

        let updated = core
            .update_book_meta(
                &txt_book.book_id,
                "云端风起（修订）".to_string(),
                "陈墨".to_string(),
                Some("科幻".to_string()),
                ReadingStatus::Reading,
            )
            .unwrap();
        assert_eq!(updated.group_name.as_deref(), Some("科幻"));
        assert_eq!(core.list_groups().unwrap(), vec!["科幻".to_string()]);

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

        core.delete_book(&txt_book.book_id, true).unwrap();
        assert!(core.get_book(&txt_book.book_id).unwrap().is_none());
        assert!(!Path::new(txt_book.local_path.as_ref().unwrap()).exists());

        let _ = std::fs::remove_dir_all(&root);
    }
}
