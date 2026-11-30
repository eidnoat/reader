pub mod client;
pub mod engine;

pub use engine::{
    add_pending_cloud_delete, add_pending_cloud_state_reset, append_log, browse,
    delete_remote_book, download_book, download_book_with_progress, download_to,
    list_pending_cloud_deletes, list_pending_cloud_state_resets, read_log,
    remove_pending_cloud_delete, remove_pending_cloud_state_reset, resolve_conflict, sync_all,
    sync_book_state, test_connection, ProgressConflict, SyncOutcome,
};

use reader_model::{TtsVoice, WebDavConfig};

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
        };
        assert_eq!(build_sync_base_path(&cfg), "/books/Reader");
    }
}
