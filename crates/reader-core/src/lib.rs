use reader_model::{Book, DeviceFormFactor, ReaderResult, ViewSettings};
use reader_storage::{LibraryQuery, Storage};
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Once};

static CRYPTO_INIT: Once = Once::new();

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

impl AppCore {
    pub fn open(data_dir: impl AsRef<Path>, cache_dir: impl AsRef<Path>) -> ReaderResult<Self> {
        CRYPTO_INIT.call_once(|| {
            let _ = rustls::crypto::ring::default_provider().install_default();
        });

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

    pub fn list_books(&self, search: Option<String>) -> ReaderResult<Vec<Book>> {
        self.storage.list_books(&LibraryQuery {
            search,
            ..Default::default()
        })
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
        let now_ms = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0);
        self.storage.save_view_settings(scope, settings, now_ms)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn app_core_bootstraps_directories_and_db() {
        let root = std::env::temp_dir().join(format!("reader-core-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let core = AppCore::open(root.join("data"), root.join("cache")).unwrap();
        let health = core.health_check().unwrap();
        assert_eq!(health.schema_version, 1);
        assert_eq!(health.active_books, 0);
        assert!(root.join("data/reader.db").exists());
        assert!(root.join("data/books").exists());
        assert!(root.join("cache/tts_cache").exists());
        let _ = std::fs::remove_dir_all(&root);
    }
}
