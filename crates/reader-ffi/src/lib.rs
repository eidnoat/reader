use reader_core::AppCore;
use reader_model::{DeviceFormFactor, ReaderError, ViewSettings};
use std::sync::Arc;
use thiserror::Error;

uniffi::setup_scaffolding!();

#[derive(Debug, Error, uniffi::Error)]
pub enum FfiError {
    #[error("{message}")]
    Message { message: String },
}

impl From<ReaderError> for FfiError {
    fn from(err: ReaderError) -> Self {
        Self::Message {
            message: err.to_string(),
        }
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
    pub progress_fraction: f64,
    pub cover_path: Option<String>,
    pub has_local_file: bool,
}

#[derive(uniffi::Object)]
pub struct ReaderEngine {
    core: Arc<AppCore>,
}

#[uniffi::export(async_runtime = "tokio")]
impl ReaderEngine {
    #[uniffi::constructor]
    pub fn open(data_dir: String, cache_dir: String) -> Result<Arc<Self>, FfiError> {
        let core = AppCore::open(data_dir, cache_dir)?;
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

    pub async fn list_books(&self, query: Option<String>) -> Result<Vec<BookSummaryDto>, FfiError> {
        let core = Arc::clone(&self.core);
        let books = tokio::task::spawn_blocking(move || core.list_books(query))
            .await
            .map_err(|e| FfiError::Message {
                message: e.to_string(),
            })??;
        Ok(books
            .into_iter()
            .map(|b| BookSummaryDto {
                book_id: b.book_id,
                title: b.title,
                author: b.author,
                format: b.format.as_str().to_string(),
                progress_fraction: b.progress_fraction,
                cover_path: b.cover_path,
                has_local_file: b.local_path.is_some(),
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
        serde_json::to_string(&settings).map_err(|e| FfiError::Message {
            message: e.to_string(),
        })
    }

    pub fn save_view_settings_json(&self, scope: String, json: String) -> Result<(), FfiError> {
        let settings: ViewSettings =
            serde_json::from_str(&json).map_err(|e| FfiError::Message {
                message: e.to_string(),
            })?;
        self.core.save_view_settings(&scope, &settings)?;
        Ok(())
    }
}
