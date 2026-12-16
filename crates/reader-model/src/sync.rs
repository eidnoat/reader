use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ConflictPolicy {
    #[default]
    Silent,
    Prompt,
    Send,
    Receive,
}

fn default_true() -> bool {
    true
}

fn default_backend() -> String {
    "webdav".to_string()
}

fn default_s3_region() -> String {
    "auto".to_string()
}

pub const DEFAULT_S3_BUCKET: &str = "reader";

pub fn effective_s3_bucket(raw: &str) -> String {
    let trimmed = raw.trim().trim_matches('/');
    if trimmed.is_empty() {
        DEFAULT_S3_BUCKET.to_string()
    } else {
        trimmed.to_string()
    }
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ShelfState {
    #[serde(default)]
    pub selected_group: Option<String>,
    #[serde(default)]
    pub sort_mode: Option<String>,
    #[serde(default)]
    pub is_grid_view: Option<bool>,
    #[serde(default)]
    pub updated_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WebDavConfig {
    pub enabled: bool,
    /// "webdav" | "s3"
    #[serde(default = "default_backend")]
    pub backend: String,
    pub server_url: String,
    pub username: String,
    pub password: String,
    pub root_path: String,
    #[serde(default)]
    pub s3_endpoint: String,
    #[serde(default = "default_s3_region")]
    pub s3_region: String,
    #[serde(default)]
    pub s3_bucket: String,
    #[serde(default)]
    pub s3_access_key: String,
    #[serde(default)]
    pub s3_secret_key: String,
    #[serde(default = "default_true")]
    pub s3_path_style: bool,
    pub sync_progress: bool,
    #[serde(default = "default_true")]
    pub sync_bookmarks: bool,
    pub sync_notes: bool,
    #[serde(default = "default_true")]
    pub sync_shelf: bool,
    /// Synchronize the vocabulary book (collected words and their sentences).
    #[serde(default = "default_true")]
    pub sync_vocabulary: bool,
    pub sync_books: bool,
    pub conflict_policy: ConflictPolicy,
    pub device_id: String,
}

impl Default for WebDavConfig {
    fn default() -> Self {
        Self {
            enabled: false,
            backend: default_backend(),
            server_url: String::new(),
            username: String::new(),
            password: String::new(),
            root_path: "/".to_string(),
            s3_endpoint: String::new(),
            s3_region: default_s3_region(),
            s3_bucket: String::new(),
            s3_access_key: String::new(),
            s3_secret_key: String::new(),
            s3_path_style: true,
            sync_progress: true,
            sync_bookmarks: true,
            sync_notes: true,
            sync_shelf: true,
            sync_vocabulary: true,
            sync_books: true,
            conflict_policy: Default::default(),
            device_id: String::new(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WebDavEntry {
    pub name: String,
    pub path: String,
    pub is_directory: bool,
    pub size: Option<u64>,
    pub last_modified: Option<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SyncResult {
    pub total_books: u32,
    pub books_added: u32,
    pub books_deleted: u32,
    pub metadata_updated: u32,
    pub states_downloaded: u32,
    pub states_uploaded: u32,
    pub files_uploaded: u32,
    pub covers_synced: u32,
    pub failures: Vec<String>,
}
