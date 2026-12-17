use reader_core::{
    AppCore, CorePdfNormalizedRect, CorePdfTextSelection, LibraryQuery, LibrarySort, TranslateError,
};
use reader_model::{
    AssetKind, Book, BookFormat, BookNote, BookProgress, ChineseConversionMode, CustomAsset,
    DeviceFormFactor, HighlightStyle, NoteType, PdfCropInsets, ReaderError, ReaderResult,
    ReadingStatus, TranslationConfig, TranslationHeader, TranslationSecrets, TranslationSyncState,
    ViewSettings, VocabEntry, VocabLexiconItem, VocabWord,
};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use thiserror::Error;

uniffi::setup_scaffolding!();

#[derive(Debug, Error, uniffi::Error)]
pub enum FfiError {
    #[error("{reason}")]
    Message { reason: String },
}

impl FfiError {
    fn msg(err: impl std::fmt::Display) -> Self {
        Self::Message {
            reason: err.to_string(),
        }
    }
}

impl From<ReaderError> for FfiError {
    fn from(err: ReaderError) -> Self {
        Self::msg(err)
    }
}

fn parse_chinese_mode(mode: &str) -> ChineseConversionMode {
    ChineseConversionMode::from_db_str(mode)
}

fn toc_items_to_dtos(items: Vec<reader_model::TocItem>) -> Vec<TocItemDto> {
    items
        .into_iter()
        .map(|t| TocItemDto {
            index: t.index,
            title: t.title,
            href: t.href,
            level: t.level,
            page: t.page,
        })
        .collect()
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct CoreHealthDto {
    pub version: String,
    pub schema_version: u32,
    pub active_books: u32,
    pub data_dir: String,
    pub cache_dir: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct BookSummaryDto {
    pub book_id: String,
    pub title: String,
    pub author: String,
    pub format: String,
    pub description: Option<String>,
    pub page_count: Option<u32>,
    pub file_size: u64,
    pub reading_status: String,
    pub group_name: Option<String>,
    pub progress_fraction: f64,
    pub cover_path: Option<String>,
    pub has_local_file: bool,
    pub has_file_on_remote: bool,
    pub created_at: i64,
    pub updated_at: i64,
}

impl From<Book> for BookSummaryDto {
    fn from(b: Book) -> Self {
        Self {
            book_id: b.book_id,
            title: b.title,
            author: b.author,
            format: b.format.as_str().to_string(),
            description: b.description,
            page_count: b.page_count,
            file_size: b.file_size,
            reading_status: b.reading_status.as_str().to_string(),
            group_name: b.group_name,
            progress_fraction: b.progress_fraction,
            cover_path: b.cover_path,
            has_local_file: b
                .local_path
                .as_deref()
                .is_some_and(|p| std::path::Path::new(p).exists()),
            has_file_on_remote: b.has_file_on_remote,
            created_at: b.created_at,
            updated_at: b.updated_at,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct BookExportInfoDto {
    pub local_path: String,
    pub suggested_filename: String,
    pub mime_type: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct LibraryFilterDto {
    pub search: Option<String>,
    pub format: Option<String>,
    pub status: Option<String>,
    pub group_name: Option<String>,
    /// When true, restricts results to books that do not belong to any shelf.
    pub ungrouped_only: bool,
    pub sort: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct TocItemDto {
    pub index: u32,
    pub title: String,
    pub href: String,
    pub level: u8,
    pub page: Option<u32>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct SearchHitDto {
    pub section_index: u32,
    pub snippet: String,
    pub match_offset: u32,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct ResourceBytesDto {
    pub bytes: Vec<u8>,
    pub mime_type: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct PdfPageBitmapDto {
    pub width: u32,
    pub height: u32,
    pub rgba_bytes: Vec<u8>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct PdfTextSegmentDto {
    pub text: String,
    pub left: f32,
    pub top: f32,
    pub right: f32,
    pub bottom: f32,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct PdfPageTextDto {
    pub full_text: String,
    pub segments: Vec<PdfTextSegmentDto>,
}

impl From<CorePdfNormalizedRect> for PdfNormalizedRectDto {
    fn from(r: CorePdfNormalizedRect) -> Self {
        Self {
            left: r.left,
            top: r.top,
            right: r.right,
            bottom: r.bottom,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct PdfTextSelectionDto {
    pub start_char: u32,
    pub end_char: u32,
    pub text: String,
    pub rects: Vec<PdfNormalizedRectDto>,
}

impl From<CorePdfTextSelection> for PdfTextSelectionDto {
    fn from(s: CorePdfTextSelection) -> Self {
        Self {
            start_char: s.start_char,
            end_char: s.end_char,
            text: s.text,
            rects: s.rects.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct PdfCharRangeDto {
    pub start_char: u32,
    pub end_char: u32,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct PdfHighlightRangeRectsDto {
    pub start_char: u32,
    pub end_char: u32,
    pub rects: Vec<PdfNormalizedRectDto>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct BookProgressDto {
    pub book_id: String,
    pub section_index: u32,
    pub locator: String,
    pub fraction: f64,
    pub page_current: u32,
    pub page_total: u32,
    pub updated_at: i64,
}

impl From<BookProgress> for BookProgressDto {
    fn from(p: BookProgress) -> Self {
        Self {
            book_id: p.book_id,
            section_index: p.section_index,
            locator: p.locator,
            fraction: p.fraction,
            page_current: p.page_current,
            page_total: p.page_total,
            updated_at: p.updated_at,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct BookNoteDto {
    pub note_id: String,
    pub book_id: String,
    pub note_type: String,
    pub section_index: u32,
    pub locator: String,
    pub quote_text: Option<String>,
    pub note_text: Option<String>,
    pub color: String,
    pub style: String,
    pub created_at: i64,
    pub updated_at: i64,
}

impl From<BookNote> for BookNoteDto {
    fn from(n: BookNote) -> Self {
        Self {
            note_id: n.note_id,
            book_id: n.book_id,
            note_type: n.note_type.as_str().to_string(),
            section_index: n.section_index,
            locator: n.locator,
            quote_text: n.quote_text,
            note_text: n.note_text,
            color: n.color,
            style: n.style.as_str().to_string(),
            created_at: n.created_at,
            updated_at: n.updated_at,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct VocabCollectibleDto {
    pub lemma: String,
    pub word_form: String,
    pub already_collected: bool,
    pub limit_reached: bool,
    /// True when the UI should show the collect action.
    pub can_collect: bool,
}

impl From<reader_vocab::CollectibleInfo> for VocabCollectibleDto {
    fn from(info: reader_vocab::CollectibleInfo) -> Self {
        Self {
            can_collect: info.can_collect(),
            lemma: info.lemma,
            word_form: info.word_form,
            already_collected: info.already_collected,
            limit_reached: info.limit_reached,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct VocabEntryDto {
    pub entry_id: String,
    pub lemma: String,
    pub word_form: String,
    pub book_id: String,
    /// Book title resolved at read time; empty when the book row is gone.
    pub book_title: String,
    /// Chapter (or page) the sentence came from, for labelling the source.
    pub section_title: String,
    /// False when the source book was deleted, so jumping must be disabled.
    pub book_available: bool,
    pub section_index: u32,
    pub locator: String,
    pub sentence: String,
    pub created_at: i64,
}

impl From<VocabEntry> for VocabEntryDto {
    fn from(e: VocabEntry) -> Self {
        Self {
            entry_id: e.entry_id,
            lemma: e.lemma,
            word_form: e.word_form,
            book_id: e.book_id,
            book_title: String::new(),
            section_title: String::new(),
            book_available: false,
            section_index: e.section_index,
            locator: e.locator,
            sentence: e.sentence,
            created_at: e.created_at,
        }
    }
}

impl From<reader_core::VocabEntryWithBook> for VocabEntryDto {
    fn from(input: reader_core::VocabEntryWithBook) -> Self {
        let e = input.entry;
        Self {
            entry_id: e.entry_id,
            lemma: e.lemma,
            word_form: e.word_form,
            book_id: e.book_id,
            book_title: input.book_title,
            section_title: input.section_title,
            book_available: input.book_available,
            section_index: e.section_index,
            locator: e.locator,
            sentence: e.sentence,
            created_at: e.created_at,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct VocabWordDto {
    pub lemma: String,
    pub count: u32,
    /// 1..=3, drives the underline darkness.
    pub depth: u8,
    pub last_created_at: i64,
    pub mastered_at: Option<i64>,
}

impl From<VocabWord> for VocabWordDto {
    fn from(w: VocabWord) -> Self {
        Self {
            depth: w.depth(),
            lemma: w.lemma,
            count: w.count,
            last_created_at: w.last_created_at,
            mastered_at: w.mastered_at,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct VocabLexiconDto {
    pub lemma: String,
    pub depth: u8,
    pub forms: Vec<String>,
}

impl From<VocabLexiconItem> for VocabLexiconDto {
    fn from(i: VocabLexiconItem) -> Self {
        Self {
            lemma: i.lemma,
            depth: i.depth,
            forms: i.forms,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct PdfVocabMarkDto {
    pub start_char: u32,
    pub end_char: u32,
    pub lemma: String,
    pub depth: u8,
    /// Normalized rects for drawing and hit-testing.
    pub rects: Vec<PdfNormalizedRectDto>,
}

impl From<reader_core::VocabPdfMark> for PdfVocabMarkDto {
    fn from(m: reader_core::VocabPdfMark) -> Self {
        Self {
            start_char: m.start_char,
            end_char: m.end_char,
            lemma: m.lemma,
            depth: m.depth,
            rects: m.rects.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct PdfNormalizedRectDto {
    pub left: f32,
    pub top: f32,
    pub right: f32,
    pub bottom: f32,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct VocabDictSenseDto {
    pub pos: String,
    pub meanings: Vec<String>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct VocabDictExampleDto {
    pub en: String,
    pub zh: Option<String>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct VocabDictDto {
    pub word: String,
    pub phonetic: Option<String>,
    /// All senses, grouped by part of speech, in dictionary order.
    pub senses: Vec<VocabDictSenseDto>,
    pub examples: Vec<VocabDictExampleDto>,
}

impl From<reader_dict::DictEntry> for VocabDictDto {
    fn from(e: reader_dict::DictEntry) -> Self {
        Self {
            word: e.word,
            phonetic: e.phonetic,
            senses: e
                .senses
                .into_iter()
                .map(|s| VocabDictSenseDto {
                    pos: s.pos,
                    meanings: s.meanings,
                })
                .collect(),
            examples: e
                .examples
                .into_iter()
                .map(|x| VocabDictExampleDto { en: x.en, zh: x.zh })
                .collect(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct PdfCropInsetsDto {
    pub top: f64,
    pub bottom: f64,
    pub left: f64,
    pub right: f64,
}

impl From<PdfCropInsets> for PdfCropInsetsDto {
    fn from(c: PdfCropInsets) -> Self {
        Self {
            top: c.top,
            bottom: c.bottom,
            left: c.left,
            right: c.right,
        }
    }
}

impl From<PdfCropInsetsDto> for PdfCropInsets {
    fn from(c: PdfCropInsetsDto) -> Self {
        Self {
            top: c.top,
            bottom: c.bottom,
            left: c.left,
            right: c.right,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct CustomAssetDto {
    pub asset_id: String,
    pub kind: String,
    pub name: String,
    pub family: Option<String>,
    pub file_path: String,
    pub created_at: i64,
}

impl From<CustomAsset> for CustomAssetDto {
    fn from(a: CustomAsset) -> Self {
        Self {
            asset_id: a.asset_id,
            kind: a.kind.as_str().to_string(),
            name: a.name,
            family: a.family,
            file_path: a.file_path,
            created_at: a.created_at,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct TxtMetaDto {
    pub encoding: String,
    pub custom_regex: Option<String>,
}

#[derive(uniffi::Object)]
pub struct ReaderEngine {
    core: Arc<AppCore>,
}

impl ReaderEngine {
    async fn blocking<T, F>(&self, f: F) -> Result<T, FfiError>
    where
        T: Send + 'static,
        F: FnOnce(Arc<AppCore>) -> ReaderResult<T> + Send + 'static,
    {
        let core = Arc::clone(&self.core);
        let res = tokio::task::spawn_blocking(move || f(core))
            .await
            .map_err(FfiError::msg)??;
        Ok(res)
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl ReaderEngine {
    #[uniffi::constructor]
    pub fn open(
        data_dir: String,
        cache_dir: String,
        native_lib_dir: Option<String>,
    ) -> Result<Arc<Self>, FfiError> {
        Self::open_with_dict(data_dir, cache_dir, native_lib_dir, None)
    }

    /// Opens the engine and loads the offline dictionary from `dict_path`.
    ///
    /// On Android the asset must be extracted from the APK to a real file
    /// first; passing `None`, a missing file, or a corrupt database simply
    /// disables the vocabulary book instead of failing startup.
    #[uniffi::constructor]
    pub fn open_with_dict(
        data_dir: String,
        cache_dir: String,
        native_lib_dir: Option<String>,
        dict_path: Option<String>,
    ) -> Result<Arc<Self>, FfiError> {
        let native_dir = native_lib_dir
            .filter(|s| !s.trim().is_empty())
            .map(PathBuf::from);
        let dict = dict_path
            .filter(|s| !s.trim().is_empty())
            .map(PathBuf::from);
        let core = AppCore::open_with_dict(data_dir, cache_dir, native_dir, dict)?;
        Ok(Arc::new(Self {
            core: Arc::new(core),
        }))
    }

    pub fn health_check(&self) -> Result<CoreHealthDto, FfiError> {
        let h = self.core.health_check()?;
        Ok(CoreHealthDto {
            version: h.version,
            schema_version: h.schema_version,
            active_books: h.active_books,
            data_dir: h.data_dir,
            cache_dir: h.cache_dir,
        })
    }

    pub async fn import_book(
        &self,
        source_path: String,
        original_filename: String,
    ) -> Result<BookSummaryDto, FfiError> {
        let book = self
            .blocking(move |core| core.import_book(Path::new(&source_path), &original_filename))
            .await?;
        Ok(book.into())
    }

    pub async fn list_books(&self, query: Option<String>) -> Result<Vec<BookSummaryDto>, FfiError> {
        let books = self.blocking(move |core| core.list_books(query)).await?;
        Ok(books.into_iter().map(Into::into).collect())
    }

    pub async fn list_books_filtered(
        &self,
        filter: LibraryFilterDto,
    ) -> Result<Vec<BookSummaryDto>, FfiError> {
        let query = LibraryQuery {
            search: filter.search,
            format: filter.format.as_deref().and_then(BookFormat::from_db_str),
            status: filter.status.as_deref().map(ReadingStatus::from_db_str),
            group_name: filter.group_name,
            ungrouped_only: filter.ungrouped_only,
            sort: match filter.sort.as_str() {
                "created_desc" => LibrarySort::CreatedDesc,
                "title_asc" => LibrarySort::TitleAsc,
                "author_asc" => LibrarySort::AuthorAsc,
                _ => LibrarySort::UpdatedDesc,
            },
            include_deleted: false,
            // Library surfaces never show browser site books.
            include_web_sites: false,
        };
        let books = self
            .blocking(move |core| core.list_books_filtered(&query))
            .await?;
        Ok(books.into_iter().map(Into::into).collect())
    }

    pub async fn get_book(&self, book_id: String) -> Result<Option<BookSummaryDto>, FfiError> {
        let book = self.blocking(move |core| core.get_book(&book_id)).await?;
        Ok(book.map(Into::into))
    }

    pub async fn list_groups(&self) -> Result<Vec<String>, FfiError> {
        self.blocking(|core| core.list_groups()).await
    }

    pub async fn load_shelf_state(&self) -> Result<ShelfStateDto, FfiError> {
        let s = self.blocking(|core| core.load_shelf_state()).await?;
        Ok(s.into())
    }

    pub async fn save_shelf_state(
        &self,
        selected_group: Option<String>,
        sort_mode: Option<String>,
        is_grid_view: Option<bool>,
    ) -> Result<ShelfStateDto, FfiError> {
        let s = self
            .blocking(move |core| core.save_shelf_state(selected_group, sort_mode, is_grid_view))
            .await?;
        Ok(s.into())
    }

    pub async fn update_book_meta(
        &self,
        book_id: String,
        title: String,
        author: String,
        description: Option<String>,
        group_name: Option<String>,
        status: String,
    ) -> Result<BookSummaryDto, FfiError> {
        let reading_status = ReadingStatus::from_db_str(&status);
        let book = self
            .blocking(move |core| {
                core.update_book_meta(
                    &book_id,
                    title,
                    author,
                    description,
                    group_name,
                    reading_status,
                )
            })
            .await?;
        Ok(book.into())
    }

    pub async fn get_book_export_info(
        &self,
        book_id: String,
    ) -> Result<BookExportInfoDto, FfiError> {
        let info = self
            .blocking(move |core| core.get_book_export_info(&book_id))
            .await?;
        Ok(BookExportInfoDto {
            local_path: info.local_path,
            suggested_filename: info.suggested_filename,
            mime_type: info.mime_type,
        })
    }

    pub async fn delete_book(
        &self,
        book_id: String,
        delete_local_file: bool,
        delete_cloud: bool,
    ) -> Result<(), FfiError> {
        self.blocking(move |core| core.delete_book(&book_id, delete_local_file, delete_cloud))
            .await
    }

    pub async fn get_book_toc(&self, book_id: String) -> Result<Vec<TocItemDto>, FfiError> {
        let items = self
            .blocking(move |core| core.get_book_toc(&book_id))
            .await?;
        Ok(toc_items_to_dtos(items))
    }

    pub async fn get_book_toc_with_conv(
        &self,
        book_id: String,
        chinese_mode: String,
    ) -> Result<Vec<TocItemDto>, FfiError> {
        let mode = parse_chinese_mode(&chinese_mode);
        let items = self
            .blocking(move |core| core.get_book_toc_converted(&book_id, mode))
            .await?;
        Ok(toc_items_to_dtos(items))
    }

    pub async fn get_txt_chapter_xhtml(
        &self,
        book_id: String,
        chapter_index: u32,
    ) -> Result<String, FfiError> {
        self.blocking(move |core| core.get_txt_chapter_xhtml(&book_id, chapter_index))
            .await
    }

    pub async fn get_txt_chapter_xhtml_with_conv(
        &self,
        book_id: String,
        chapter_index: u32,
        chinese_mode: String,
    ) -> Result<String, FfiError> {
        let mode = parse_chinese_mode(&chinese_mode);
        self.blocking(move |core| {
            core.get_txt_chapter_xhtml_converted(&book_id, chapter_index, mode)
        })
        .await
    }

    pub async fn get_txt_meta(&self, book_id: String) -> Result<Option<TxtMetaDto>, FfiError> {
        let meta = self
            .blocking(move |core| core.get_txt_meta(&book_id))
            .await?;
        Ok(meta.map(|(encoding, custom_regex)| TxtMetaDto {
            encoding,
            custom_regex,
        }))
    }

    pub async fn set_txt_encoding(
        &self,
        book_id: String,
        encoding_name: String,
    ) -> Result<Vec<TocItemDto>, FfiError> {
        let items = self
            .blocking(move |core| core.set_txt_encoding(&book_id, &encoding_name))
            .await?;
        Ok(toc_items_to_dtos(items))
    }

    pub async fn reindex_txt_chapters(
        &self,
        book_id: String,
        custom_regex: Option<String>,
    ) -> Result<Vec<TocItemDto>, FfiError> {
        let items = self
            .blocking(move |core| core.reindex_txt_chapters(&book_id, custom_regex))
            .await?;
        Ok(toc_items_to_dtos(items))
    }

    pub async fn get_epub_spine(&self, book_id: String) -> Result<Vec<String>, FfiError> {
        self.blocking(move |core| core.get_epub_spine(&book_id))
            .await
    }

    pub async fn get_book_section_weights(&self, book_id: String) -> Result<Vec<u64>, FfiError> {
        self.blocking(move |core| core.get_book_section_weights(&book_id))
            .await
    }

    pub async fn read_epub_resource(
        &self,
        book_id: String,
        href: String,
    ) -> Result<ResourceBytesDto, FfiError> {
        let (bytes, mime_type) = self
            .blocking(move |core| core.read_epub_resource(&book_id, &href))
            .await?;
        Ok(ResourceBytesDto { bytes, mime_type })
    }

    pub async fn read_epub_resource_with_conv(
        &self,
        book_id: String,
        href: String,
        chinese_mode: String,
    ) -> Result<ResourceBytesDto, FfiError> {
        let mode = parse_chinese_mode(&chinese_mode);
        let (bytes, mime_type) = self
            .blocking(move |core| core.read_epub_resource_converted(&book_id, &href, mode))
            .await?;
        Ok(ResourceBytesDto { bytes, mime_type })
    }

    pub async fn render_pdf_page(
        &self,
        book_id: String,
        page_index: u32,
        target_width_px: u32,
    ) -> Result<PdfPageBitmapDto, FfiError> {
        let rendered = self
            .blocking(move |core| core.render_pdf_page(&book_id, page_index, target_width_px))
            .await?;
        Ok(PdfPageBitmapDto {
            width: rendered.width,
            height: rendered.height,
            rgba_bytes: rendered.rgba,
        })
    }

    pub async fn extract_pdf_page_text(
        &self,
        book_id: String,
        page_index: u32,
    ) -> Result<PdfPageTextDto, FfiError> {
        let data = self
            .blocking(move |core| core.extract_pdf_page_text(&book_id, page_index))
            .await?;
        Ok(PdfPageTextDto {
            full_text: data.full_text,
            segments: data
                .segments
                .into_iter()
                .map(|s| PdfTextSegmentDto {
                    text: s.text,
                    left: s.left,
                    top: s.top,
                    right: s.right,
                    bottom: s.bottom,
                })
                .collect(),
        })
    }

    pub async fn pdf_hit_test_char(
        &self,
        book_id: String,
        page_index: u32,
        norm_x: f32,
        norm_y: f32,
    ) -> Result<Option<u32>, FfiError> {
        self.blocking(move |core| core.pdf_hit_test_char(&book_id, page_index, norm_x, norm_y))
            .await
    }

    pub async fn pdf_word_range_at(
        &self,
        book_id: String,
        page_index: u32,
        norm_x: f32,
        norm_y: f32,
    ) -> Result<Option<PdfTextSelectionDto>, FfiError> {
        let sel = self
            .blocking(move |core| core.pdf_word_range_at(&book_id, page_index, norm_x, norm_y))
            .await?;
        Ok(sel.map(Into::into))
    }

    pub async fn pdf_paragraph_range_at(
        &self,
        book_id: String,
        page_index: u32,
        norm_x: f32,
        norm_y: f32,
    ) -> Result<Option<PdfTextSelectionDto>, FfiError> {
        let sel = self
            .blocking(move |core| core.pdf_paragraph_range_at(&book_id, page_index, norm_x, norm_y))
            .await?;
        Ok(sel.map(Into::into))
    }

    pub async fn pdf_selection_info(
        &self,
        book_id: String,
        page_index: u32,
        start_char: u32,
        end_char: u32,
    ) -> Result<PdfTextSelectionDto, FfiError> {
        let sel = self
            .blocking(move |core| {
                core.pdf_selection_info(&book_id, page_index, start_char, end_char)
            })
            .await?;
        Ok(sel.into())
    }

    pub async fn pdf_drag_selection(
        &self,
        book_id: String,
        page_index: u32,
        anchor_start: u32,
        anchor_end: u32,
        norm_x: f32,
        norm_y: f32,
    ) -> Result<Option<PdfTextSelectionDto>, FfiError> {
        let sel = self
            .blocking(move |core| {
                core.pdf_drag_selection(
                    &book_id,
                    page_index,
                    anchor_start,
                    anchor_end,
                    norm_x,
                    norm_y,
                )
            })
            .await?;
        Ok(sel.map(Into::into))
    }

    pub async fn pdf_highlight_rects(
        &self,
        book_id: String,
        page_index: u32,
        ranges: Vec<PdfCharRangeDto>,
    ) -> Result<Vec<PdfHighlightRangeRectsDto>, FfiError> {
        let pairs: Vec<(u32, u32)> = ranges
            .into_iter()
            .map(|r| (r.start_char, r.end_char))
            .collect();
        let items = self
            .blocking(move |core| core.pdf_highlight_rects(&book_id, page_index, pairs))
            .await?;
        Ok(items
            .into_iter()
            .map(|item| PdfHighlightRangeRectsDto {
                start_char: item.start_char,
                end_char: item.end_char,
                rects: item.rects.into_iter().map(Into::into).collect(),
            })
            .collect())
    }

    pub async fn search_book(
        &self,
        book_id: String,
        query: String,
    ) -> Result<Vec<SearchHitDto>, FfiError> {
        let hits = self
            .blocking(move |core| core.search_book(&book_id, &query))
            .await?;
        Ok(hits
            .into_iter()
            .map(|h| SearchHitDto {
                section_index: h.section_index,
                snippet: h.snippet,
                match_offset: h.match_offset,
            })
            .collect())
    }

    pub async fn get_progress(&self, book_id: String) -> Result<Option<BookProgressDto>, FfiError> {
        let p = self
            .blocking(move |core| core.get_progress(&book_id))
            .await?;
        Ok(p.map(Into::into))
    }

    pub async fn save_progress(
        &self,
        book_id: String,
        section_index: u32,
        locator: String,
        fraction: f64,
        page_current: u32,
        page_total: u32,
    ) -> Result<BookProgressDto, FfiError> {
        let p = self
            .blocking(move |core| {
                core.save_progress(
                    &book_id,
                    section_index,
                    locator,
                    fraction,
                    page_current,
                    page_total,
                )
            })
            .await?;
        Ok(p.into())
    }

    // ----- Vocabulary book -------------------------------------------------

    /// Whether the offline dictionary loaded; when false, no word can be
    /// collected and the UI should hide the action entirely.
    pub fn vocab_is_available(&self) -> bool {
        self.core.vocab_is_available()
    }

    pub fn vocab_lexicon_version(&self) -> u64 {
        self.core.vocab_lexicon_version()
    }

    /// Returns `None` when the selection must not offer a "collect" action.
    pub fn vocab_inspect(
        &self,
        book_id: String,
        section_index: u32,
        locator: String,
        selected_text: String,
    ) -> Option<VocabCollectibleDto> {
        self.core
            .vocab_inspect(&book_id, section_index, &locator, &selected_text)
            .map(Into::into)
    }

    #[allow(clippy::too_many_arguments)]
    pub async fn vocab_add_entry(
        &self,
        book_id: String,
        section_index: u32,
        locator: String,
        selected_text: String,
        context_text: Option<String>,
        context_start: Option<u32>,
        context_end: Option<u32>,
    ) -> Result<VocabEntryDto, FfiError> {
        self.blocking(move |core| {
            core.vocab_add_entry(
                &book_id,
                section_index,
                &locator,
                &selected_text,
                context_text.as_deref(),
                context_start,
                context_end,
            )
        })
        .await
        .map(Into::into)
    }

    pub async fn vocab_remove_entry(&self, entry_id: String) -> Result<bool, FfiError> {
        self.blocking(move |core| core.vocab_remove_entry(&entry_id))
            .await
    }

    pub async fn vocab_set_mastered(
        &self,
        lemma: String,
        mastered: bool,
    ) -> Result<bool, FfiError> {
        self.blocking(move |core| core.vocab_set_mastered(&lemma, mastered))
            .await
    }

    pub async fn vocab_is_mastered(&self, lemma: String) -> Result<bool, FfiError> {
        self.blocking(move |core| core.vocab_is_mastered(&lemma))
            .await
    }

    pub async fn vocab_list(&self) -> Result<Vec<VocabWordDto>, FfiError> {
        let words = self.blocking(|core| core.vocab_list()).await?;
        Ok(words.into_iter().map(Into::into).collect())
    }

    pub async fn vocab_entries(&self, lemma: String) -> Result<Vec<VocabEntryDto>, FfiError> {
        let entries = self
            .blocking(move |core| core.vocab_entries_with_books(&lemma))
            .await?;
        Ok(entries.into_iter().map(Into::into).collect())
    }

    /// Dictionary meaning for a lemma. `None` when absent or unavailable.
    pub async fn vocab_lookup(&self, lemma: String) -> Result<Option<VocabDictDto>, FfiError> {
        let entry = self
            .blocking(move |core| Ok(core.vocab_lookup(&lemma)))
            .await?;
        Ok(entry.map(Into::into))
    }

    /// Global marker lexicon: every collected lemma with depth and forms.
    pub async fn vocab_mark_lexicon(&self) -> Result<Vec<VocabLexiconDto>, FfiError> {
        let lexicon = self.blocking(|core| core.vocab_mark_lexicon()).await?;
        Ok(lexicon.into_iter().map(Into::into).collect())
    }

    /// Vocabulary underlines for one PDF page.
    ///
    /// Matching happens in the core against the page's own character stream, so
    /// the returned rects are ready to draw without another round trip.
    pub async fn vocab_pdf_marks(
        &self,
        book_id: String,
        page_index: u32,
    ) -> Result<Vec<PdfVocabMarkDto>, FfiError> {
        let marks = self
            .blocking(move |core| core.vocab_pdf_marks(&book_id, page_index))
            .await?;
        Ok(marks.into_iter().map(Into::into).collect())
    }

    /// Trims every lemma back to three sources; returns removed entry ids.
    pub async fn vocab_enforce_limits(&self) -> Result<Vec<String>, FfiError> {
        self.blocking(|core| core.vocab_enforce_limits()).await
    }

    pub async fn list_notes(&self, book_id: String) -> Result<Vec<BookNoteDto>, FfiError> {
        let notes = self.blocking(move |core| core.list_notes(&book_id)).await?;
        Ok(notes.into_iter().map(Into::into).collect())
    }

    pub async fn upsert_note(&self, note: BookNoteDto) -> Result<BookNoteDto, FfiError> {
        let domain = BookNote {
            note_id: note.note_id,
            book_id: note.book_id,
            note_type: NoteType::from_db_str(&note.note_type),
            section_index: note.section_index,
            locator: note.locator,
            quote_text: note.quote_text,
            note_text: note.note_text,
            color: note.color,
            style: HighlightStyle::from_db_str(&note.style),
            created_at: note.created_at,
            updated_at: note.updated_at,
            deleted_at: None,
        };
        let saved = self.blocking(move |core| core.upsert_note(domain)).await?;
        Ok(saved.into())
    }

    pub async fn delete_note(&self, note_id: String) -> Result<(), FfiError> {
        self.blocking(move |core| core.delete_note(&note_id)).await
    }

    pub fn get_view_settings_json(
        &self,
        is_tablet: bool,
        book_id: Option<String>,
    ) -> Result<String, FfiError> {
        let form = if is_tablet {
            DeviceFormFactor::Tablet
        } else {
            DeviceFormFactor::Phone
        };
        let settings = self
            .core
            .get_effective_view_settings(form, book_id.as_deref())?;
        serde_json::to_string(&settings).map_err(FfiError::msg)
    }

    pub fn save_view_settings_json(&self, scope: String, json: String) -> Result<(), FfiError> {
        let settings: ViewSettings = serde_json::from_str(&json).map_err(FfiError::msg)?;
        self.core.save_view_settings(&scope, &settings)?;
        Ok(())
    }

    pub fn has_book_view_settings(&self, book_id: String) -> Result<bool, FfiError> {
        Ok(self.core.has_book_view_settings(&book_id)?)
    }

    pub fn clear_book_view_settings(&self, book_id: String) -> Result<(), FfiError> {
        Ok(self.core.clear_book_view_settings(&book_id)?)
    }

    pub fn get_book_tts_rate(&self, book_id: String) -> Result<f64, FfiError> {
        Ok(self.core.get_book_tts_rate(&book_id)?)
    }

    pub fn set_book_tts_rate(&self, book_id: String, rate: f64) -> Result<(), FfiError> {
        Ok(self.core.set_book_tts_rate(&book_id, rate)?)
    }

    pub fn get_book_chinese_conversion(&self, book_id: String) -> Result<Option<String>, FfiError> {
        Ok(self
            .core
            .get_book_chinese_conversion(&book_id)?
            .map(|m| m.as_str().to_string()))
    }

    pub fn set_book_chinese_conversion(
        &self,
        book_id: String,
        chinese_mode: String,
    ) -> Result<(), FfiError> {
        let mode = parse_chinese_mode(&chinese_mode);
        Ok(self.core.set_book_chinese_conversion(&book_id, mode)?)
    }

    pub fn get_book_pdf_crop(
        &self,
        book_id: String,
        is_scrolled: bool,
    ) -> Result<Option<PdfCropInsetsDto>, FfiError> {
        Ok(self
            .core
            .get_book_pdf_crop(&book_id, is_scrolled)?
            .map(Into::into))
    }

    pub fn set_book_pdf_crop(
        &self,
        book_id: String,
        is_scrolled: bool,
        crop: PdfCropInsetsDto,
    ) -> Result<(), FfiError> {
        Ok(self
            .core
            .set_book_pdf_crop(&book_id, is_scrolled, crop.into())?)
    }

    pub fn migrate_book_pdf_crop(
        &self,
        book_id: String,
        is_scrolled: bool,
        crop: PdfCropInsetsDto,
    ) -> Result<(), FfiError> {
        Ok(self
            .core
            .migrate_book_pdf_crop(&book_id, is_scrolled, crop.into())?)
    }

    pub async fn import_custom_asset(
        &self,
        kind: String,
        source_path: String,
        display_name: String,
    ) -> Result<CustomAssetDto, FfiError> {
        let asset_kind = AssetKind::from_db_str(&kind);
        let asset = self
            .blocking(move |core| {
                core.import_custom_asset(asset_kind, Path::new(&source_path), &display_name)
            })
            .await?;
        Ok(asset.into())
    }

    pub async fn list_custom_assets(&self, kind: String) -> Result<Vec<CustomAssetDto>, FfiError> {
        let asset_kind = AssetKind::from_db_str(&kind);
        let items = self
            .blocking(move |core| core.list_custom_assets(asset_kind))
            .await?;
        Ok(items.into_iter().map(Into::into).collect())
    }

    pub async fn delete_custom_asset(&self, asset_id: String) -> Result<(), FfiError> {
        self.blocking(move |core| core.delete_custom_asset(&asset_id))
            .await
    }

    pub async fn read_custom_asset_bytes(
        &self,
        asset_id: String,
    ) -> Result<ResourceBytesDto, FfiError> {
        let (bytes, mime_type) = self
            .blocking(move |core| core.read_custom_asset_bytes(&asset_id))
            .await?;
        Ok(ResourceBytesDto { bytes, mime_type })
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct ShelfStateDto {
    pub selected_group: Option<String>,
    pub sort_mode: Option<String>,
    pub is_grid_view: Option<bool>,
    pub updated_at: i64,
}

impl From<reader_model::ShelfState> for ShelfStateDto {
    fn from(s: reader_model::ShelfState) -> Self {
        Self {
            selected_group: s.selected_group,
            sort_mode: s.sort_mode,
            is_grid_view: s.is_grid_view,
            updated_at: s.updated_at,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct DownloadProgressDto {
    pub downloaded_bytes: u64,
    pub total_bytes: Option<u64>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct WebDavConfigDto {
    pub enabled: bool,
    /// "webdav" | "s3"
    pub backend: String,
    pub server_url: String,
    pub username: String,
    pub password: String,
    pub root_path: String,
    pub s3_endpoint: String,
    pub s3_region: String,
    pub s3_bucket: String,
    pub s3_access_key: String,
    pub s3_secret_key: String,
    pub s3_path_style: bool,
    pub sync_progress: bool,
    pub sync_bookmarks: bool,
    pub sync_notes: bool,
    pub sync_shelf: bool,
    pub sync_vocabulary: bool,
    pub sync_books: bool,
    /// "silent" | "prompt" | "send" | "receive"
    pub conflict_policy: String,
}

impl From<reader_model::WebDavConfig> for WebDavConfigDto {
    fn from(c: reader_model::WebDavConfig) -> Self {
        Self {
            enabled: c.enabled,
            backend: c.backend,
            server_url: c.server_url,
            username: c.username,
            password: c.password,
            root_path: c.root_path,
            s3_endpoint: c.s3_endpoint,
            s3_region: c.s3_region,
            s3_bucket: c.s3_bucket,
            s3_access_key: c.s3_access_key,
            s3_secret_key: c.s3_secret_key,
            s3_path_style: c.s3_path_style,
            sync_progress: c.sync_progress,
            sync_bookmarks: c.sync_bookmarks,
            sync_notes: c.sync_notes,
            sync_shelf: c.sync_shelf,
            sync_vocabulary: c.sync_vocabulary,
            sync_books: c.sync_books,
            conflict_policy: match c.conflict_policy {
                reader_model::ConflictPolicy::Silent => "silent",
                reader_model::ConflictPolicy::Prompt => "prompt",
                reader_model::ConflictPolicy::Send => "send",
                reader_model::ConflictPolicy::Receive => "receive",
            }
            .to_string(),
        }
    }
}

impl From<WebDavConfigDto> for reader_model::WebDavConfig {
    fn from(c: WebDavConfigDto) -> Self {
        Self {
            enabled: c.enabled,
            backend: if c.backend.trim().eq_ignore_ascii_case("s3") {
                "s3".to_string()
            } else {
                "webdav".to_string()
            },
            server_url: c.server_url,
            username: c.username,
            password: c.password,
            root_path: c.root_path,
            s3_endpoint: c.s3_endpoint,
            s3_region: c.s3_region,
            s3_bucket: c.s3_bucket,
            s3_access_key: c.s3_access_key,
            s3_secret_key: c.s3_secret_key,
            s3_path_style: c.s3_path_style,
            sync_progress: c.sync_progress,
            sync_bookmarks: c.sync_bookmarks,
            sync_notes: c.sync_notes,
            sync_shelf: c.sync_shelf,
            sync_vocabulary: c.sync_vocabulary,
            sync_books: c.sync_books,
            conflict_policy: match c.conflict_policy.as_str() {
                "prompt" => reader_model::ConflictPolicy::Prompt,
                "send" => reader_model::ConflictPolicy::Send,
                "receive" => reader_model::ConflictPolicy::Receive,
                _ => reader_model::ConflictPolicy::Silent,
            },
            device_id: String::new(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct WebDavEntryDto {
    pub name: String,
    pub path: String,
    pub is_directory: bool,
    pub size: Option<u64>,
    pub last_modified: Option<String>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct ProgressConflictDto {
    pub book_id: String,
    pub title: String,
    pub local: BookProgressDto,
    pub remote: BookProgressDto,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct SyncOutcomeDto {
    pub total_books: u32,
    pub books_added: u32,
    pub books_deleted: u32,
    pub metadata_updated: u32,
    pub states_downloaded: u32,
    pub states_uploaded: u32,
    pub files_uploaded: u32,
    pub covers_synced: u32,
    pub failures: Vec<String>,
    pub conflicts: Vec<ProgressConflictDto>,
    pub translation_config_synced: bool,
    pub translation_needs_unlock: bool,
    pub translation_cleared_from_remote: bool,
    pub translation_unlocked_secrets: Option<TranslationSecretsDto>,
}

#[uniffi::export(async_runtime = "tokio")]
impl ReaderEngine {
    pub async fn load_webdav_settings(&self) -> Result<WebDavConfigDto, FfiError> {
        let c = self.blocking(|core| core.load_webdav_settings()).await?;
        Ok(c.into())
    }

    pub async fn save_webdav_settings(&self, cfg: WebDavConfigDto) -> Result<(), FfiError> {
        self.blocking(move |core| core.save_webdav_settings(cfg.into()))
            .await
    }

    pub async fn clear_webdav_settings(&self) -> Result<(), FfiError> {
        self.blocking(|core| core.clear_webdav_settings()).await
    }

    pub async fn get_sync_logs(&self) -> Result<Vec<String>, FfiError> {
        self.blocking(|core| Ok(core.get_sync_logs())).await
    }

    pub async fn test_webdav_connection(&self, cfg: WebDavConfigDto) -> Result<(), FfiError> {
        self.blocking(move |core| core.webdav_test(cfg.into()))
            .await
    }

    pub async fn sync_webdav(&self, cfg: WebDavConfigDto) -> Result<SyncOutcomeDto, FfiError> {
        let o = self
            .blocking(move |core| core.webdav_sync(cfg.into()))
            .await?;
        Ok(sync_outcome_to_dto(o))
    }

    pub async fn sync_webdav_library(
        &self,
        cfg: WebDavConfigDto,
    ) -> Result<SyncOutcomeDto, FfiError> {
        let o = self
            .blocking(move |core| core.webdav_sync_library(cfg.into()))
            .await?;
        Ok(sync_outcome_to_dto(o))
    }

    pub async fn sync_webdav_book_state(
        &self,
        cfg: WebDavConfigDto,
        book_id: String,
    ) -> Result<SyncOutcomeDto, FfiError> {
        let o = self
            .blocking(move |core| core.webdav_sync_book_state(cfg.into(), &book_id))
            .await?;
        Ok(sync_outcome_to_dto(o))
    }

    pub async fn sync_webdav_vocab_status(&self, cfg: WebDavConfigDto) -> Result<(), FfiError> {
        self.blocking(move |core| core.webdav_sync_vocab_status(cfg.into()))
            .await
    }

    pub async fn resolve_sync_conflict(
        &self,
        cfg: WebDavConfigDto,
        book_id: String,
        use_remote: bool,
    ) -> Result<(), FfiError> {
        self.blocking(move |core| core.webdav_resolve_conflict(cfg.into(), &book_id, use_remote))
            .await
    }

    pub async fn delete_remote_book(
        &self,
        cfg: WebDavConfigDto,
        book_id: String,
    ) -> Result<(), FfiError> {
        self.blocking(move |core| core.webdav_delete_remote_book(cfg.into(), &book_id))
            .await
    }

    pub fn get_download_progress(&self, book_id: String) -> Option<DownloadProgressDto> {
        self.core
            .get_download_progress(&book_id)
            .map(|(downloaded_bytes, total_bytes)| DownloadProgressDto {
                downloaded_bytes,
                total_bytes,
            })
    }

    pub fn cancel_download(&self, book_id: String) {
        self.core.cancel_download(&book_id);
    }

    pub async fn download_remote_book(
        &self,
        cfg: WebDavConfigDto,
        book_id: String,
    ) -> Result<BookSummaryDto, FfiError> {
        let b = self
            .blocking(move |core| core.webdav_download_book(cfg.into(), &book_id))
            .await?;
        Ok(b.into())
    }

    pub async fn browse_webdav_dir(
        &self,
        cfg: WebDavConfigDto,
        path: String,
    ) -> Result<Vec<WebDavEntryDto>, FfiError> {
        let v = self
            .blocking(move |core| core.webdav_browse(cfg.into(), &path))
            .await?;
        Ok(v.into_iter()
            .map(|e| WebDavEntryDto {
                name: e.name,
                path: e.path,
                is_directory: e.is_directory,
                size: e.size,
                last_modified: e.last_modified,
            })
            .collect())
    }

    pub async fn import_webdav_file(
        &self,
        cfg: WebDavConfigDto,
        remote_path: String,
        filename: String,
    ) -> Result<BookSummaryDto, FfiError> {
        let b = self
            .blocking(move |core| core.webdav_import_file(cfg.into(), &remote_path, &filename))
            .await?;
        Ok(b.into())
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct TtsVoiceDto {
    pub id: String,
    pub name: String,
    pub lang: String,
    pub gender: String,
    pub locale_display: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct TtsBoundaryDto {
    pub offset_ticks: u64,
    pub duration_ticks: u64,
    pub text: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct TtsAudioDto {
    pub cache_key: String,
    pub audio_path: String,
    pub boundaries: Vec<TtsBoundaryDto>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct TtsCacheStatsDto {
    pub total_bytes: u64,
    pub entry_count: u32,
}

#[uniffi::export(async_runtime = "tokio")]
impl ReaderEngine {
    pub async fn get_device_id(&self) -> Result<String, FfiError> {
        self.blocking(|core| core.get_or_create_device_id()).await
    }

    pub async fn update_book_cover(
        &self,
        book_id: String,
        image_path: String,
    ) -> Result<BookSummaryDto, FfiError> {
        let b = self
            .blocking(move |core| core.update_book_cover(&book_id, Path::new(&image_path)))
            .await?;
        Ok(b.into())
    }

    pub async fn get_tts_cache_stats(&self) -> Result<TtsCacheStatsDto, FfiError> {
        let (total_bytes, entry_count) = self.blocking(|core| core.tts_cache_stats()).await?;
        Ok(TtsCacheStatsDto {
            total_bytes,
            entry_count,
        })
    }

    pub async fn clear_tts_cache(&self) -> Result<u32, FfiError> {
        self.blocking(|core| core.clear_tts_cache()).await
    }

    pub async fn tts_list_voices(&self) -> Result<Vec<TtsVoiceDto>, FfiError> {
        let v = self.blocking(|core| Ok(core.tts_voices())).await?;
        Ok(v.into_iter()
            .map(|v| TtsVoiceDto {
                id: v.id,
                name: v.name,
                lang: v.lang,
                gender: v.gender,
                locale_display: v.locale_display,
            })
            .collect())
    }

    pub async fn tts_section_sentences(
        &self,
        book_id: String,
        section_index: u32,
    ) -> Result<Vec<String>, FfiError> {
        self.blocking(move |core| core.tts_section_sentences(&book_id, section_index))
            .await
    }

    pub async fn tts_synthesize(
        &self,
        text: String,
        voice_id: String,
        lang: String,
        rate: f64,
    ) -> Result<TtsAudioDto, FfiError> {
        let a = self
            .blocking(move |core| core.tts_synthesize(&text, &voice_id, &lang, rate))
            .await?;
        Ok(TtsAudioDto {
            cache_key: a.cache_key,
            audio_path: a.audio_path,
            boundaries: a
                .boundaries
                .into_iter()
                .map(|b| TtsBoundaryDto {
                    offset_ticks: b.offset_ticks,
                    duration_ticks: b.duration_ticks,
                    text: b.text,
                })
                .collect(),
        })
    }
}

fn sync_outcome_to_dto(o: reader_core::SyncOutcome) -> SyncOutcomeDto {
    let r = o.result;
    SyncOutcomeDto {
        total_books: r.total_books,
        books_added: r.books_added,
        books_deleted: r.books_deleted,
        metadata_updated: r.metadata_updated,
        states_downloaded: r.states_downloaded,
        states_uploaded: r.states_uploaded,
        files_uploaded: r.files_uploaded,
        covers_synced: r.covers_synced,
        failures: r.failures,
        conflicts: o
            .conflicts
            .into_iter()
            .map(|c| ProgressConflictDto {
                book_id: c.book_id,
                title: c.title,
                local: c.local.into(),
                remote: c.remote.into(),
            })
            .collect(),
        translation_config_synced: o.translation_config_synced,
        translation_needs_unlock: o.translation_needs_unlock,
        translation_cleared_from_remote: o.translation_cleared_from_remote,
        translation_unlocked_secrets: o.translation_unlocked_secrets.map(Into::into),
    }
}

#[derive(Debug, Error, uniffi::Error)]
pub enum TranslationFfiError {
    #[error("{reason}")]
    NotConfigured { reason: String },
    #[error("{reason}")]
    InvalidInput { reason: String },
    #[error("{reason}")]
    Network { reason: String },
    #[error("{reason}")]
    Auth { reason: String },
    #[error("{reason}")]
    Quota { reason: String },
    #[error("{reason}")]
    ModelNotFound { reason: String },
    #[error("{reason}")]
    BadResponse { reason: String },
    #[error("{reason}")]
    Timeout { reason: String },
    #[error("{reason}")]
    Cancelled { reason: String },
    #[error("{reason}")]
    BadPassphrase { reason: String },
    #[error("{reason}")]
    Storage { reason: String },
}

impl From<TranslateError> for TranslationFfiError {
    fn from(err: TranslateError) -> Self {
        let reason = err.to_string();
        match err {
            TranslateError::NotConfigured => Self::NotConfigured { reason },
            TranslateError::InvalidInput(_) => Self::InvalidInput { reason },
            TranslateError::Network(_) => Self::Network { reason },
            TranslateError::Auth => Self::Auth { reason },
            TranslateError::Quota => Self::Quota { reason },
            TranslateError::ModelNotFound => Self::ModelNotFound { reason },
            TranslateError::BadResponse => Self::BadResponse { reason },
            TranslateError::Timeout => Self::Timeout { reason },
            TranslateError::Cancelled => Self::Cancelled { reason },
            TranslateError::BadPassphrase => Self::BadPassphrase { reason },
        }
    }
}

impl From<ReaderError> for TranslationFfiError {
    fn from(err: ReaderError) -> Self {
        let reason = err.to_string();
        match err {
            ReaderError::Auth(_) => Self::Auth { reason },
            ReaderError::Storage(_) => Self::Storage { reason },
            ReaderError::Translation { code, .. } => match code.as_str() {
                "badPassphrase" => Self::BadPassphrase { reason },
                "auth" => Self::Auth { reason },
                "quota" => Self::Quota { reason },
                "timeout" => Self::Timeout { reason },
                "modelNotFound" => Self::ModelNotFound { reason },
                "badResponse" => Self::BadResponse { reason },
                "cancelled" => Self::Cancelled { reason },
                "invalidInput" => Self::InvalidInput { reason },
                "notConfigured" => Self::NotConfigured { reason },
                _ => Self::Network { reason },
            },
            _ => Self::Network { reason },
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct TranslationHeaderDto {
    pub name: String,
    pub value: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct TranslationSecretsDto {
    pub api_key: String,
    pub extra_headers: Vec<TranslationHeaderDto>,
}

impl From<TranslationSecretsDto> for TranslationSecrets {
    fn from(s: TranslationSecretsDto) -> Self {
        Self {
            api_key: s.api_key,
            extra_headers: s
                .extra_headers
                .into_iter()
                .map(|h| TranslationHeader {
                    name: h.name,
                    value: h.value,
                })
                .collect(),
        }
    }
}

impl From<TranslationSecrets> for TranslationSecretsDto {
    fn from(s: TranslationSecrets) -> Self {
        Self {
            api_key: s.api_key,
            extra_headers: s
                .extra_headers
                .into_iter()
                .map(|h| TranslationHeaderDto {
                    name: h.name,
                    value: h.value,
                })
                .collect(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct TranslationConfigDto {
    pub enabled: bool,
    pub preset: String,
    pub base_url: String,
    pub model: String,
    pub region: String,
    pub default_target_lang: String,
    pub last_test_ok: bool,
    pub sync_state: String,
    pub updated_at: i64,
    pub cleared_at: i64,
}

impl From<TranslationConfig> for TranslationConfigDto {
    fn from(c: TranslationConfig) -> Self {
        Self {
            enabled: c.enabled,
            preset: c.preset,
            base_url: c.base_url,
            model: c.model,
            region: c.region,
            default_target_lang: c.default_target_lang,
            last_test_ok: c.last_test_ok,
            sync_state: c.sync_state.as_str().to_string(),
            updated_at: c.updated_at,
            cleared_at: c.cleared_at,
        }
    }
}

impl From<TranslationConfigDto> for TranslationConfig {
    fn from(c: TranslationConfigDto) -> Self {
        Self {
            enabled: c.enabled,
            preset: c.preset,
            base_url: c.base_url,
            model: c.model,
            region: c.region,
            default_target_lang: c.default_target_lang,
            last_test_ok: c.last_test_ok,
            updated_at: c.updated_at,
            cleared_at: c.cleared_at,
            sync_state: TranslationSyncState::from_str_lossy(&c.sync_state),
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct TranslationResultDto {
    pub text: String,
    pub target_lang: String,
    pub from_cache: bool,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct TranslationCacheStatsDto {
    pub total_bytes: u64,
    pub entry_count: u32,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct DerivedSyncKeyDto {
    pub sync_key_b64: String,
    pub sync_salt_b64: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct UnlockedTranslationDto {
    pub config: TranslationConfigDto,
    pub secrets: TranslationSecretsDto,
    pub sync_key_b64: String,
    pub sync_salt_b64: String,
}

#[uniffi::export(async_runtime = "tokio")]
impl ReaderEngine {
    pub async fn translation_load_config(&self) -> Result<TranslationConfigDto, FfiError> {
        let cfg = self.blocking(|core| core.load_translation_config()).await?;
        Ok(cfg.into())
    }

    pub async fn translation_save_config(
        &self,
        cfg: TranslationConfigDto,
    ) -> Result<TranslationConfigDto, FfiError> {
        let saved = self
            .blocking(move |core| core.save_translation_config(cfg.into()))
            .await?;
        Ok(saved.into())
    }

    pub async fn translation_clear_config(&self, clear_cloud: bool) -> Result<(), FfiError> {
        self.blocking(move |core| core.clear_translation_config(clear_cloud))
            .await
    }

    pub async fn translation_test(
        &self,
        cfg: TranslationConfigDto,
        secrets: TranslationSecretsDto,
    ) -> Result<(), TranslationFfiError> {
        self.core
            .translation_test(cfg.into(), secrets.into())
            .await
            .map_err(Into::into)
    }

    pub async fn translate_selection(
        &self,
        request_id: String,
        book_id: String,
        text: String,
        is_pdf: bool,
        secrets: TranslationSecretsDto,
    ) -> Result<TranslationResultDto, TranslationFfiError> {
        let res = self
            .core
            .translate_selection(&request_id, &book_id, &text, is_pdf, secrets.into())
            .await?;
        Ok(TranslationResultDto {
            text: res.text,
            target_lang: res.target_lang,
            from_cache: res.from_cache,
        })
    }

    pub async fn translate_and_set_book_lang(
        &self,
        request_id: String,
        book_id: String,
        text: String,
        is_pdf: bool,
        target_lang: String,
        secrets: TranslationSecretsDto,
    ) -> Result<TranslationResultDto, TranslationFfiError> {
        let res = self
            .core
            .translate_and_set_book_lang(
                &request_id,
                &book_id,
                &text,
                is_pdf,
                &target_lang,
                secrets.into(),
            )
            .await?;
        Ok(TranslationResultDto {
            text: res.text,
            target_lang: res.target_lang,
            from_cache: res.from_cache,
        })
    }

    pub fn cancel_translation(&self, request_id: String) {
        self.core.cancel_translation(&request_id);
    }

    pub async fn translation_get_book_lang(
        &self,
        book_id: String,
    ) -> Result<Option<String>, FfiError> {
        self.blocking(move |core| core.get_book_translation_lang(&book_id))
            .await
    }

    pub async fn translation_set_book_lang(
        &self,
        book_id: String,
        target: String,
    ) -> Result<(), FfiError> {
        self.blocking(move |core| core.set_book_translation_lang(&book_id, &target))
            .await
    }

    pub async fn get_translation_cache_stats(&self) -> Result<TranslationCacheStatsDto, FfiError> {
        let (total_bytes, entry_count) =
            self.blocking(|core| core.translation_cache_stats()).await?;
        Ok(TranslationCacheStatsDto {
            total_bytes,
            entry_count,
        })
    }

    pub async fn clear_translation_cache(&self) -> Result<u32, FfiError> {
        self.blocking(|core| core.clear_translation_cache()).await
    }

    pub async fn translation_derive_sync_key(
        &self,
        passphrase: String,
    ) -> Result<DerivedSyncKeyDto, TranslationFfiError> {
        let (sync_key_b64, sync_salt_b64) =
            tokio::task::spawn_blocking(move || AppCore::translation_derive_sync_key(&passphrase))
                .await
                .map_err(|e| TranslationFfiError::Storage {
                    reason: e.to_string(),
                })??;
        Ok(DerivedSyncKeyDto {
            sync_key_b64,
            sync_salt_b64,
        })
    }

    pub async fn translation_unlock_remote(
        &self,
        passphrase: String,
    ) -> Result<UnlockedTranslationDto, TranslationFfiError> {
        let core = Arc::clone(&self.core);
        let unlocked =
            tokio::task::spawn_blocking(move || core.translation_unlock_remote(&passphrase))
                .await
                .map_err(|e| TranslationFfiError::Storage {
                    reason: e.to_string(),
                })??;
        Ok(UnlockedTranslationDto {
            config: unlocked.config.into(),
            secrets: unlocked.secrets.into(),
            sync_key_b64: unlocked.sync_key_b64,
            sync_salt_b64: unlocked.sync_salt_b64,
        })
    }

    pub async fn translation_sync_config(
        &self,
        webdav_cfg: WebDavConfigDto,
        secrets: Option<TranslationSecretsDto>,
        sync_key_b64: Option<String>,
        sync_salt_b64: Option<String>,
    ) -> Result<SyncOutcomeDto, TranslationFfiError> {
        let core = Arc::clone(&self.core);
        let outcome = tokio::task::spawn_blocking(move || {
            let s = secrets.map(Into::into);
            core.webdav_sync_translation_config(
                webdav_cfg.into(),
                s.as_ref(),
                sync_key_b64.as_deref(),
                sync_salt_b64.as_deref(),
            )
        })
        .await
        .map_err(|e| TranslationFfiError::Storage {
            reason: e.to_string(),
        })??;
        Ok(sync_outcome_to_dto(outcome))
    }

    pub async fn sync_webdav_with_translation(
        &self,
        cfg: WebDavConfigDto,
        secrets: Option<TranslationSecretsDto>,
        sync_key_b64: Option<String>,
        sync_salt_b64: Option<String>,
    ) -> Result<SyncOutcomeDto, FfiError> {
        let o = self
            .blocking(move |core| {
                let s = secrets.map(Into::into);
                core.webdav_sync_with_translation(
                    cfg.into(),
                    s.as_ref(),
                    sync_key_b64.as_deref(),
                    sync_salt_b64.as_deref(),
                )
            })
            .await?;
        Ok(sync_outcome_to_dto(o))
    }

    pub async fn sync_webdav_library_with_translation(
        &self,
        cfg: WebDavConfigDto,
        secrets: Option<TranslationSecretsDto>,
        sync_key_b64: Option<String>,
        sync_salt_b64: Option<String>,
    ) -> Result<SyncOutcomeDto, FfiError> {
        let o = self
            .blocking(move |core| {
                let s = secrets.map(Into::into);
                core.webdav_sync_library_with_translation(
                    cfg.into(),
                    s.as_ref(),
                    sync_key_b64.as_deref(),
                    sync_salt_b64.as_deref(),
                )
            })
            .await?;
        Ok(sync_outcome_to_dto(o))
    }
}
