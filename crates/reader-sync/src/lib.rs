pub mod client;
pub mod engine;
mod retry;
pub mod s3;
pub mod translation;

pub use engine::{
    add_pending_cloud_delete, add_pending_cloud_state_reset, append_log, browse,
    browse_with_client, delete_remote_book, delete_remote_book_with_client,
    delete_remote_book_with_locks, download_book, download_book_with_client,
    download_book_with_progress, download_book_with_progress_cancellable, download_to,
    download_to_with_client, list_pending_cloud_deletes, list_pending_cloud_state_resets, read_log,
    remove_pending_cloud_delete, remove_pending_cloud_state_reset, resolve_conflict,
    resolve_conflict_with_client, resolve_conflict_with_locks, sync_all, sync_all_with_client,
    sync_all_with_locks, sync_all_with_translation, sync_book_state, sync_book_state_with_client,
    sync_book_state_with_locks, sync_library_changes, sync_library_changes_with_client,
    sync_library_changes_with_locks, sync_library_changes_with_translation,
    sync_translation_config, sync_translation_config_with_client, sync_vocab_status,
    sync_vocab_status_with_client, test_connection, BookStateLocks, ProgressConflict, SyncOutcome,
};
pub use translation::{
    decrypt_translation_secrets, derive_sync_key_from_passphrase, derive_sync_key_with_salt,
    encrypt_translation_secrets, load_local_translation_config, normalize_aad_base_url,
    save_local_translation_config, secrets_require_encryption,
    sync_translation_config_with_client as sync_translation_payload_with_client,
    EncryptedSecretsBlob, RemoteTranslationConfig, TranslationSyncResult,
    TRANSLATION_CONFIG_KV_KEY, TRANSLATION_PENDING_REMOTE_KV_KEY,
};

use client::WebDavClient;
use reader_model::{ReaderResult, TtsVoice, WebDavConfig, WebDavEntry};
use s3::S3Client;

#[derive(Debug, Clone)]
pub enum ConditionalGet {
    NotModified,
    Found {
        bytes: Vec<u8>,
        etag: Option<String>,
    },
    NotFound,
}

pub enum RemoteClient {
    WebDav(WebDavClient),
    S3(S3Client),
}

impl RemoteClient {
    pub fn new(cfg: &WebDavConfig) -> ReaderResult<Self> {
        if cfg.backend.trim().eq_ignore_ascii_case("s3") {
            Ok(Self::S3(S3Client::new(cfg)?))
        } else {
            Ok(Self::WebDav(WebDavClient::new(cfg)?))
        }
    }

    pub fn test_connection(&self, root_path: &str) -> ReaderResult<()> {
        match self {
            Self::WebDav(c) => c.test_connection(root_path),
            Self::S3(c) => c.test_connection(root_path),
        }
    }

    pub fn get_if_none_match(
        &self,
        path: &str,
        etag: Option<&str>,
    ) -> ReaderResult<ConditionalGet> {
        match self {
            Self::WebDav(c) => c.get_if_none_match(path, etag),
            Self::S3(c) => c.get_if_none_match(path, etag),
        }
    }

    pub fn get_opt(&self, path: &str) -> ReaderResult<Option<Vec<u8>>> {
        match self {
            Self::WebDav(c) => c.get_opt(path),
            Self::S3(c) => c.get_opt(path),
        }
    }

    pub fn get(&self, path: &str) -> ReaderResult<Vec<u8>> {
        match self {
            Self::WebDav(c) => c.get(path),
            Self::S3(c) => c.get(path),
        }
    }

    pub fn get_with_progress<F>(&self, path: &str, on_progress: F) -> ReaderResult<Vec<u8>>
    where
        F: FnMut(u64, Option<u64>),
    {
        match self {
            Self::WebDav(c) => c.get_with_progress(path, on_progress),
            Self::S3(c) => c.get_with_progress(path, on_progress),
        }
    }

    pub fn get_with_progress_cancellable<F>(
        &self,
        path: &str,
        cancel: &std::sync::atomic::AtomicBool,
        on_progress: F,
    ) -> ReaderResult<Vec<u8>>
    where
        F: FnMut(u64, Option<u64>),
    {
        match self {
            Self::WebDav(c) => c.get_with_progress_cancellable(path, cancel, on_progress),
            Self::S3(c) => c.get_with_progress_cancellable(path, cancel, on_progress),
        }
    }

    pub fn get_to_writer_with_progress_cancellable<W: std::io::Write, F>(
        &self,
        path: &str,
        writer: &mut W,
        cancel: &std::sync::atomic::AtomicBool,
        on_progress: F,
    ) -> ReaderResult<()>
    where
        F: FnMut(u64, Option<u64>),
    {
        match self {
            Self::WebDav(c) => {
                c.get_to_writer_with_progress_cancellable(path, writer, cancel, on_progress)
            }
            Self::S3(c) => {
                c.get_to_writer_with_progress_cancellable(path, writer, cancel, on_progress)
            }
        }
    }

    pub(crate) fn get_range_to_part_file<F>(
        &self,
        path: &str,
        part_dest: &std::path::Path,
        cancel: &std::sync::atomic::AtomicBool,
        mut on_progress: F,
    ) -> ReaderResult<u64>
    where
        F: FnMut(u64, Option<u64>),
    {
        use reader_model::ReaderError;
        use std::io::{Read, Write};
        use std::sync::atomic::Ordering;

        if cancel.load(Ordering::Relaxed) {
            return Err(ReaderError::Cancelled);
        }

        let mut existing_len = std::fs::metadata(part_dest).map(|m| m.len()).unwrap_or(0);
        let mut resp = match self {
            Self::WebDav(c) => c.get_range_response_streaming(path, existing_len)?,
            Self::S3(c) => c.get_range_response_streaming(path, existing_len)?,
        };
        if existing_len > 0 && resp.status() == reqwest::StatusCode::RANGE_NOT_SATISFIABLE {
            let _ = std::fs::remove_file(part_dest);
            existing_len = 0;
            resp = match self {
                Self::WebDav(c) => c.get_range_response_streaming(path, 0)?,
                Self::S3(c) => c.get_range_response_streaming(path, 0)?,
            };
        }
        let status = resp.status();
        if status == reqwest::StatusCode::NOT_FOUND {
            return Err(ReaderError::NotFound(path.to_string()));
        }
        if !status.is_success() {
            return Err(match status {
                reqwest::StatusCode::UNAUTHORIZED | reqwest::StatusCode::FORBIDDEN => {
                    ReaderError::Auth(format!("GET {path}: HTTP {status}"))
                }
                _ => ReaderError::Network(format!("GET {path}: HTTP {status}")),
            });
        }

        let is_partial = existing_len > 0 && status == reqwest::StatusCode::PARTIAL_CONTENT;
        let base_offset = if is_partial { existing_len } else { 0 };
        let file = if is_partial {
            std::fs::OpenOptions::new().append(true).open(part_dest)?
        } else {
            std::fs::File::create(part_dest)?
        };
        let mut writer = std::io::BufWriter::new(file);
        let total = resp.content_length().map(|rem| base_offset + rem);
        let mut buf = [0u8; 32 * 1024];
        let mut downloaded: u64 = base_offset;
        let mut last_reported: u64 = base_offset;
        on_progress(downloaded, total);
        loop {
            if cancel.load(Ordering::Relaxed) {
                return Err(ReaderError::Cancelled);
            }
            let n = resp
                .read(&mut buf)
                .map_err(|e| ReaderError::Network(e.to_string()))?;
            if n == 0 {
                break;
            }
            writer.write_all(&buf[..n])?;
            downloaded += n as u64;
            if downloaded.saturating_sub(last_reported) >= 64 * 1024 {
                last_reported = downloaded;
                on_progress(downloaded, total);
            }
        }
        writer.flush()?;
        on_progress(downloaded, total.or(Some(downloaded)));
        Ok(downloaded)
    }

    pub fn put_with_etag(&self, path: &str, body: Vec<u8>) -> ReaderResult<Option<String>> {
        match self {
            Self::WebDav(c) => c.put_with_etag(path, body),
            Self::S3(c) => c.put_with_etag(path, body),
        }
    }

    pub fn put_file(&self, path: &str, file_path: &std::path::Path) -> ReaderResult<()> {
        match self {
            Self::WebDav(c) => c.put_file(path, file_path),
            Self::S3(c) => c.put_file(path, file_path),
        }
    }

    pub fn put(&self, path: &str, body: Vec<u8>) -> ReaderResult<()> {
        match self {
            Self::WebDav(c) => c.put(path, body),
            Self::S3(c) => c.put(path, body),
        }
    }

    pub fn delete(&self, path: &str) -> ReaderResult<()> {
        match self {
            Self::WebDav(c) => c.delete(path),
            Self::S3(c) => c.delete(path),
        }
    }

    pub fn delete_dir_best_effort(&self, dir_path: &str) {
        if let Self::WebDav(c) = self {
            c.delete_dir_best_effort(dir_path);
        }
    }

    pub fn mkcol_all(&self, path: &str) -> ReaderResult<()> {
        match self {
            Self::WebDav(c) => c.mkcol_all(path),
            Self::S3(_) => Ok(()),
        }
    }

    pub fn list(&self, path: &str) -> ReaderResult<Vec<WebDavEntry>> {
        match self {
            Self::WebDav(c) => c.list(path),
            Self::S3(c) => c.list(path),
        }
    }

    pub fn list_book_state_etags(
        &self,
        books_dir_path: &str,
    ) -> ReaderResult<Option<std::collections::HashMap<String, Option<String>>>> {
        match self {
            Self::WebDav(c) => c.list_book_state_etags(books_dir_path),
            Self::S3(c) => c.list_book_state_etags(books_dir_path),
        }
    }
}

pub const WEBDAV_ROOT_FOLDER: &str = "Reader";

pub fn normalize_root_path(root: &str) -> String {
    let trimmed = root.trim();
    if trimmed.is_empty() || trimmed == "/" {
        return "/".to_string();
    }
    let stripped = trimmed.trim_matches('/');
    format!("/{stripped}")
}

pub fn build_sync_base_path(cfg: &WebDavConfig) -> String {
    let root = normalize_root_path(&cfg.root_path);
    if root == "/" {
        format!("/{WEBDAV_ROOT_FOLDER}")
    } else {
        format!("{root}/{WEBDAV_ROOT_FOLDER}")
    }
}

pub fn default_voice_hint() -> TtsVoice {
    TtsVoice {
        id: "zh-CN-YunjianNeural".to_string(),
        name: "Yunjian".to_string(),
        lang: "zh-CN".to_string(),
        gender: "Male".to_string(),
        locale_display: "Chinese (Simplified)".to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use reader_model::ConflictPolicy;

    #[test]
    fn builds_independent_reader_sync_path() {
        let cfg = WebDavConfig {
            enabled: true,
            server_url: "https://dav.example.com/dav".into(),
            username: "u".into(),
            password: "p".into(),
            root_path: "/books/".into(),
            sync_progress: true,
            sync_bookmarks: true,
            sync_notes: true,
            sync_shelf: true,
            sync_books: true,
            conflict_policy: ConflictPolicy::Silent,
            device_id: "d1".into(),
            ..WebDavConfig::default()
        };
        assert_eq!(build_sync_base_path(&cfg), "/books/Reader");
    }
}
