//! Independent `<root>/Reader/` WebDAV sync (index + per-book state, last-write-wins).

use std::collections::HashMap;
use std::path::{Path, PathBuf};

use reader_model::{
    Book, BookFormat, BookNote, BookProgress, ConflictPolicy, ReaderError, ReaderResult,
    ReadingStatus, SyncResult, WebDavConfig, WebDavEntry,
};
use reader_storage::{LibraryQuery, Storage};
use serde::{Deserialize, Serialize};

use crate::build_sync_base_path;
use crate::client::WebDavClient;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteIndex {
    #[serde(default)]
    pub books: Vec<IndexEntry>,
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
        description: None,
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
    WebDavClient::new(cfg)?.test_connection()
}

pub fn browse(cfg: &WebDavConfig, path: &str) -> ReaderResult<Vec<WebDavEntry>> {
    WebDavClient::new(cfg)?.list(path)
}

pub fn download_to(cfg: &WebDavConfig, remote_path: &str, dest: &Path) -> ReaderResult<u64> {
    let bytes = WebDavClient::new(cfg)?.get(remote_path)?;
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
    let client = WebDavClient::new(cfg)?;
    let mut book = storage
        .get_book(book_id)?
        .ok_or_else(|| ReaderError::NotFound(book_id.to_string()))?;
    let base = build_sync_base_path(cfg);
    let ext = ext_of(book.format);
    let bytes = client.get(&format!("{}/{book_id}.{ext}", book_dir(&base, book_id)))?;
    std::fs::create_dir_all(books_dir)?;
    let dest = books_dir.join(format!("{book_id}.{ext}"));
    std::fs::write(&dest, &bytes)?;
    let data_dir = books_dir.parent().unwrap_or(books_dir);
    if let Ok(Some(cover)) = client.get_opt(&format!("{}/cover.jpg", book_dir(&base, book_id))) {
        if let Some(cp) = save_cover_to_disk(data_dir, book_id, &cover) {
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
    let client = WebDavClient::new(cfg)?;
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
    let client = WebDavClient::new(cfg)?;
    let base = build_sync_base_path(cfg);
    client.mkcol_all(&format!("{base}/books"))?;

    let mut out = SyncOutcome::default();
    let index_path = format!("{base}/index.json");
    let mut index: RemoteIndex = match client.get_opt(&index_path)? {
        Some(b) => serde_json::from_slice(&b).unwrap_or_default(),
        None => RemoteIndex::default(),
    };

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
                index.books.push(entry_from_book(&local, false, None));
                remote_pos.insert(id.clone(), index.books.len() - 1);
                out.result.metadata_updated += 1;
            }
            Some(&pos) => {
                let remote = index.books[pos].clone();
                let mut updated = remote.clone();
                let mut b = local.clone();
                let mut remote_changed = false;
                let mut local_changed = false;

                if local.meta_updated_at > remote.meta_updated_at {
                    updated.title = local.title.clone();
                    updated.author = local.author.clone();
                    updated.language = local.language.clone();
                    updated.page_count = local.page_count;
                    updated.deleted_at = local.deleted_at;
                    updated.meta_updated_at = local.meta_updated_at;
                    remote_changed = true;
                } else if local.meta_updated_at < remote.meta_updated_at {
                    b.title = remote.title.clone();
                    b.author = remote.author.clone();
                    b.language = remote.language.clone();
                    b.page_count = remote.page_count;
                    b.meta_updated_at = remote.meta_updated_at;
                    if remote.deleted_at.is_some() && b.deleted_at.is_none() {
                        out.result.books_deleted += 1;
                    }
                    b.deleted_at = remote.deleted_at;
                    local_changed = true;
                }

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

                if remote.has_file && !b.has_file_on_remote {
                    b.has_file_on_remote = true;
                    local_changed = true;
                }

                if cfg.sync_books
                    && remote.has_file
                    && remote.cover_sha256.is_some()
                    && remote.cover_sha256 != b.cover_sha256
                    && remote.meta_updated_at > local.meta_updated_at
                    && b.deleted_at.is_none()
                {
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

                if remote_changed {
                    index.books[pos] = updated;
                    out.result.metadata_updated += 1;
                }
                if local_changed {
                    storage.upsert_book(&b)?;
                    local_map.insert(id.clone(), b);
                    out.result.metadata_updated += 1;
                }
            }
        }
    }
    for e in index.books.clone() {
        if !local_map.contains_key(&e.book_id) && e.deleted_at.is_none() {
            let mut b = book_from_entry(&e);
            if cfg.sync_books && e.has_file {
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
                        out.result.files_uploaded += 1;
                        let mut b = local.clone();
                        b.has_file_on_remote = true;
                        storage.upsert_book(&b)?;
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
                            out.result.covers_synced += 1;
                        }
                    }
                }
            }
        }
    }

    client.put(&index_path, serde_json::to_vec_pretty(&index)?)?;
    out.result.total_books = local_map
        .values()
        .filter(|b| b.deleted_at.is_none())
        .count() as u32;

    // ---- per-book state ----
    if cfg.sync_progress || cfg.sync_notes {
        for b in local_map.values().filter(|b| b.deleted_at.is_none()) {
            if let Err(err) = sync_state(storage, cfg, &client, &base, b, &mut out) {
                out.result.failures.push(format!("{}: {err}", b.title));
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

fn sync_state(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &WebDavClient,
    base: &str,
    book: &Book,
    out: &mut SyncOutcome,
) -> ReaderResult<()> {
    let dir = book_dir(base, &book.book_id);
    let path = format!("{dir}/state.json");
    let remote: Option<RemoteState> = client
        .get_opt(&path)?
        .map(|b| serde_json::from_slice(&b).unwrap_or_default());
    let had_remote = remote.is_some();
    let remote = remote.unwrap_or_default();
    let mut upload = !had_remote;
    let mut downloaded = false;

    // progress
    let mut progress_for_remote = remote.progress.clone();
    if cfg.sync_progress {
        let local = storage.get_progress(&book.book_id)?;
        match (local, remote.progress.clone()) {
            (Some(l), Some(r)) => {
                let differs = (l.fraction - r.fraction).abs() > 0.001 || l.locator != r.locator;
                if differs {
                    let remote_wins = match cfg.conflict_policy {
                        ConflictPolicy::Send => false,
                        ConflictPolicy::Receive => true,
                        ConflictPolicy::Silent => r.updated_at > l.updated_at,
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
                                    upload,
                                    downloaded,
                                    out,
                                );
                            }
                            r.updated_at > l.updated_at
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
        upload,
        downloaded,
        out,
    )
}

#[allow(clippy::too_many_arguments)]
fn finish_notes(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &WebDavClient,
    path: &str,
    book: &Book,
    remote: RemoteState,
    progress_for_remote: Option<BookProgress>,
    mut upload: bool,
    mut downloaded: bool,
    out: &mut SyncOutcome,
) -> ReaderResult<()> {
    let mut notes_for_remote = remote.notes.clone();
    if cfg.sync_notes {
        let local = storage.list_notes(&book.book_id, true)?;
        let (merged, local_changed, remote_changed) = merge_notes(&local, &remote.notes);
        if local_changed {
            for n in &merged {
                storage.upsert_note(n)?;
            }
            downloaded = true;
        }
        if remote_changed {
            upload = true;
        }
        notes_for_remote = merged;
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
    Ok(())
}
