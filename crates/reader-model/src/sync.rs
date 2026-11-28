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
    pub server_url: String,
    pub username: String,
    pub password: String,
    pub root_path: String,
    pub sync_progress: bool,
    #[serde(default = "default_true")]
    pub sync_bookmarks: bool,
    pub sync_notes: bool,
    #[serde(default = "default_true")]
    pub sync_shelf: bool,
    pub sync_books: bool,
    pub conflict_policy: ConflictPolicy,
    pub device_id: String,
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
