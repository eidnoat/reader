//! Independent `<root>/Reader/` WebDAV sync (index + per-book state, last-write-wins).

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

use reader_model::{
    compute_file_sha256, Book, BookFormat, BookNote, BookProgress, ConflictPolicy, NoteType,
    ReaderError, ReaderResult, ReadingStatus, ShelfState, SyncResult, WebDavConfig, WebDavEntry,
};
use reader_storage::{LibraryQuery, Storage};
use serde::{Deserialize, Serialize};

use crate::build_sync_base_path;
use crate::RemoteClient;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteIndex {
    #[serde(default)]
    pub books: Vec<IndexEntry>,
    #[serde(default)]
    pub shelf: Option<ShelfState>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IndexEntry {
    pub book_id: String,
    pub format: BookFormat,
    pub title: String,
    pub author: String,
    #[serde(default)]
    pub language: Option<String>,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub page_count: Option<u32>,
    pub file_size: u64,
    pub original_filename: String,
    #[serde(default)]
    pub reading_status: ReadingStatus,
    #[serde(default)]
    pub group_name: Option<String>,
    #[serde(default)]
    pub cover_sha256: Option<String>,
    #[serde(default)]
    pub has_file: bool,
    pub meta_updated_at: i64,
    #[serde(default)]
    pub status_updated_at: i64,
    #[serde(default)]
    pub deleted_at: Option<i64>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteState {
    #[serde(default)]
    pub progress: Option<BookProgress>,
    #[serde(default)]
    pub notes: Vec<BookNote>,
}

#[derive(Debug, Clone)]
pub struct ProgressConflict {
    pub book_id: String,
    pub title: String,
    pub local: BookProgress,
    pub remote: BookProgress,
}

#[derive(Debug, Clone, Default)]
pub struct SyncOutcome {
    pub result: SyncResult,
    pub conflicts: Vec<ProgressConflict>,
}

fn entry_from_book(b: &Book, has_file: bool, cover_sha256: Option<String>) -> IndexEntry {
    IndexEntry {
        book_id: b.book_id.clone(),
        format: b.format,
        title: b.title.clone(),
        author: b.author.clone(),
        language: b.language.clone(),
        description: b.description.clone(),
        page_count: b.page_count,
        file_size: b.file_size,
        original_filename: b.original_filename.clone(),
        reading_status: b.reading_status,
        group_name: b.group_name.clone(),
        cover_sha256,
        has_file,
        meta_updated_at: b.meta_updated_at,
        status_updated_at: b.status_updated_at,
        deleted_at: b.deleted_at,
    }
}

fn book_from_entry(e: &IndexEntry) -> Book {
    Book {
        book_id: e.book_id.clone(),
        format: e.format,
        title: e.title.clone(),
        author: e.author.clone(),
        language: e.language.clone(),
        description: e.description.clone(),
        page_count: e.page_count,
        file_size: e.file_size,
        original_filename: e.original_filename.clone(),
        local_path: None,
        cover_path: None,
        cover_sha256: e.cover_sha256.clone(),
        reading_status: e.reading_status,
        group_name: e.group_name.clone(),
        progress_fraction: 0.0,
        has_file_on_remote: e.has_file,
        created_at: e.meta_updated_at,
        updated_at: e.meta_updated_at.max(e.status_updated_at),
        meta_updated_at: e.meta_updated_at,
        status_updated_at: e.status_updated_at,
        deleted_at: e.deleted_at,
    }
}

fn ext_of(format: BookFormat) -> String {
    format.as_str().to_lowercase()
}

fn resolve_path(data_dir: &Path, p: &str) -> PathBuf {
    let pb = PathBuf::from(p);
    if pb.is_absolute() {
        pb
    } else {
        data_dir.join(pb)
    }
}

const LOG_KEY: &str = "webdav.log";
const LOG_MAX: usize = 50;
const PENDING_CLOUD_DELETES_KEY: &str = "webdav.pending_cloud_deletes";
const PENDING_CLOUD_STATE_RESETS_KEY: &str = "webdav.pending_cloud_state_resets";

fn now_epoch_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

fn list_kv_id_list(storage: &Storage, key: &str) -> ReaderResult<Vec<String>> {
    let raw = storage.get_sync_kv(key)?;
    let Some(json) = raw.filter(|s| !s.trim().is_empty()) else {
        return Ok(Vec::new());
    };
    Ok(serde_json::from_str(&json).unwrap_or_default())
}

fn add_kv_id(storage: &Storage, key: &str, book_id: &str) -> ReaderResult<()> {
    let mut ids = list_kv_id_list(storage, key)?;
    if !ids.iter().any(|x| x == book_id) {
        ids.push(book_id.to_string());
        storage.set_sync_kv(key, &serde_json::to_string(&ids)?)?;
    }
    Ok(())
}

fn remove_kv_id(storage: &Storage, key: &str, book_id: &str) -> ReaderResult<()> {
    let mut ids = list_kv_id_list(storage, key)?;
    let before = ids.len();
    ids.retain(|x| x != book_id);
    if ids.len() != before {
        storage.set_sync_kv(key, &serde_json::to_string(&ids)?)?;
    }
    Ok(())
}

pub fn list_pending_cloud_deletes(storage: &Storage) -> ReaderResult<Vec<String>> {
    list_kv_id_list(storage, PENDING_CLOUD_DELETES_KEY)
}

pub fn add_pending_cloud_delete(storage: &Storage, book_id: &str) -> ReaderResult<()> {
    add_kv_id(storage, PENDING_CLOUD_DELETES_KEY, book_id)
}

pub fn remove_pending_cloud_delete(storage: &Storage, book_id: &str) -> ReaderResult<()> {
    remove_kv_id(storage, PENDING_CLOUD_DELETES_KEY, book_id)
}

pub fn list_pending_cloud_state_resets(storage: &Storage) -> ReaderResult<Vec<String>> {
    list_kv_id_list(storage, PENDING_CLOUD_STATE_RESETS_KEY)
}

pub fn add_pending_cloud_state_reset(storage: &Storage, book_id: &str) -> ReaderResult<()> {
    add_kv_id(storage, PENDING_CLOUD_STATE_RESETS_KEY, book_id)
}

pub fn remove_pending_cloud_state_reset(storage: &Storage, book_id: &str) -> ReaderResult<()> {
    remove_kv_id(storage, PENDING_CLOUD_STATE_RESETS_KEY, book_id)
}

pub fn append_log(storage: &Storage, line: &str) {
    let mut lines: Vec<String> = storage
        .get_sync_kv(LOG_KEY)
        .ok()
        .flatten()
        .map(|s| s.lines().map(str::to_string).collect())
        .unwrap_or_default();
    lines.push(line.to_string());
    if lines.len() > LOG_MAX {
        let drop = lines.len() - LOG_MAX;
        lines.drain(0..drop);
    }
    let _ = storage.set_sync_kv(LOG_KEY, &lines.join("\n"));
}

pub fn read_log(storage: &Storage) -> Vec<String> {
    storage
        .get_sync_kv(LOG_KEY)
        .ok()
        .flatten()
        .map(|s| s.lines().map(str::to_string).collect())
        .unwrap_or_default()
}

fn book_dir(base: &str, id: &str) -> String {
    format!("{base}/books/{id}")
}

fn merge_notes(local: &[BookNote], remote: &[BookNote]) -> (Vec<BookNote>, bool, bool) {
    let mut map: HashMap<String, BookNote> = HashMap::new();
    let mut local_changed = false;
    let mut remote_changed = false;
    let local_ids: HashMap<&str, &BookNote> =
        local.iter().map(|n| (n.note_id.as_str(), n)).collect();
    let remote_ids: HashMap<&str, &BookNote> =
        remote.iter().map(|n| (n.note_id.as_str(), n)).collect();
    for n in local {
        map.insert(n.note_id.clone(), n.clone());
    }
    for r in remote {
        match local_ids.get(r.note_id.as_str()) {
            None => {
                map.insert(r.note_id.clone(), r.clone());
                local_changed = true;
            }
            Some(l) => {
                if r.updated_at > l.updated_at {
                    map.insert(r.note_id.clone(), r.clone());
                    local_changed = true;
                } else if r.updated_at < l.updated_at {
                    remote_changed = true;
                }
            }
        }
    }
    for l in local {
        if !remote_ids.contains_key(l.note_id.as_str()) {
            remote_changed = true;
        }
    }
    let mut merged: Vec<BookNote> = map.into_values().collect();
    merged.sort_by(|a, b| a.note_id.cmp(&b.note_id));
    (merged, local_changed, remote_changed)
}

pub fn test_connection(cfg: &WebDavConfig) -> ReaderResult<()> {
    RemoteClient::new(cfg)?.test_connection(&cfg.root_path)
}

fn delete_remote_book_files(
    client: &RemoteClient,
    base: &str,
    book_id: &str,
    known_format: Option<BookFormat>,
) -> ReaderResult<()> {
    let dir = book_dir(base, book_id);
    if let Some(fmt) = known_format {
        client.delete(&format!("{dir}/{book_id}.{}", ext_of(fmt)))?;
    } else {
        for ext in ["epub", "txt", "pdf"] {
            client.delete(&format!("{dir}/{book_id}.{ext}"))?;
        }
    }
    client.delete(&format!("{dir}/cover.jpg"))?;
    client.delete(&format!("{dir}/state.json"))?;
    client.delete_dir_best_effort(&dir);
    Ok(())
}

fn cleanup_local_book_files(storage: &Storage, data_dir: &Path, book: &Book) {
    if let Some(lp) = book.local_path.as_deref() {
        let _ = std::fs::remove_file(resolve_path(data_dir, lp));
    }
    if let Some(cp) = book.cover_path.as_deref() {
        let _ = std::fs::remove_file(resolve_path(data_dir, cp));
    }
    let _ = storage.purge_book_data(&book.book_id);
}

fn parse_remote_index(bytes: &[u8]) -> ReaderResult<RemoteIndex> {
    if bytes.iter().all(|b| b.is_ascii_whitespace()) {
        return Ok(RemoteIndex::default());
    }
    serde_json::from_slice(bytes)
        .map_err(|e| ReaderError::Network(format!("corrupt remote index.json: {e}")))
}

fn parse_remote_state(book_id: &str, bytes: &[u8]) -> ReaderResult<RemoteState> {
    if bytes.iter().all(|b| b.is_ascii_whitespace()) {
        return Ok(RemoteState::default());
    }
    serde_json::from_slice(bytes)
        .map_err(|e| ReaderError::Network(format!("corrupt remote state.json for {book_id}: {e}")))
}

/// Remove a book's files from WebDAV immediately and publish a deletion tombstone to `index.json`.
pub fn delete_remote_book(
    storage: &Storage,
    cfg: &WebDavConfig,
    book_id: &str,
) -> ReaderResult<()> {
    let client = RemoteClient::new(cfg)?;
    let base = build_sync_base_path(cfg);
    let index_path = format!("{base}/index.json");
    let mut index = match client.get_opt(&index_path)? {
        Some(b) => Some(parse_remote_index(&b)?),
        None => None,
    };

    let local_fmt = storage.get_book(book_id)?.map(|b| b.format);
    let remote_fmt = index
        .as_ref()
        .and_then(|idx| idx.books.iter().find(|e| e.book_id == book_id))
        .map(|e| e.format);
    let known_fmt = local_fmt.or(remote_fmt);

    delete_remote_book_files(&client, &base, book_id, known_fmt)?;

    if let Some(ref mut idx) = index {
        if let Some(entry) = idx.books.iter_mut().find(|e| e.book_id == book_id) {
            let now = now_epoch_ms();
            entry.deleted_at = Some(now);
            entry.meta_updated_at = now.max(entry.meta_updated_at + 1);
            entry.status_updated_at = now.max(entry.status_updated_at + 1);
            entry.reading_status = ReadingStatus::Unread;
            entry.group_name = None;
            entry.has_file = false;
            entry.cover_sha256 = None;
            client.mkcol_all(&base)?;
            client.put(&index_path, serde_json::to_vec_pretty(idx)?)?;
        }
    }

    remove_pending_cloud_delete(storage, book_id)?;
    let _ = remove_pending_cloud_state_reset(storage, book_id);
    Ok(())
}

pub fn browse(cfg: &WebDavConfig, path: &str) -> ReaderResult<Vec<WebDavEntry>> {
    RemoteClient::new(cfg)?.list(path)
}

pub fn download_to(cfg: &WebDavConfig, remote_path: &str, dest: &Path) -> ReaderResult<u64> {
    let bytes = RemoteClient::new(cfg)?.get(remote_path)?;
    if let Some(parent) = dest.parent() {
        std::fs::create_dir_all(parent)?;
    }
    std::fs::write(dest, &bytes)?;
    Ok(bytes.len() as u64)
}

fn save_cover_to_disk(data_dir: &Path, book_id: &str, bytes: &[u8]) -> Option<String> {
    let covers_dir = data_dir.join("covers");
    std::fs::create_dir_all(&covers_dir).ok()?;
    let cp = covers_dir.join(format!("{book_id}.jpg"));
    std::fs::write(&cp, bytes).ok()?;
    Some(cp.to_string_lossy().to_string())
}

/// Download the remote file (and cover) of a remote-only book.
pub fn download_book(
    storage: &Storage,
    cfg: &WebDavConfig,
    book_id: &str,
    books_dir: &Path,
) -> ReaderResult<PathBuf> {
    download_book_with_progress(storage, cfg, book_id, books_dir, |_, _| {})
}

/// Download the remote file (and cover) of a remote-only book with byte-level progress updates.
pub fn download_book_with_progress<F>(
    storage: &Storage,
    cfg: &WebDavConfig,
    book_id: &str,
    books_dir: &Path,
    on_progress: F,
) -> ReaderResult<PathBuf>
where
    F: FnMut(u64, Option<u64>),
{
    let cancel = std::sync::atomic::AtomicBool::new(false);
    download_book_with_progress_cancellable(storage, cfg, book_id, books_dir, &cancel, on_progress)
}

/// Download the remote file (and cover) of a remote-only book with byte-level progress updates
/// and cooperative cancellation.
pub fn download_book_with_progress_cancellable<F>(
    storage: &Storage,
    cfg: &WebDavConfig,
    book_id: &str,
    books_dir: &Path,
    cancel: &std::sync::atomic::AtomicBool,
    on_progress: F,
) -> ReaderResult<PathBuf>
where
    F: FnMut(u64, Option<u64>),
{
    let client = RemoteClient::new(cfg)?;
    let mut book = storage
        .get_book(book_id)?
        .ok_or_else(|| ReaderError::NotFound(book_id.to_string()))?;
    let base = build_sync_base_path(cfg);
    let ext = ext_of(book.format);
    let bytes = client.get_with_progress_cancellable(
        &format!("{}/{book_id}.{ext}", book_dir(&base, book_id)),
        cancel,
        on_progress,
    )?;
    std::fs::create_dir_all(books_dir)?;
    let dest = books_dir.join(format!("{book_id}.{ext}"));
    std::fs::write(&dest, &bytes)?;
    let data_dir = books_dir.parent().unwrap_or(books_dir);
    if let Ok(Some(cover)) = client.get_opt(&format!("{}/cover.jpg", book_dir(&base, book_id))) {
        if let Some(cp) = save_cover_to_disk(data_dir, book_id, &cover) {
            if let Ok(sha) = compute_file_sha256(Path::new(&cp)) {
                book.cover_sha256 = Some(sha);
            }
            book.cover_path = Some(cp);
        }
    }
    book.local_path = Some(dest.to_string_lossy().to_string());
    book.has_file_on_remote = true;
    storage.upsert_book(&book)?;
    Ok(dest)
}

/// Resolve a progress conflict reported by `sync`.
pub fn resolve_conflict(
    storage: &Storage,
    cfg: &WebDavConfig,
    book_id: &str,
    use_remote: bool,
) -> ReaderResult<()> {
    let client = RemoteClient::new(cfg)?;
    let base = build_sync_base_path(cfg);
    let path = format!("{}/state.json", book_dir(&base, book_id));
    let mut state: RemoteState = match client.get_opt(&path)? {
        Some(b) => serde_json::from_slice(&b).unwrap_or_default(),
        None => RemoteState::default(),
    };
    if use_remote {
        if let Some(r) = state.progress {
            storage.upsert_progress(&r)?;
        }
    } else {
        state.progress = storage.get_progress(book_id)?;
        client.mkcol_all(&book_dir(&base, book_id))?;
        client.put(&path, serde_json::to_vec(&state)?)?;
    }
    Ok(())
}

pub fn sync_all(
    storage: &Storage,
    cfg: &WebDavConfig,
    data_dir: &Path,
) -> ReaderResult<SyncOutcome> {
    let client = RemoteClient::new(cfg)?;
    let base = build_sync_base_path(cfg);
    client.mkcol_all(&format!("{base}/books"))?;

    let mut out = SyncOutcome::default();
    let index_path = format!("{base}/index.json");
    let raw_index = client.get_opt(&index_path)?;
    let had_remote_index = raw_index.is_some();
    let mut index: RemoteIndex = match raw_index {
        Some(b) => parse_remote_index(&b)?,
        None => RemoteIndex::default(),
    };
    let mut index_dirty = !had_remote_index;
    let mut pending_deletes: HashSet<String> =
        list_pending_cloud_deletes(storage)?.into_iter().collect();
    let mut pending_state_resets: HashSet<String> = list_pending_cloud_state_resets(storage)?
        .into_iter()
        .collect();

    let locals = storage.list_books(&LibraryQuery {
        include_deleted: true,
        ..Default::default()
    })?;
    let mut local_map: HashMap<String, Book> =
        locals.into_iter().map(|b| (b.book_id.clone(), b)).collect();

    // ---- index merge ----
    let mut remote_pos: HashMap<String, usize> = index
        .books
        .iter()
        .enumerate()
        .map(|(i, e)| (e.book_id.clone(), i))
        .collect();
    let ids: Vec<String> = local_map.keys().cloned().collect();
    for id in &ids {
        let local = local_map.get(id).cloned().expect("present");
        match remote_pos.get(id) {
            None => {
                if local.deleted_at.is_some() {
                    if pending_deletes.remove(id) {
                        let _ = remove_pending_cloud_delete(storage, id);
                    }
                    if pending_state_resets.remove(id) {
                        let _ = remove_pending_cloud_state_reset(storage, id);
                    }
                    continue;
                }
                if cfg.sync_shelf || cfg.sync_books {
                    index.books.push(entry_from_book(&local, false, None));
                    remote_pos.insert(id.clone(), index.books.len() - 1);
                    index_dirty = true;
                    out.result.metadata_updated += 1;
                }
            }
            Some(&pos) => {
                let remote = index.books[pos].clone();
                if local.deleted_at.is_some() {
                    if pending_deletes.contains(id) {
                        match delete_remote_book_files(&client, &base, id, Some(local.format)) {
                            Ok(()) => {
                                let mut updated = remote.clone();
                                updated.deleted_at = local.deleted_at;
                                updated.meta_updated_at =
                                    local.meta_updated_at.max(remote.meta_updated_at + 1);
                                updated.status_updated_at =
                                    local.status_updated_at.max(remote.status_updated_at + 1);
                                updated.reading_status = ReadingStatus::Unread;
                                updated.group_name = None;
                                updated.has_file = false;
                                updated.cover_sha256 = None;
                                index.books[pos] = updated;
                                index_dirty = true;
                                out.result.metadata_updated += 1;
                                pending_deletes.remove(id);
                                let _ = remove_pending_cloud_delete(storage, id);
                                if pending_state_resets.remove(id) {
                                    let _ = remove_pending_cloud_state_reset(storage, id);
                                }
                            }
                            Err(err) => out.result.failures.push(format!("{}: {err}", local.title)),
                        }
                    } else if remote.deleted_at.is_some() {
                        let mut b = local.clone();
                        if remote.meta_updated_at > local.meta_updated_at
                            || local.has_file_on_remote
                        {
                            cleanup_local_book_files(storage, data_dir, &b);
                            b.deleted_at = remote.deleted_at;
                            b.meta_updated_at = local.meta_updated_at.max(remote.meta_updated_at);
                            b.reading_status = ReadingStatus::Unread;
                            b.group_name = None;
                            b.progress_fraction = 0.0;
                            b.has_file_on_remote = false;
                            b.local_path = None;
                            b.cover_path = None;
                            b.cover_sha256 = None;
                            storage.upsert_book(&b)?;
                            storage.soft_delete_book(
                                &b.book_id,
                                b.deleted_at.unwrap_or_else(now_epoch_ms),
                                true,
                                false,
                            )?;
                            local_map.insert(id.clone(), b);
                        }
                    }
                    continue;
                }

                // Active local book
                let mut updated = remote.clone();
                let mut b = local.clone();
                let mut remote_changed = false;
                let mut local_changed = false;
                let mut became_deleted = false;

                if local.meta_updated_at > remote.meta_updated_at {
                    if cfg.sync_shelf {
                        updated.title = local.title.clone();
                        updated.author = local.author.clone();
                        updated.language = local.language.clone();
                        updated.description = local.description.clone();
                        updated.page_count = local.page_count;
                        updated.deleted_at = None;
                        updated.meta_updated_at = local.meta_updated_at;
                        remote_changed = true;
                    } else if cfg.sync_books && remote.deleted_at.is_some() {
                        updated.deleted_at = None;
                        updated.meta_updated_at = local.meta_updated_at;
                        remote_changed = true;
                    }
                } else if local.meta_updated_at < remote.meta_updated_at {
                    if remote.deleted_at.is_some() {
                        if cfg.sync_shelf || cfg.sync_books {
                            cleanup_local_book_files(storage, data_dir, &b);
                            b.deleted_at = remote.deleted_at;
                            b.meta_updated_at = remote.meta_updated_at;
                            b.has_file_on_remote = false;
                            b.local_path = None;
                            b.cover_path = None;
                            became_deleted = true;
                            local_changed = true;
                            out.result.books_deleted += 1;
                        }
                    } else if cfg.sync_shelf {
                        b.title = remote.title.clone();
                        b.author = remote.author.clone();
                        b.language = remote.language.clone();
                        b.description = remote.description.clone();
                        b.page_count = remote.page_count;
                        b.meta_updated_at = remote.meta_updated_at;
                        local_changed = true;
                    }
                }

                if !became_deleted {
                    if cfg.sync_shelf {
                        if local.status_updated_at > remote.status_updated_at {
                            updated.reading_status = local.reading_status;
                            updated.group_name = local.group_name.clone();
                            updated.status_updated_at = local.status_updated_at;
                            remote_changed = true;
                        } else if local.status_updated_at < remote.status_updated_at {
                            b.reading_status = remote.reading_status;
                            b.group_name = remote.group_name.clone();
                            b.status_updated_at = remote.status_updated_at;
                            local_changed = true;
                        }
                    }

                    if remote.has_file != b.has_file_on_remote {
                        b.has_file_on_remote = remote.has_file;
                        local_changed = true;
                    }

                    let missing_local_cover = b
                        .cover_path
                        .as_deref()
                        .map(|p| !resolve_path(data_dir, p).is_file())
                        .unwrap_or(true);
                    let should_download_cover = cfg.sync_books
                        && remote.has_file
                        && remote.cover_sha256.is_some()
                        && b.deleted_at.is_none()
                        && ((remote.cover_sha256 != b.cover_sha256
                            && remote.meta_updated_at > local.meta_updated_at)
                            || missing_local_cover);
                    if should_download_cover {
                        if let Ok(Some(bytes)) =
                            client.get_opt(&format!("{}/cover.jpg", book_dir(&base, &b.book_id)))
                        {
                            if let Some(cp) = save_cover_to_disk(data_dir, &b.book_id, &bytes) {
                                b.cover_path = Some(cp);
                                b.cover_sha256 = remote.cover_sha256.clone();
                                local_changed = true;
                                out.result.covers_synced += 1;
                            }
                        }
                    }
                }

                if remote_changed {
                    index.books[pos] = updated;
                    index_dirty = true;
                    out.result.metadata_updated += 1;
                }
                if local_changed {
                    storage.upsert_book(&b)?;
                    if became_deleted {
                        storage.soft_delete_book(
                            &b.book_id,
                            b.deleted_at.unwrap_or_else(now_epoch_ms),
                            true,
                            false,
                        )?;
                    }
                    local_map.insert(id.clone(), b);
                    out.result.metadata_updated += 1;
                }
            }
        }
    }
    if cfg.sync_books {
        for e in index.books.clone() {
            if !local_map.contains_key(&e.book_id) && e.deleted_at.is_none() {
                let mut b = book_from_entry(&e);
                if e.has_file {
                    if let Ok(Some(bytes)) =
                        client.get_opt(&format!("{}/cover.jpg", book_dir(&base, &e.book_id)))
                    {
                        if let Some(cp) = save_cover_to_disk(data_dir, &e.book_id, &bytes) {
                            b.cover_path = Some(cp);
                            out.result.covers_synced += 1;
                        }
                    }
                }
                storage.upsert_book(&b)?;
                local_map.insert(e.book_id.clone(), b);
                out.result.books_added += 1;
            }
        }
    }

    // ---- file / cover upload ----
    if cfg.sync_books {
        for e in index.books.iter_mut() {
            let Some(local) = local_map.get(&e.book_id) else {
                continue;
            };
            if local.deleted_at.is_some() {
                continue;
            }
            if !e.has_file {
                let Some(lp) = local.local_path.as_deref() else {
                    continue;
                };
                let fp = resolve_path(data_dir, lp);
                if !fp.is_file() {
                    continue;
                }
                let res: ReaderResult<bool> = (|| {
                    let dir = book_dir(&base, &e.book_id);
                    client.mkcol_all(&dir)?;
                    client.put(
                        &format!("{dir}/{}.{}", e.book_id, ext_of(e.format)),
                        std::fs::read(&fp)?,
                    )?;
                    let mut uploaded_cover = false;
                    if let Some(cp) = local.cover_path.as_deref() {
                        let cp = resolve_path(data_dir, cp);
                        if cp.is_file() {
                            client.put(&format!("{dir}/cover.jpg"), std::fs::read(cp)?)?;
                            uploaded_cover = true;
                        }
                    }
                    Ok(uploaded_cover)
                })();
                match res {
                    Ok(uploaded_cover) => {
                        e.has_file = true;
                        if uploaded_cover {
                            e.cover_sha256 = local.cover_sha256.clone();
                            out.result.covers_synced += 1;
                        }
                        index_dirty = true;
                        out.result.files_uploaded += 1;
                        let mut b = local.clone();
                        b.has_file_on_remote = true;
                        storage.upsert_book(&b)?;
                        local_map.insert(e.book_id.clone(), b);
                    }
                    Err(err) => out.result.failures.push(format!("{}: {err}", e.title)),
                }
            } else if local.cover_sha256.is_some()
                && local.cover_sha256 != e.cover_sha256
                && local.meta_updated_at >= e.meta_updated_at
            {
                if let Some(cp) = local.cover_path.as_deref() {
                    let cp = resolve_path(data_dir, cp);
                    if cp.is_file() {
                        let dir = book_dir(&base, &e.book_id);
                        if client.mkcol_all(&dir).is_ok()
                            && std::fs::read(&cp)
                                .ok()
                                .and_then(|bytes| {
                                    client.put(&format!("{dir}/cover.jpg"), bytes).ok()
                                })
                                .is_some()
                        {
                            e.cover_sha256 = local.cover_sha256.clone();
                            index_dirty = true;
                            out.result.covers_synced += 1;
                        }
                    }
                }
            }
        }
    }

    // Active bookshelf view selection (selected group / sort mode / layout) is kept device-local
    // rather than synced across devices.

    if index_dirty {
        client.put(&index_path, serde_json::to_vec_pretty(&index)?)?;
    }
    out.result.total_books = local_map
        .values()
        .filter(|b| b.deleted_at.is_none())
        .count() as u32;

    // ---- per-book state ----
    for b in local_map.values().filter(|b| b.deleted_at.is_none()) {
        let reset_remote_state = pending_state_resets.contains(&b.book_id);
        if cfg.sync_progress || cfg.sync_notes || cfg.sync_bookmarks {
            if let Err(err) = sync_state(
                storage,
                cfg,
                &client,
                &base,
                b,
                reset_remote_state,
                &mut out,
            ) {
                out.result.failures.push(format!("{}: {err}", b.title));
            }
        } else if reset_remote_state {
            let state_path = format!("{}/state.json", book_dir(&base, &b.book_id));
            match client.delete(&state_path) {
                Ok(()) => {
                    let _ = remove_pending_cloud_state_reset(storage, &b.book_id);
                }
                Err(err) => out.result.failures.push(format!("{}: {err}", b.title)),
            }
        }
    }

    append_log(
        storage,
        &format!(
            "sync ok: books={} added={} meta={} up={} down={} files={} failures={}",
            out.result.total_books,
            out.result.books_added,
            out.result.metadata_updated,
            out.result.states_uploaded,
            out.result.states_downloaded,
            out.result.files_uploaded,
            out.result.failures.len()
        ),
    );
    Ok(out)
}

/// Lightweight single-book state sync (`books/<book_id>/state.json` only).
/// Used when opening a book so progress/notes/bookmarks catch up in 1 HTTP GET
/// without scanning `index.json` or other books.
pub fn sync_book_state(
    storage: &Storage,
    cfg: &WebDavConfig,
    book_id: &str,
) -> ReaderResult<SyncOutcome> {
    let mut out = SyncOutcome::default();
    if !cfg.enabled || cfg.server_url.trim().is_empty() {
        return Ok(out);
    }
    let Some(book) = storage.get_book(book_id)? else {
        return Ok(out);
    };
    if book.deleted_at.is_some() {
        return Ok(out);
    }
    let pending_state_resets: HashSet<String> = list_pending_cloud_state_resets(storage)?
        .into_iter()
        .collect();
    let reset_remote_state = pending_state_resets.contains(&book.book_id);
    if !(cfg.sync_progress || cfg.sync_notes || cfg.sync_bookmarks || reset_remote_state) {
        return Ok(out);
    }

    let client = RemoteClient::new(cfg)?;
    let base = build_sync_base_path(cfg);
    out.result.total_books = 1;

    if cfg.sync_progress || cfg.sync_notes || cfg.sync_bookmarks {
        sync_state(
            storage,
            cfg,
            &client,
            &base,
            &book,
            reset_remote_state,
            &mut out,
        )?;
    } else if reset_remote_state {
        let state_path = format!("{}/state.json", book_dir(&base, &book.book_id));
        client.delete(&state_path)?;
        let _ = remove_pending_cloud_state_reset(storage, &book.book_id);
    }

    if out.result.states_uploaded > 0
        || out.result.states_downloaded > 0
        || !out.conflicts.is_empty()
    {
        append_log(
            storage,
            &format!(
                "book sync ok ({}): up={} down={} conflicts={}",
                book.book_id,
                out.result.states_uploaded,
                out.result.states_downloaded,
                out.conflicts.len()
            ),
        );
    }
    Ok(out)
}

fn sync_state(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &RemoteClient,
    base: &str,
    book: &Book,
    reset_remote_state: bool,
    out: &mut SyncOutcome,
) -> ReaderResult<()> {
    let dir = book_dir(base, &book.book_id);
    let path = format!("{dir}/state.json");
    let remote: Option<RemoteState> = if reset_remote_state {
        client.delete(&path)?;
        None
    } else {
        match client.get_opt(&path)? {
            Some(b) => Some(parse_remote_state(&book.book_id, &b)?),
            None => None,
        }
    };
    let had_remote = remote.is_some();
    let remote = remote.unwrap_or_default();
    let mut upload = false;
    let mut downloaded = false;

    // progress
    let mut progress_for_remote = remote.progress.clone();
    if cfg.sync_progress {
        let local = storage.get_progress(&book.book_id)?;
        match (local, remote.progress.clone()) {
            (Some(l), Some(r)) => {
                let differs = (l.fraction - r.fraction).abs() > 0.001
                    || l.locator != r.locator
                    || l.section_index != r.section_index;
                if differs {
                    let remote_wins = match cfg.conflict_policy {
                        ConflictPolicy::Send => false,
                        ConflictPolicy::Receive => true,
                        ConflictPolicy::Silent => {
                            if r.updated_at != l.updated_at {
                                r.updated_at > l.updated_at
                            } else {
                                r.fraction >= l.fraction
                            }
                        }
                        ConflictPolicy::Prompt => {
                            if r.device_id != cfg.device_id && r.updated_at > l.updated_at {
                                out.conflicts.push(ProgressConflict {
                                    book_id: book.book_id.clone(),
                                    title: book.title.clone(),
                                    local: l.clone(),
                                    remote: r.clone(),
                                });
                                progress_for_remote = Some(r.clone());
                                // leave both sides untouched
                                return finish_notes(
                                    storage,
                                    cfg,
                                    client,
                                    &path,
                                    book,
                                    remote,
                                    progress_for_remote,
                                    had_remote,
                                    upload,
                                    downloaded,
                                    reset_remote_state,
                                    out,
                                );
                            }
                            if r.updated_at != l.updated_at {
                                r.updated_at > l.updated_at
                            } else {
                                r.fraction >= l.fraction
                            }
                        }
                    };
                    if remote_wins {
                        storage.upsert_progress(&r)?;
                        downloaded = true;
                    } else {
                        progress_for_remote = Some(l);
                        upload = true;
                    }
                }
            }
            (Some(l), None) => {
                progress_for_remote = Some(l);
                upload = true;
            }
            (None, Some(r)) => {
                storage.upsert_progress(&r)?;
                downloaded = true;
            }
            (None, None) => {}
        }
    }
    finish_notes(
        storage,
        cfg,
        client,
        &path,
        book,
        remote,
        progress_for_remote,
        had_remote,
        upload,
        downloaded,
        reset_remote_state,
        out,
    )
}

fn partition_notes(notes: Vec<BookNote>) -> (Vec<BookNote>, Vec<BookNote>) {
    notes
        .into_iter()
        .partition(|n| n.note_type == NoteType::Bookmark)
}

fn dedupe_active_bookmarks(merged: &mut [BookNote]) -> bool {
    let mut by_loc: HashMap<(u32, String), Vec<usize>> = HashMap::new();
    for (i, n) in merged.iter().enumerate() {
        if n.deleted_at.is_none() && n.note_type == NoteType::Bookmark {
            by_loc
                .entry((n.section_index, n.locator.clone()))
                .or_default()
                .push(i);
        }
    }
    let mut deduped = false;
    for indices in by_loc.values() {
        if indices.len() <= 1 {
            continue;
        }
        let winner_idx = *indices
            .iter()
            .max_by(|&&a, &&b| {
                merged[a]
                    .updated_at
                    .cmp(&merged[b].updated_at)
                    .then_with(|| merged[a].note_id.cmp(&merged[b].note_id))
            })
            .expect("non-empty");
        let winner_updated_at = merged[winner_idx].updated_at;
        for &idx in indices {
            if idx != winner_idx {
                let ts = winner_updated_at.max(merged[idx].updated_at) + 1;
                merged[idx].deleted_at = Some(ts);
                merged[idx].updated_at = ts;
                deduped = true;
            }
        }
    }
    deduped
}

fn sync_note_partition(
    storage: &Storage,
    local: &[BookNote],
    remote: &[BookNote],
    is_bookmarks: bool,
    downloaded: &mut bool,
    upload: &mut bool,
) -> ReaderResult<Vec<BookNote>> {
    let (mut merged, mut local_changed, mut remote_changed) = merge_notes(local, remote);
    if is_bookmarks && dedupe_active_bookmarks(&mut merged) {
        local_changed = true;
        remote_changed = true;
    }
    if local_changed {
        for n in &merged {
            storage.upsert_note(n)?;
        }
        *downloaded = true;
    }
    if remote_changed {
        *upload = true;
    }
    Ok(merged)
}

#[allow(clippy::too_many_arguments)]
fn finish_notes(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &RemoteClient,
    path: &str,
    book: &Book,
    remote: RemoteState,
    progress_for_remote: Option<BookProgress>,
    had_remote: bool,
    mut upload: bool,
    mut downloaded: bool,
    reset_remote_state: bool,
    out: &mut SyncOutcome,
) -> ReaderResult<()> {
    let (local_bookmarks, local_other) = if cfg.sync_bookmarks || cfg.sync_notes {
        partition_notes(storage.list_notes(&book.book_id, true)?)
    } else {
        (Vec::new(), Vec::new())
    };
    let (remote_bookmarks, remote_other) = partition_notes(remote.notes);
    let bookmarks_for_remote = if cfg.sync_bookmarks {
        sync_note_partition(
            storage,
            &local_bookmarks,
            &remote_bookmarks,
            true,
            &mut downloaded,
            &mut upload,
        )?
    } else {
        remote_bookmarks
    };
    let other_for_remote = if cfg.sync_notes {
        sync_note_partition(
            storage,
            &local_other,
            &remote_other,
            false,
            &mut downloaded,
            &mut upload,
        )?
    } else {
        remote_other
    };
    let mut notes_for_remote =
        Vec::with_capacity(bookmarks_for_remote.len() + other_for_remote.len());
    notes_for_remote.extend(bookmarks_for_remote);
    notes_for_remote.extend(other_for_remote);
    notes_for_remote.sort_by(|a, b| a.note_id.cmp(&b.note_id));

    if !had_remote && (progress_for_remote.is_some() || !notes_for_remote.is_empty()) {
        upload = true;
    }
    if downloaded {
        out.result.states_downloaded += 1;
    }
    if upload {
        let dir = path.trim_end_matches("/state.json");
        client.mkcol_all(dir)?;
        let state = RemoteState {
            progress: progress_for_remote,
            notes: notes_for_remote,
        };
        client.put(path, serde_json::to_vec(&state)?)?;
        out.result.states_uploaded += 1;
    }
    if reset_remote_state {
        let _ = remove_pending_cloud_state_reset(storage, &book.book_id);
    }
    Ok(())
}
