use reader_core::{AppCore, LibraryQuery, LibrarySort};
use reader_model::{
    Book, BookFormat, DeviceFormFactor, ReaderError, ReaderResult, ReadingStatus, ViewSettings,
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
            has_local_file: b.local_path.is_some(),
            has_file_on_remote: b.has_file_on_remote,
            created_at: b.created_at,
            updated_at: b.updated_at,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct LibraryFilterDto {
    pub search: Option<String>,
    pub format: Option<String>,
    pub status: Option<String>,
    pub group_name: Option<String>,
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
        let native_dir = native_lib_dir
            .filter(|s| !s.trim().is_empty())
            .map(PathBuf::from);
        let core = AppCore::open(data_dir, cache_dir, native_dir)?;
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
            sort: match filter.sort.as_str() {
                "created_desc" => LibrarySort::CreatedDesc,
                "title_asc" => LibrarySort::TitleAsc,
                "author_asc" => LibrarySort::AuthorAsc,
                _ => LibrarySort::UpdatedDesc,
            },
            include_deleted: false,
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

    pub async fn update_book_meta(
        &self,
        book_id: String,
        title: String,
        author: String,
        group_name: Option<String>,
        status: String,
    ) -> Result<BookSummaryDto, FfiError> {
        let reading_status = ReadingStatus::from_db_str(&status);
        let book = self
            .blocking(move |core| {
                core.update_book_meta(&book_id, title, author, group_name, reading_status)
            })
            .await?;
        Ok(book.into())
    }

    pub async fn delete_book(
        &self,
        book_id: String,
        delete_local_file: bool,
    ) -> Result<(), FfiError> {
        self.blocking(move |core| core.delete_book(&book_id, delete_local_file))
            .await
    }

    pub async fn get_book_toc(&self, book_id: String) -> Result<Vec<TocItemDto>, FfiError> {
        let items = self
            .blocking(move |core| core.get_book_toc(&book_id))
            .await?;
        Ok(items
            .into_iter()
            .map(|t| TocItemDto {
                index: t.index,
                title: t.title,
                href: t.href,
                level: t.level,
                page: t.page,
            })
            .collect())
    }

    pub async fn get_txt_chapter_xhtml(
        &self,
        book_id: String,
        chapter_index: u32,
    ) -> Result<String, FfiError> {
        self.blocking(move |core| core.get_txt_chapter_xhtml(&book_id, chapter_index))
            .await
    }

    pub async fn reindex_txt_chapters(
        &self,
        book_id: String,
        custom_regex: Option<String>,
    ) -> Result<Vec<TocItemDto>, FfiError> {
        let items = self
            .blocking(move |core| core.reindex_txt_chapters(&book_id, custom_regex))
            .await?;
        Ok(items
            .into_iter()
            .map(|t| TocItemDto {
                index: t.index,
                title: t.title,
                href: t.href,
                level: t.level,
                page: t.page,
            })
            .collect())
    }

    pub async fn get_epub_spine(&self, book_id: String) -> Result<Vec<String>, FfiError> {
        self.blocking(move |core| core.get_epub_spine(&book_id))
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
}
