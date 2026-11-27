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

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct WebDavConfig {
    pub enabled: bool,
    pub server_url: String,
    pub username: String,
    pub password: String,
    pub root_path: String,
    pub sync_progress: bool,
    pub sync_notes: bool,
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
