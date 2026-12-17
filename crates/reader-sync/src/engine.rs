//! Independent `<root>/Reader/` WebDAV sync (index + per-book state, last-write-wins).

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, Weak};

use reader_model::{
    compute_file_sha256, is_web_site_book, web_site_book, Book, BookFormat, BookNote, BookProgress,
    ChineseConversionMode, ConflictPolicy, NoteType, PdfCropInsets, ReaderError, ReaderResult,
    ReadingStatus, ShelfState, SyncResult, TranslationSecrets, VocabEntry, VocabWordStatus,
    WebDavConfig, WebDavEntry, WEB_BOOK_PREFIX,
};
use reader_storage::{LibraryQuery, Storage};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::{build_sync_base_path, ConditionalGet, RemoteClient};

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

fn is_zero_i64(v: &i64) -> bool {
    *v == 0
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteState {
    #[serde(default)]
    pub progress: Option<BookProgress>,
    #[serde(default)]
    pub notes: Vec<BookNote>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tts_rate: Option<f64>,
    #[serde(default)]
    pub tts_rate_updated_at: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub chinese_conversion: Option<ChineseConversionMode>,
    #[serde(default, skip_serializing_if = "is_zero_i64")]
    pub chinese_conversion_updated_at: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pdf_crop_paginated: Option<PdfCropInsets>,
    #[serde(default, skip_serializing_if = "is_zero_i64")]
    pub pdf_crop_paginated_updated_at: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pdf_crop_scrolled: Option<PdfCropInsets>,
    #[serde(default, skip_serializing_if = "is_zero_i64")]
    pub pdf_crop_scrolled_updated_at: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub translation_lang: Option<String>,
    #[serde(default, skip_serializing_if = "is_zero_i64")]
    pub translation_lang_updated_at: i64,
    /// Collected vocabulary sources for this book. Older clients ignore the
    /// field because it deserializes with `default`.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub vocab_entries: Vec<VocabEntry>,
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
    pub translation_config_synced: bool,
    pub translation_needs_unlock: bool,
    pub translation_cleared_from_remote: bool,
    pub translation_unlocked_secrets: Option<TranslationSecrets>,
}

/// Derives the automatic E2EE passphrase for translation secrets from the active cloud sync credential.
pub fn cloud_sync_passphrase(cfg: &WebDavConfig) -> Option<String> {
    let secret = if cfg.backend.trim().eq_ignore_ascii_case("s3") {
        cfg.s3_secret_key.trim()
    } else {
        cfg.password.trim()
    };
    if !secret.is_empty() {
        return Some(secret.to_string());
    }
    let server = cfg.server_url.trim();
    if !server.is_empty() {
        return Some(format!("{server}::{}", cfg.username.trim()));
    }
    None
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
const MAX_STATE_WORKERS: usize = 6;
const MAX_COVER_WORKERS: usize = 6;
const MAX_UPLOAD_WORKERS: usize = 3;

/// Per-book mutex registry so single-book state syncs run concurrently with library uploads
/// while serializing state operations targeting the same `book_id`.
#[derive(Default)]
pub struct BookStateLocks {
    inner: Mutex<HashMap<String, Weak<Mutex<()>>>>,
}

impl BookStateLocks {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn lock_for(&self, book_id: &str) -> Arc<Mutex<()>> {
        let mut map = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(existing) = map.get(book_id).and_then(Weak::upgrade) {
            return existing;
        }
        if map.len() > 64 {
            map.retain(|_, w| w.strong_count() > 0);
        }
        let mutex = Arc::new(Mutex::new(()));
        map.insert(book_id.to_string(), Arc::downgrade(&mutex));
        mutex
    }
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct CachedIndexMeta {
    #[serde(default)]
    etag: Option<String>,
    #[serde(default)]
    index: RemoteIndex,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct CachedStateEntry {
    etag: String,
    local_sig: u64,
    #[serde(default)]
    remote: Option<RemoteState>,
}

fn is_backend_configured(cfg: &WebDavConfig) -> bool {
    if cfg.backend.trim().eq_ignore_ascii_case("s3") {
        !cfg.s3_endpoint.trim().is_empty()
            && !cfg.s3_access_key.trim().is_empty()
            && !cfg.s3_secret_key.is_empty()
    } else {
        !cfg.server_url.trim().is_empty()
    }
}

fn state_cache_entry_changed(old: Option<&CachedStateEntry>, new: &CachedStateEntry) -> bool {
    old.map(|old| {
        old.etag != new.etag
            || old.local_sig != new.local_sig
            || old.remote.is_none() != new.remote.is_none()
    })
    .unwrap_or(true)
}

fn cache_scope_id(cfg: &WebDavConfig, base: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(cfg.backend.trim().to_ascii_lowercase().as_bytes());
    hasher.update(b"|");
    hasher.update(cfg.server_url.trim().as_bytes());
    hasher.update(b"|");
    hasher.update(cfg.s3_endpoint.trim().as_bytes());
    hasher.update(b"|");
    hasher.update(reader_model::sync::effective_s3_bucket(&cfg.s3_bucket).as_bytes());
    hasher.update(b"|");
    hasher.update(base.as_bytes());
    let digest = hasher.finalize();
    digest[..8].iter().map(|b| format!("{b:02x}")).collect()
}

fn load_index_cache(storage: &Storage, scope: &str) -> Option<CachedIndexMeta> {
    let key = format!("webdav.index_cache.{scope}");
    let raw = storage.get_sync_kv(&key).ok().flatten()?;
    serde_json::from_str(&raw).ok()
}

fn save_index_cache(storage: &Storage, scope: &str, etag: Option<String>, index: &RemoteIndex) {
    let key = format!("webdav.index_cache.{scope}");
    let payload = CachedIndexMeta {
        etag,
        index: index.clone(),
    };
    if let Ok(json) = serde_json::to_string(&payload) {
        let _ = storage.set_sync_kv(&key, &json);
    }
}

fn book_state_cache_key(scope: &str, book_id: &str) -> String {
    format!("webdav.state_cache.{scope}.{book_id}")
}

fn load_book_state_cache(
    storage: &Storage,
    scope: &str,
    book_id: &str,
) -> Option<CachedStateEntry> {
    let key = book_state_cache_key(scope, book_id);
    storage
        .get_sync_kv(&key)
        .ok()
        .flatten()
        .and_then(|raw| serde_json::from_str(&raw).ok())
}

fn save_book_state_cache(
    storage: &Storage,
    scope: &str,
    book_id: &str,
    entry: Option<&CachedStateEntry>,
) {
    let key = book_state_cache_key(scope, book_id);
    match entry {
        Some(e) => {
            if let Ok(json) = serde_json::to_string(e) {
                let _ = storage.set_sync_kv(&key, &json);
            }
        }
        None => {
            let _ = storage.set_sync_kv(&key, "");
        }
    }
}

#[derive(Debug, Clone, Copy)]
enum RemoteStateHint<'a> {
    Unknown,
    Missing,
    Exists { etag: Option<&'a str> },
}

fn normalize_etag_opaque(raw: &str) -> &str {
    let trimmed = raw.trim();
    let without_weak = trimmed
        .strip_prefix("W/")
        .or_else(|| trimmed.strip_prefix("w/"))
        .unwrap_or(trimmed)
        .trim();
    without_weak.trim_matches('"')
}

fn etags_match(a: &str, b: &str) -> bool {
    let norm_a = normalize_etag_opaque(a);
    let norm_b = normalize_etag_opaque(b);
    !norm_a.is_empty() && norm_a == norm_b
}

fn has_local_syncable_state(
    storage: &Storage,
    cfg: &WebDavConfig,
    book_id: &str,
) -> ReaderResult<bool> {
    if storage.get_book_tts_rate(book_id)?.is_some()
        || storage.get_book_chinese_conversion(book_id)?.is_some()
        || storage.get_book_translation_lang(book_id)?.is_some()
    {
        return Ok(true);
    }
    let (crop_paginated, crop_scrolled) = storage.get_book_pdf_crops(book_id)?;
    if crop_paginated.is_some() || crop_scrolled.is_some() {
        return Ok(true);
    }
    if cfg.sync_progress && storage.get_progress(book_id)?.is_some() {
        return Ok(true);
    }
    if cfg.sync_notes || cfg.sync_bookmarks {
        for n in storage.list_notes(book_id, true)? {
            let include = match n.note_type {
                NoteType::Bookmark => cfg.sync_bookmarks,
                _ => cfg.sync_notes,
            };
            if include {
                return Ok(true);
            }
        }
    }
    Ok(cfg.sync_vocabulary && !storage.vocab_entries_for_book(book_id, true)?.is_empty())
}

fn persist_book_state_cache_update(
    storage: &Storage,
    scope: &str,
    book_id: &str,
    old_entry: Option<&CachedStateEntry>,
    new_entry: Option<&CachedStateEntry>,
) {
    match new_entry {
        Some(entry) => {
            if state_cache_entry_changed(old_entry, entry) {
                save_book_state_cache(storage, scope, book_id, Some(entry));
            }
        }
        None if old_entry.is_some() => save_book_state_cache(storage, scope, book_id, None),
        None => {}
    }
}

fn fnv1a_step(h: &mut u64, bytes: &[u8]) {
    for &b in bytes {
        *h ^= u64::from(b);
        *h = h.wrapping_mul(0x100000001b3);
    }
    *h ^= 0xff;
    *h = h.wrapping_mul(0x100000001b3);
}

fn compute_local_state_sig(
    storage: &Storage,
    cfg: &WebDavConfig,
    book_id: &str,
) -> ReaderResult<u64> {
    let mut h: u64 = 0xcbf29ce484222325;
    fnv1a_step(
        &mut h,
        &[
            u8::from(cfg.sync_progress),
            u8::from(cfg.sync_notes),
            u8::from(cfg.sync_bookmarks),
            u8::from(cfg.sync_vocabulary),
            match cfg.conflict_policy {
                ConflictPolicy::Prompt => 0,
                ConflictPolicy::Silent => 1,
                ConflictPolicy::Send => 2,
                ConflictPolicy::Receive => 3,
            },
        ],
    );
    if cfg.sync_progress {
        if let Some(p) = storage.get_progress(book_id)? {
            fnv1a_step(&mut h, &p.updated_at.to_le_bytes());
            fnv1a_step(&mut h, &p.fraction.to_bits().to_le_bytes());
            fnv1a_step(&mut h, &p.section_index.to_le_bytes());
            fnv1a_step(&mut h, p.locator.as_bytes());
        } else {
            fnv1a_step(&mut h, b"no-progress");
        }
    }
    if cfg.sync_notes || cfg.sync_bookmarks {
        let mut notes = storage.list_notes(book_id, true)?;
        notes.sort_by(|a, b| a.note_id.cmp(&b.note_id));
        for n in notes {
            let include = match n.note_type {
                NoteType::Bookmark => cfg.sync_bookmarks,
                _ => cfg.sync_notes,
            };
            if !include {
                continue;
            }
            fnv1a_step(&mut h, n.note_id.as_bytes());
            fnv1a_step(&mut h, &n.updated_at.to_le_bytes());
            fnv1a_step(&mut h, &n.deleted_at.unwrap_or(-1).to_le_bytes());
            fnv1a_step(&mut h, &n.section_index.to_le_bytes());
            fnv1a_step(&mut h, n.locator.as_bytes());
            fnv1a_step(&mut h, n.quote_text.as_deref().unwrap_or("").as_bytes());
            fnv1a_step(&mut h, n.note_text.as_deref().unwrap_or("").as_bytes());
        }
    }
    if cfg.sync_vocabulary {
        let mut vocab = storage.vocab_entries_for_book(book_id, true)?;
        vocab.sort_by(|a, b| a.entry_id.cmp(&b.entry_id));
        for v in vocab {
            fnv1a_step(&mut h, b"vocab");
            fnv1a_step(&mut h, v.entry_id.as_bytes());
            fnv1a_step(&mut h, v.lemma.as_bytes());
            fnv1a_step(&mut h, v.word_form.as_bytes());
            fnv1a_step(&mut h, &v.section_index.to_le_bytes());
            fnv1a_step(&mut h, v.locator.as_bytes());
            fnv1a_step(&mut h, v.sentence.as_bytes());
            fnv1a_step(&mut h, &v.created_at.to_le_bytes());
            fnv1a_step(&mut h, &v.updated_at.to_le_bytes());
            fnv1a_step(&mut h, &v.deleted_at.unwrap_or(-1).to_le_bytes());
        }
    }
    if let Some((rate, updated_at)) = storage.get_book_tts_rate(book_id)? {
        fnv1a_step(&mut h, &updated_at.to_le_bytes());
        fnv1a_step(&mut h, &rate.to_bits().to_le_bytes());
    }
    if let Some((mode, updated_at)) = storage.get_book_chinese_conversion(book_id)? {
        fnv1a_step(&mut h, b"zh-conv");
        fnv1a_step(&mut h, &updated_at.to_le_bytes());
        fnv1a_step(&mut h, mode.as_str().as_bytes());
    } else {
        fnv1a_step(&mut h, b"no-zh-conv");
    }
    if let Some((lang, updated_at)) = storage.get_book_translation_lang(book_id)? {
        fnv1a_step(&mut h, b"trans-lang");
        fnv1a_step(&mut h, &updated_at.to_le_bytes());
        fnv1a_step(&mut h, lang.as_bytes());
    } else {
        fnv1a_step(&mut h, b"no-trans-lang");
    }
    let (crop_paginated, crop_scrolled) = storage.get_book_pdf_crops(book_id)?;
    if let Some((crop, updated_at)) = crop_paginated {
        fnv1a_step(&mut h, b"pdf-crop-p");
        fnv1a_step(&mut h, &updated_at.to_le_bytes());
        for edge in crop.quantized_edges() {
            fnv1a_step(&mut h, &edge.to_le_bytes());
        }
    } else {
        fnv1a_step(&mut h, b"no-pdf-crop-p");
    }
    if let Some((crop, updated_at)) = crop_scrolled {
        fnv1a_step(&mut h, b"pdf-crop-s");
        fnv1a_step(&mut h, &updated_at.to_le_bytes());
        for edge in crop.quantized_edges() {
            fnv1a_step(&mut h, &edge.to_le_bytes());
        }
    } else {
        fnv1a_step(&mut h, b"no-pdf-crop-s");
    }
    Ok(h)
}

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

/// Trims every lemma back to three live sources after a merge.
///
/// This is a cross-book rule, so it runs once all books have been merged
/// rather than inside the parallel workers. Returns the distinct book ids that
/// lost an entry, so the caller can re-upload their state.
fn enforce_vocab_limits(storage: &Storage) -> ReaderResult<Vec<String>> {
    let lemmas = storage.vocab_lemmas()?;
    if lemmas.is_empty() {
        return Ok(Vec::new());
    }
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    let mut affected: Vec<String> = Vec::new();
    for lemma in lemmas {
        for (_, book_id) in storage.vocab_enforce_lemma_limit(&lemma, now)? {
            if !affected.contains(&book_id) {
                affected.push(book_id);
            }
        }
    }
    Ok(affected)
}

/// Last-writer-wins merge for vocabulary sources, mirroring [`merge_notes`].
///
/// Returns `(merged, local_changed, remote_changed)`. Soft-deleted rows are
/// carried through so deletions propagate to other devices.
fn merge_vocab_entries(
    local: &[VocabEntry],
    remote: &[VocabEntry],
) -> (Vec<VocabEntry>, bool, bool) {
    let mut map: HashMap<String, VocabEntry> = HashMap::new();
    let mut local_changed = false;
    let mut remote_changed = false;
    let local_ids: HashMap<&str, &VocabEntry> =
        local.iter().map(|e| (e.entry_id.as_str(), e)).collect();
    let remote_ids: HashMap<&str, &VocabEntry> =
        remote.iter().map(|e| (e.entry_id.as_str(), e)).collect();

    for e in local {
        map.insert(e.entry_id.clone(), e.clone());
    }
    for r in remote {
        match local_ids.get(r.entry_id.as_str()) {
            None => {
                map.insert(r.entry_id.clone(), r.clone());
                local_changed = true;
            }
            Some(l) => {
                if r.updated_at > l.updated_at {
                    map.insert(r.entry_id.clone(), r.clone());
                    local_changed = true;
                } else if r.updated_at < l.updated_at {
                    remote_changed = true;
                }
            }
        }
    }
    for l in local {
        if !remote_ids.contains_key(l.entry_id.as_str()) {
            remote_changed = true;
        }
    }

    let mut merged: Vec<VocabEntry> = map.into_values().collect();
    merged.sort_by(|a, b| a.entry_id.cmp(&b.entry_id));
    (merged, local_changed, remote_changed)
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct RemoteVocabStatus {
    #[serde(default)]
    words: Vec<VocabWordStatus>,
}

/// Last-writer-wins merge for word-level mastery status.
fn merge_vocab_word_statuses(
    local: &[VocabWordStatus],
    remote: &[VocabWordStatus],
) -> (Vec<VocabWordStatus>, bool, bool) {
    let mut map: HashMap<String, VocabWordStatus> = HashMap::new();
    let mut local_changed = false;
    let mut remote_changed = false;
    let local_map: HashMap<&str, &VocabWordStatus> =
        local.iter().map(|s| (s.lemma.as_str(), s)).collect();
    let remote_map: HashMap<&str, &VocabWordStatus> =
        remote.iter().map(|s| (s.lemma.as_str(), s)).collect();

    for s in local {
        map.insert(s.lemma.clone(), s.clone());
    }
    for r in remote {
        match local_map.get(r.lemma.as_str()) {
            None => {
                map.insert(r.lemma.clone(), r.clone());
                local_changed = true;
            }
            Some(l) => {
                if r.updated_at > l.updated_at
                    || (r.updated_at == l.updated_at
                        && r.mastered_at != l.mastered_at
                        && r.mastered_at.is_some())
                {
                    map.insert(r.lemma.clone(), r.clone());
                    local_changed = true;
                } else if r.updated_at < l.updated_at {
                    remote_changed = true;
                }
            }
        }
    }
    for l in local {
        if !remote_map.contains_key(l.lemma.as_str()) {
            remote_changed = true;
        }
    }

    let mut merged: Vec<VocabWordStatus> = map.into_values().collect();
    merged.sort_by(|a, b| a.lemma.cmp(&b.lemma));
    (merged, local_changed, remote_changed)
}

fn sync_vocab_word_statuses(
    storage: &Storage,
    client: &RemoteClient,
    base: &str,
) -> ReaderResult<()> {
    let path = format!("{base}/vocab_status.json");
    let local = storage.vocab_list_word_statuses()?;
    let (had_remote, remote) = match client.get_opt(&path)? {
        Some(bytes) => {
            let parsed: RemoteVocabStatus = serde_json::from_slice(&bytes)
                .map_err(|e| ReaderError::Sync(format!("invalid vocab_status.json: {e}")))?;
            (true, parsed.words)
        }
        None => (false, Vec::new()),
    };

    if !had_remote && !local.iter().any(|w| w.mastered_at.is_some()) {
        return Ok(());
    }

    let (merged, local_changed, remote_changed) = merge_vocab_word_statuses(&local, &remote);
    if local_changed {
        for status in &merged {
            storage.vocab_upsert_word_status(status)?;
        }
    }
    if remote_changed || (!had_remote && merged.iter().any(|w| w.mastered_at.is_some())) {
        let payload = RemoteVocabStatus { words: merged };
        let bytes = serde_json::to_vec(&payload)
            .map_err(|e| ReaderError::Sync(format!("encode vocab_status.json: {e}")))?;
        let _ = client.put_with_etag(&path, bytes)?;
    }
    Ok(())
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
    let mut paths = Vec::with_capacity(5);
    if let Some(fmt) = known_format {
        paths.push(format!("{dir}/{book_id}.{}", ext_of(fmt)));
    } else {
        for ext in ["epub", "txt", "pdf"] {
            paths.push(format!("{dir}/{book_id}.{ext}"));
        }
    }
    paths.push(format!("{dir}/cover.jpg"));
    paths.push(format!("{dir}/state.json"));
    let results = run_bounded(&paths, paths.len().min(4), |p| client.delete(p));
    for res in results {
        res?;
    }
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
    delete_remote_book_with_client(storage, cfg, &client, book_id)
}

pub fn delete_remote_book_with_client(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &RemoteClient,
    book_id: &str,
) -> ReaderResult<()> {
    delete_remote_book_with_locks(storage, cfg, client, book_id, None)
}

pub fn delete_remote_book_with_locks(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &RemoteClient,
    book_id: &str,
    state_locks: Option<&BookStateLocks>,
) -> ReaderResult<()> {
    let book_mutex = state_locks.map(|l| l.lock_for(book_id));
    let _book_guard = book_mutex
        .as_ref()
        .map(|m| m.lock().unwrap_or_else(|e| e.into_inner()));
    let base = build_sync_base_path(cfg);
    let scope = cache_scope_id(cfg, &base);
    let index_path = format!("{base}/index.json");
    let cached_index = load_index_cache(storage, &scope);
    let mut index = match client.get_if_none_match(
        &index_path,
        cached_index.as_ref().and_then(|c| c.etag.as_deref()),
    )? {
        ConditionalGet::NotModified => Some(
            cached_index
                .expect("etag only sent when cache exists")
                .index,
        ),
        ConditionalGet::Found { bytes, .. } => Some(parse_remote_index(&bytes)?),
        ConditionalGet::NotFound => None,
    };

    let local_fmt = storage.get_book(book_id)?.map(|b| b.format);
    let remote_fmt = index
        .as_ref()
        .and_then(|idx| idx.books.iter().find(|e| e.book_id == book_id))
        .map(|e| e.format);
    let known_fmt = local_fmt.or(remote_fmt);

    delete_remote_book_files(client, &base, book_id, known_fmt)?;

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
            let new_etag = client.put_with_etag(&index_path, serde_json::to_vec(idx)?)?;
            save_index_cache(storage, &scope, new_etag, idx);
        }
    }

    if load_book_state_cache(storage, &scope, book_id).is_some() {
        save_book_state_cache(storage, &scope, book_id, None);
    }
    remove_pending_cloud_delete(storage, book_id)?;
    let _ = remove_pending_cloud_state_reset(storage, book_id);
    Ok(())
}

pub fn browse(cfg: &WebDavConfig, path: &str) -> ReaderResult<Vec<WebDavEntry>> {
    let client = RemoteClient::new(cfg)?;
    browse_with_client(&client, path)
}

pub fn browse_with_client(client: &RemoteClient, path: &str) -> ReaderResult<Vec<WebDavEntry>> {
    client.list(path)
}

pub fn download_to(cfg: &WebDavConfig, remote_path: &str, dest: &Path) -> ReaderResult<u64> {
    let client = RemoteClient::new(cfg)?;
    download_to_with_client(&client, remote_path, dest)
}

fn stream_to_part_file<F>(
    client: &RemoteClient,
    remote_path: &str,
    part_dest: &Path,
    cancel: &AtomicBool,
    mut on_progress: F,
) -> ReaderResult<u64>
where
    F: FnMut(u64, Option<u64>),
{
    let mut last_err = None;
    for attempt in 0..=crate::retry::MAX_RETRIES {
        if cancel.load(std::sync::atomic::Ordering::Relaxed) {
            let _ = std::fs::remove_file(part_dest);
            return Err(ReaderError::Cancelled);
        }
        match client.get_range_to_part_file(remote_path, part_dest, cancel, &mut on_progress) {
            Ok(written) => return Ok(written),
            Err(err @ ReaderError::Network(_)) if attempt < crate::retry::MAX_RETRIES => {
                last_err = Some(err);
                let delay = std::time::Duration::from_millis(
                    crate::retry::BACKOFF_MS[attempt.min(crate::retry::BACKOFF_MS.len() - 1)],
                );
                std::thread::sleep(delay);
            }
            Err(err) => {
                let _ = std::fs::remove_file(part_dest);
                return Err(err);
            }
        }
    }
    let _ = std::fs::remove_file(part_dest);
    Err(last_err.unwrap_or_else(|| ReaderError::Network("download failed".to_string())))
}

pub fn download_to_with_client(
    client: &RemoteClient,
    remote_path: &str,
    dest: &Path,
) -> ReaderResult<u64> {
    if let Some(parent) = dest.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let part_dest = PathBuf::from(format!("{}.part", dest.to_string_lossy()));
    let _ = std::fs::remove_file(&part_dest);
    let cancel = AtomicBool::new(false);
    let written = stream_to_part_file(client, remote_path, &part_dest, &cancel, |_, _| {})?;
    if dest.exists() {
        let _ = std::fs::remove_file(dest);
    }
    std::fs::rename(&part_dest, dest)?;
    Ok(written)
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
/// and cooperative cancellation, streaming directly to a temporary `.part` file.
pub fn download_book_with_progress_cancellable<F>(
    storage: &Storage,
    cfg: &WebDavConfig,
    book_id: &str,
    books_dir: &Path,
    cancel: &AtomicBool,
    on_progress: F,
) -> ReaderResult<PathBuf>
where
    F: FnMut(u64, Option<u64>),
{
    let client = RemoteClient::new(cfg)?;
    download_book_with_client(
        storage,
        cfg,
        &client,
        book_id,
        books_dir,
        cancel,
        on_progress,
    )
}

pub fn download_book_with_client<F>(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &RemoteClient,
    book_id: &str,
    books_dir: &Path,
    cancel: &AtomicBool,
    on_progress: F,
) -> ReaderResult<PathBuf>
where
    F: FnMut(u64, Option<u64>),
{
    let mut book = storage
        .get_book(book_id)?
        .ok_or_else(|| ReaderError::NotFound(book_id.to_string()))?;
    let base = build_sync_base_path(cfg);
    let ext = ext_of(book.format);
    std::fs::create_dir_all(books_dir)?;
    let dest = books_dir.join(format!("{book_id}.{ext}"));
    let part_dest = books_dir.join(format!("{book_id}.{ext}.part"));
    let _ = std::fs::remove_file(&part_dest);

    stream_to_part_file(
        client,
        &format!("{}/{book_id}.{ext}", book_dir(&base, book_id)),
        &part_dest,
        cancel,
        on_progress,
    )?;
    if dest.exists() {
        let _ = std::fs::remove_file(&dest);
    }
    std::fs::rename(&part_dest, &dest)?;

    let data_dir = books_dir.parent().unwrap_or(books_dir);
    let missing_local_cover = book
        .cover_path
        .as_deref()
        .map(|p| !resolve_path(data_dir, p).is_file())
        .unwrap_or(true);
    if book.cover_sha256.is_some() && missing_local_cover {
        if let Ok(Some(cover)) = client.get_opt(&format!("{}/cover.jpg", book_dir(&base, book_id)))
        {
            if let Some(cp) = save_cover_to_disk(data_dir, book_id, &cover) {
                if let Ok(sha) = compute_file_sha256(Path::new(&cp)) {
                    book.cover_sha256 = Some(sha);
                }
                book.cover_path = Some(cp);
            }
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
    resolve_conflict_with_client(storage, cfg, &client, book_id, use_remote)
}

pub fn resolve_conflict_with_client(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &RemoteClient,
    book_id: &str,
    use_remote: bool,
) -> ReaderResult<()> {
    resolve_conflict_with_locks(storage, cfg, client, book_id, use_remote, None)
}

pub fn resolve_conflict_with_locks(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &RemoteClient,
    book_id: &str,
    use_remote: bool,
    state_locks: Option<&BookStateLocks>,
) -> ReaderResult<()> {
    let book_mutex = state_locks.map(|l| l.lock_for(book_id));
    let _book_guard = book_mutex
        .as_ref()
        .map(|m| m.lock().unwrap_or_else(|e| e.into_inner()));
    let base = build_sync_base_path(cfg);
    let scope = cache_scope_id(cfg, &base);
    let path = format!("{}/state.json", book_dir(&base, book_id));
    let mut state_etag: Option<String> = None;
    let mut state: RemoteState = match client.get_if_none_match(&path, None)? {
        ConditionalGet::Found { bytes, etag } => {
            state_etag = etag;
            serde_json::from_slice(&bytes).unwrap_or_default()
        }
        ConditionalGet::NotFound | ConditionalGet::NotModified => RemoteState::default(),
    };
    if use_remote {
        if let Some(ref r) = state.progress {
            storage.upsert_progress(r)?;
        }
    } else {
        state.progress = storage.get_progress(book_id)?;
        state_etag = client.put_with_etag(&path, serde_json::to_vec(&state)?)?;
    }
    if let Some(etag) = state_etag {
        let local_sig = compute_local_state_sig(storage, cfg, book_id)?;
        save_book_state_cache(
            storage,
            &scope,
            book_id,
            Some(&CachedStateEntry {
                etag,
                local_sig,
                remote: Some(state),
            }),
        );
    } else {
        save_book_state_cache(storage, &scope, book_id, None);
    }
    Ok(())
}

pub fn sync_all(
    storage: &Storage,
    cfg: &WebDavConfig,
    data_dir: &Path,
) -> ReaderResult<SyncOutcome> {
    let client = RemoteClient::new(cfg)?;
    sync_all_with_client(storage, cfg, &client, data_dir)
}

/// Sync only library index, metadata, covers, book files, pending deletes, and pending state
/// resets without scanning per-book `state.json` files.
pub fn sync_library_changes(
    storage: &Storage,
    cfg: &WebDavConfig,
    data_dir: &Path,
) -> ReaderResult<SyncOutcome> {
    let client = RemoteClient::new(cfg)?;
    sync_library_changes_with_client(storage, cfg, &client, data_dir)
}

fn run_bounded<T, R, F>(items: &[T], max_workers: usize, f: F) -> Vec<R>
where
    T: Sync,
    R: Send,
    F: Fn(&T) -> R + Sync,
{
    if items.is_empty() {
        return Vec::new();
    }
    let workers = max_workers.max(1).min(items.len());
    if workers == 1 {
        return items.iter().map(f).collect();
    }
    let next = AtomicUsize::new(0);
    let mut results: Vec<Option<R>> = (0..items.len()).map(|_| None).collect();
    std::thread::scope(|s| {
        let mut handles = Vec::with_capacity(workers);
        for _ in 0..workers {
            let next_ref = &next;
            let f_ref = &f;
            handles.push(s.spawn(move || {
                let mut local = Vec::new();
                loop {
                    let idx = next_ref.fetch_add(1, Ordering::Relaxed);
                    if idx >= items.len() {
                        break;
                    }
                    local.push((idx, f_ref(&items[idx])));
                }
                local
            }));
        }
        for h in handles {
            if let Ok(chunk) = h.join() {
                for (idx, val) in chunk {
                    results[idx] = Some(val);
                }
            }
        }
    });
    results
        .into_iter()
        .map(|r| r.expect("every item processed"))
        .collect()
}

pub fn sync_all_with_client(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &RemoteClient,
    data_dir: &Path,
) -> ReaderResult<SyncOutcome> {
    sync_with_options(storage, cfg, client, data_dir, true, None, None)
}

pub fn sync_all_with_locks(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &RemoteClient,
    data_dir: &Path,
    state_locks: &BookStateLocks,
) -> ReaderResult<SyncOutcome> {
    sync_with_options(
        storage,
        cfg,
        client,
        data_dir,
        true,
        Some(state_locks),
        None,
    )
}

pub fn sync_all_with_translation(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &RemoteClient,
    data_dir: &Path,
    state_locks: &BookStateLocks,
    translation_ctx: Option<(&TranslationSecrets, &str, &str)>,
) -> ReaderResult<SyncOutcome> {
    sync_with_options(
        storage,
        cfg,
        client,
        data_dir,
        true,
        Some(state_locks),
        translation_ctx,
    )
}

pub fn sync_library_changes_with_client(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &RemoteClient,
    data_dir: &Path,
) -> ReaderResult<SyncOutcome> {
    sync_with_options(storage, cfg, client, data_dir, false, None, None)
}

pub fn sync_library_changes_with_locks(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &RemoteClient,
    data_dir: &Path,
    state_locks: &BookStateLocks,
) -> ReaderResult<SyncOutcome> {
    sync_with_options(
        storage,
        cfg,
        client,
        data_dir,
        false,
        Some(state_locks),
        None,
    )
}

pub fn sync_library_changes_with_translation(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &RemoteClient,
    data_dir: &Path,
    state_locks: &BookStateLocks,
    translation_ctx: Option<(&TranslationSecrets, &str, &str)>,
) -> ReaderResult<SyncOutcome> {
    sync_with_options(
        storage,
        cfg,
        client,
        data_dir,
        false,
        Some(state_locks),
        translation_ctx,
    )
}

pub fn sync_translation_config(
    storage: &Storage,
    cfg: &WebDavConfig,
    secrets: Option<&TranslationSecrets>,
    sync_key_b64: Option<&str>,
    sync_salt_b64: Option<&str>,
) -> ReaderResult<SyncOutcome> {
    let client = RemoteClient::new(cfg)?;
    sync_translation_config_with_client(storage, cfg, &client, secrets, sync_key_b64, sync_salt_b64)
}

pub fn sync_translation_config_with_client(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &RemoteClient,
    secrets: Option<&TranslationSecrets>,
    sync_key_b64: Option<&str>,
    sync_salt_b64: Option<&str>,
) -> ReaderResult<SyncOutcome> {
    let mut out = SyncOutcome::default();
    if !cfg.enabled || !is_backend_configured(cfg) {
        return Ok(out);
    }
    let base = build_sync_base_path(cfg);
    let cloud_pass = cloud_sync_passphrase(cfg);
    let res = crate::translation::sync_translation_config_with_client(
        storage,
        client,
        &base,
        secrets,
        sync_key_b64,
        sync_salt_b64,
        cloud_pass.as_deref(),
    )?;
    out.translation_config_synced = res.synced;
    out.translation_needs_unlock = res.needs_unlock;
    out.translation_cleared_from_remote = res.cleared_from_remote;
    out.translation_unlocked_secrets = res.auto_decrypted.map(|(s, _, _)| s);
    Ok(out)
}

fn sync_with_options(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &RemoteClient,
    data_dir: &Path,
    include_states: bool,
    state_locks: Option<&BookStateLocks>,
    translation_ctx: Option<(&TranslationSecrets, &str, &str)>,
) -> ReaderResult<SyncOutcome> {
    let base = build_sync_base_path(cfg);
    let scope = cache_scope_id(cfg, &base);
    let cached_index = load_index_cache(storage, &scope);
    let had_cached_index = cached_index.is_some();

    let mut out = SyncOutcome::default();
    let index_path = format!("{base}/index.json");
    let mut index_was_not_modified = false;
    let (had_remote_index, mut index, mut index_etag) = match client.get_if_none_match(
        &index_path,
        cached_index.as_ref().and_then(|c| c.etag.as_deref()),
    )? {
        ConditionalGet::NotModified => {
            index_was_not_modified = true;
            let cached = cached_index.expect("etag only sent when cache exists");
            (true, cached.index, cached.etag)
        }
        ConditionalGet::Found { bytes, etag } => (true, parse_remote_index(&bytes)?, etag),
        ConditionalGet::NotFound => {
            client.mkcol_all(&format!("{base}/books"))?;
            (false, RemoteIndex::default(), None)
        }
    };
    let mut index_dirty = !had_remote_index;
    let mut pending_deletes: HashSet<String> =
        list_pending_cloud_deletes(storage)?.into_iter().collect();
    let mut completed_cloud_deletes: Vec<String> = Vec::new();
    let pending_state_resets: HashSet<String> = list_pending_cloud_state_resets(storage)?
        .into_iter()
        .collect();

    let locals = storage.list_books(&LibraryQuery {
        include_deleted: true,
        // Site books must be visible here so the state pass syncs their
        // `books/<id>/state.json`. Every library surface keeps the default
        // (`false`) and therefore never sees them.
        include_web_sites: true,
        ..Default::default()
    })?;
    let mut local_map: HashMap<String, Book> =
        locals.into_iter().map(|b| (b.book_id.clone(), b)).collect();

    struct CoverDownloadTask {
        book_id: String,
        remote_cover_sha256: Option<String>,
    }
    let mut cover_tasks: Vec<CoverDownloadTask> = Vec::new();

    // ---- index merge ----
    // Drop any site book that leaked into the remote index (an older build or a
    // manual write). Leaving it there would make `book_from_entry` re-create it
    // as an ordinary book below, losing `group_name` and surfacing it on the
    // shelf of every device that trusts the index.
    let leaked_web_ids: Vec<String> = index
        .books
        .iter()
        .filter(|e| e.book_id.starts_with(WEB_BOOK_PREFIX))
        .map(|e| e.book_id.clone())
        .collect();
    if !leaked_web_ids.is_empty() {
        index.books.retain(|e| !leaked_web_ids.contains(&e.book_id));
        index_dirty = true;
    }

    let mut remote_pos: HashMap<String, usize> = index
        .books
        .iter()
        .enumerate()
        .map(|(i, e)| (e.book_id.clone(), i))
        .collect();
    let ids: Vec<String> = local_map.keys().cloned().collect();
    for id in &ids {
        let local = local_map.get(id).cloned().expect("present");
        // Site books live only in `books/<id>/state.json`. Pushing them into
        // `index.json` would leak them to old clients and to any device that
        // trusts the index, so they are excluded from the index merge entirely.
        if is_web_site_book(&local) {
            continue;
        }
        match remote_pos.get(id) {
            None => {
                if local.deleted_at.is_some() {
                    if pending_deletes.remove(id) {
                        let _ = remove_pending_cloud_delete(storage, id);
                    }
                    if pending_state_resets.contains(id) {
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
                        match delete_remote_book_files(client, &base, id, Some(local.format)) {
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
                                completed_cloud_deletes.push(id.clone());
                                if pending_state_resets.contains(id) {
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
                        cover_tasks.push(CoverDownloadTask {
                            book_id: b.book_id.clone(),
                            remote_cover_sha256: remote.cover_sha256.clone(),
                        });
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
                let b = book_from_entry(&e);
                storage.upsert_book(&b)?;
                local_map.insert(e.book_id.clone(), b);
                out.result.books_added += 1;
                if e.has_file && e.cover_sha256.is_some() {
                    cover_tasks.push(CoverDownloadTask {
                        book_id: e.book_id.clone(),
                        remote_cover_sha256: e.cover_sha256.clone(),
                    });
                }
            }
        }
    }

    // ---- concurrent cover downloads ----
    if !cover_tasks.is_empty() {
        let downloaded_covers = run_bounded(&cover_tasks, MAX_COVER_WORKERS, |t| {
            let bytes = client
                .get_opt(&format!("{}/cover.jpg", book_dir(&base, &t.book_id)))
                .ok()
                .flatten();
            (t.book_id.clone(), t.remote_cover_sha256.clone(), bytes)
        });
        for (book_id, remote_sha, maybe_bytes) in downloaded_covers {
            let Some(bytes) = maybe_bytes else {
                continue;
            };
            if let Some(cp) = save_cover_to_disk(data_dir, &book_id, &bytes) {
                if let Some(b) = local_map.get_mut(&book_id) {
                    b.cover_path = Some(cp);
                    if let Some(sha) = remote_sha {
                        b.cover_sha256 = Some(sha);
                    }
                    storage.upsert_book(b)?;
                    out.result.covers_synced += 1;
                }
            }
        }
    }

    // ---- priority per-book state sync (concurrent, before large file uploads) ----
    let mut active_books: Vec<Book> = local_map
        .values()
        .filter(|b| b.deleted_at.is_none())
        .cloned()
        .collect();

    // ---- web site book discovery ----
    // A brand-new device may have zero imported books and still want its web
    // vocabulary back, so this must run *before* the `!active_books.is_empty()`
    // gate below. Site books are also invisible to the index merge, so they can
    // only be found by listing the remote `books/` directory. Rows are
    // materialized here — before any `vocab_entries` is written — because
    // `vocab_entries.book_id` is a foreign key.
    //
    // The listing is fetched at most once per sync and shared with the state
    // pass below, which previously issued a second, identical enumeration.
    let web_listing = if include_states && cfg.sync_vocabulary {
        client.list_book_state_etags(&format!("{base}/books"))?
    } else {
        None
    };
    if let Some(listing) = web_listing.as_ref() {
        let now = now_epoch_ms();
        let mut added = false;
        for book_id in listing.keys() {
            if !book_id.starts_with(WEB_BOOK_PREFIX) || local_map.contains_key(book_id) {
                continue;
            }
            let book = web_site_book(book_id, now);
            storage.upsert_book(&book)?;
            local_map.insert(book_id.clone(), book);
            added = true;
            // Deliberately not counted in `books_added`: site books are
            // invisible on every library surface, so reporting them would make
            // the sync log claim "N books added" while the shelf stays empty.
        }
        if added {
            active_books = local_map
                .values()
                .filter(|b| b.deleted_at.is_none())
                .cloned()
                .collect();
        }
    }

    if include_states
        && !active_books.is_empty()
        && (cfg.sync_progress
            || cfg.sync_notes
            || cfg.sync_bookmarks
            || cfg.sync_vocabulary
            || !pending_state_resets.is_empty())
    {
        // Reuse the listing the discovery pass already fetched instead of
        // enumerating twice. This is only valid when the original per-book
        // shortcut would have asked for a listing at all; on smaller shelves
        // the state pass keeps using `RemoteStateHint::Unknown` exactly as
        // before, so existing conditional-GET behaviour is untouched.
        let state_listing = if active_books.len() >= 2
            && (cfg.sync_progress || cfg.sync_notes || cfg.sync_bookmarks || cfg.sync_vocabulary)
        {
            match web_listing.clone() {
                Some(listing) => Some(listing),
                None => client.list_book_state_etags(&format!("{base}/books"))?,
            }
        } else {
            None
        };
        let state_results = run_bounded(&active_books, MAX_STATE_WORKERS, |b| {
            let book_mutex = state_locks.map(|l| l.lock_for(&b.book_id));
            let _book_guard = book_mutex
                .as_ref()
                .map(|m| m.lock().unwrap_or_else(|e| e.into_inner()));
            let reset_remote_state = pending_state_resets.contains(&b.book_id);
            let cached = load_book_state_cache(storage, &scope, &b.book_id);
            let hint = match state_listing.as_ref() {
                None => RemoteStateHint::Unknown,
                Some(map) => match map.get(&b.book_id) {
                    None => RemoteStateHint::Missing,
                    Some(etag) => RemoteStateHint::Exists {
                        etag: etag.as_deref(),
                    },
                },
            };
            if cfg.sync_progress || cfg.sync_notes || cfg.sync_bookmarks || cfg.sync_vocabulary {
                let mut local_out = SyncOutcome::default();
                let res = sync_state_cached(
                    storage,
                    cfg,
                    client,
                    &base,
                    b,
                    reset_remote_state,
                    cached.as_ref(),
                    hint,
                    &mut local_out,
                );
                if let Ok(ref new_entry) = res {
                    persist_book_state_cache_update(
                        storage,
                        &scope,
                        &b.book_id,
                        cached.as_ref(),
                        new_entry.as_ref(),
                    );
                }
                (b.title.clone(), local_out, res.map(|_| ()))
            } else if reset_remote_state {
                let res = if matches!(hint, RemoteStateHint::Missing) {
                    let _ = remove_pending_cloud_state_reset(storage, &b.book_id);
                    Ok(None)
                } else {
                    let state_path = format!("{}/state.json", book_dir(&base, &b.book_id));
                    client.delete(&state_path).map(|()| {
                        let _ = remove_pending_cloud_state_reset(storage, &b.book_id);
                        None
                    })
                };
                if let Ok(ref new_entry) = res {
                    persist_book_state_cache_update(
                        storage,
                        &scope,
                        &b.book_id,
                        cached.as_ref(),
                        new_entry.as_ref(),
                    );
                }
                (b.title.clone(), SyncOutcome::default(), res.map(|_| ()))
            } else {
                (b.title.clone(), SyncOutcome::default(), Ok(()))
            }
        });

        for (title, local_out, res) in state_results {
            out.result.states_uploaded += local_out.result.states_uploaded;
            out.result.states_downloaded += local_out.result.states_downloaded;
            out.conflicts.extend(local_out.conflicts);
            if let Err(err) = res {
                out.result.failures.push(format!("{title}: {err}"));
            }
        }
        // Enforce the cross-book "three sources per word" cap only after every
        // book merged, then re-upload the books whose entries were trimmed so
        // the deletions reach the remote in this same pass.
        if cfg.sync_vocabulary {
            if let Ok(affected) = enforce_vocab_limits(storage) {
                for book_id in affected {
                    let Some(book) = active_books.iter().find(|b| b.book_id == book_id) else {
                        continue;
                    };
                    let book_mutex = state_locks.map(|l| l.lock_for(&book.book_id));
                    let _book_guard = book_mutex
                        .as_ref()
                        .map(|m| m.lock().unwrap_or_else(|e| e.into_inner()));
                    let cached = load_book_state_cache(storage, &scope, &book.book_id);
                    let mut local_out = SyncOutcome::default();
                    let res = sync_state_cached(
                        storage,
                        cfg,
                        client,
                        &base,
                        book,
                        false,
                        cached.as_ref(),
                        RemoteStateHint::Unknown,
                        &mut local_out,
                    );
                    if let Ok(ref new_entry) = res {
                        persist_book_state_cache_update(
                            storage,
                            &scope,
                            &book.book_id,
                            cached.as_ref(),
                            new_entry.as_ref(),
                        );
                    }
                    out.result.states_uploaded += local_out.result.states_uploaded;
                    if let Err(err) = res {
                        out.result
                            .failures
                            .push(format!("{}: vocab trim {}", book.title, err));
                    }
                }
            }
            if let Err(err) = sync_vocab_word_statuses(storage, client, &base) {
                out.result.failures.push(format!("vocab_status: {err}"));
            }
        }
    } else if !include_states && !pending_state_resets.is_empty() {
        let reset_targets: Vec<(String, String)> = active_books
            .iter()
            .filter(|b| pending_state_resets.contains(&b.book_id))
            .map(|b| (b.book_id.clone(), b.title.clone()))
            .collect();
        let reset_results = run_bounded(&reset_targets, MAX_STATE_WORKERS, |(book_id, title)| {
            let book_mutex = state_locks.map(|l| l.lock_for(book_id));
            let _book_guard = book_mutex
                .as_ref()
                .map(|m| m.lock().unwrap_or_else(|e| e.into_inner()));
            let state_path = format!("{}/state.json", book_dir(&base, book_id));
            let res = client.delete(&state_path).map(|()| {
                let _ = remove_pending_cloud_state_reset(storage, book_id);
                if load_book_state_cache(storage, &scope, book_id).is_some() {
                    save_book_state_cache(storage, &scope, book_id, None);
                }
            });
            (title.clone(), res)
        });
        for (title, res) in reset_results {
            if let Err(err) = res {
                out.result.failures.push(format!("{title}: {err}"));
            }
        }
    }

    // ---- concurrent streaming file / cover upload ----
    if cfg.sync_books {
        enum UploadKind {
            FullBook {
                index_pos: usize,
                book_id: String,
                title: String,
                format: BookFormat,
                file_path: PathBuf,
                cover_path: Option<PathBuf>,
                cover_sha256: Option<String>,
            },
            CoverOnly {
                index_pos: usize,
                book_id: String,
                cover_path: PathBuf,
                cover_sha256: String,
            },
        }
        enum UploadOutcome {
            FullBook {
                index_pos: usize,
                book_id: String,
                title: String,
                res: ReaderResult<Option<String>>,
            },
            CoverOnly {
                index_pos: usize,
                cover_sha256: String,
                ok: bool,
            },
        }

        let mut upload_tasks: Vec<UploadKind> = Vec::new();
        for (pos, e) in index.books.iter().enumerate() {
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
                let cover_path = local
                    .cover_path
                    .as_deref()
                    .map(|p| resolve_path(data_dir, p))
                    .filter(|p| p.is_file());
                upload_tasks.push(UploadKind::FullBook {
                    index_pos: pos,
                    book_id: e.book_id.clone(),
                    title: e.title.clone(),
                    format: e.format,
                    file_path: fp,
                    cover_path,
                    cover_sha256: local.cover_sha256.clone(),
                });
            } else if local.cover_sha256.is_some()
                && local.cover_sha256 != e.cover_sha256
                && local.meta_updated_at >= e.meta_updated_at
            {
                if let Some(cp) = local.cover_path.as_deref() {
                    let cp = resolve_path(data_dir, cp);
                    if cp.is_file() {
                        if let Some(sha) = local.cover_sha256.clone() {
                            upload_tasks.push(UploadKind::CoverOnly {
                                index_pos: pos,
                                book_id: e.book_id.clone(),
                                cover_path: cp,
                                cover_sha256: sha,
                            });
                        }
                    }
                }
            }
        }

        if !upload_tasks.is_empty() {
            let upload_results =
                run_bounded(&upload_tasks, MAX_UPLOAD_WORKERS, |task| match task {
                    UploadKind::FullBook {
                        index_pos,
                        book_id,
                        title,
                        format,
                        file_path,
                        cover_path,
                        cover_sha256,
                    } => {
                        let res: ReaderResult<Option<String>> = (|| {
                            let dir = book_dir(&base, book_id);
                            client.put_file(
                                &format!("{dir}/{book_id}.{}", ext_of(*format)),
                                file_path,
                            )?;
                            let mut uploaded_sha = None;
                            if let Some(cp) = cover_path {
                                if client.put_file(&format!("{dir}/cover.jpg"), cp).is_ok() {
                                    uploaded_sha = cover_sha256.clone();
                                }
                            }
                            Ok(uploaded_sha)
                        })();
                        UploadOutcome::FullBook {
                            index_pos: *index_pos,
                            book_id: book_id.clone(),
                            title: title.clone(),
                            res,
                        }
                    }
                    UploadKind::CoverOnly {
                        index_pos,
                        book_id,
                        cover_path,
                        cover_sha256,
                    } => {
                        let dir = book_dir(&base, book_id);
                        let ok = client
                            .put_file(&format!("{dir}/cover.jpg"), cover_path)
                            .is_ok();
                        UploadOutcome::CoverOnly {
                            index_pos: *index_pos,
                            cover_sha256: cover_sha256.clone(),
                            ok,
                        }
                    }
                });

            for outcome in upload_results {
                match outcome {
                    UploadOutcome::FullBook {
                        index_pos,
                        book_id,
                        title,
                        res,
                    } => match res {
                        Ok(uploaded_sha) => {
                            let e = &mut index.books[index_pos];
                            e.has_file = true;
                            if uploaded_sha.is_some() {
                                e.cover_sha256 = uploaded_sha;
                                out.result.covers_synced += 1;
                            }
                            index_dirty = true;
                            out.result.files_uploaded += 1;
                            if let Some(local) = local_map.get(&book_id) {
                                let mut b = local.clone();
                                b.has_file_on_remote = true;
                                storage.upsert_book(&b)?;
                                local_map.insert(book_id, b);
                            }
                        }
                        Err(err) => out.result.failures.push(format!("{title}: {err}")),
                    },
                    UploadOutcome::CoverOnly {
                        index_pos,
                        cover_sha256,
                        ok,
                    } => {
                        if ok {
                            index.books[index_pos].cover_sha256 = Some(cover_sha256);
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

    let (t_secrets, t_key, t_salt) = match translation_ctx {
        Some((s, k, salt)) => (Some(s), Some(k), Some(salt)),
        None => (None, None, None),
    };
    let cloud_pass = cloud_sync_passphrase(cfg);
    match crate::translation::sync_translation_config_with_client(
        storage,
        client,
        &base,
        t_secrets,
        t_key,
        t_salt,
        cloud_pass.as_deref(),
    ) {
        Ok(tres) => {
            out.translation_config_synced = tres.synced;
            out.translation_needs_unlock = tres.needs_unlock;
            out.translation_cleared_from_remote = tres.cleared_from_remote;
            out.translation_unlocked_secrets = tres.auto_decrypted.map(|(s, _, _)| s);
        }
        Err(err) => {
            out.result.failures.push(format!("translation sync: {err}"));
        }
    }

    if index_dirty {
        index_etag = client.put_with_etag(&index_path, serde_json::to_vec(&index)?)?;
        save_index_cache(storage, &scope, index_etag, &index);
    } else if !index_was_not_modified && (!had_cached_index || index_etag.is_some()) {
        save_index_cache(storage, &scope, index_etag, &index);
    }
    for id in completed_cloud_deletes {
        let _ = remove_pending_cloud_delete(storage, &id);
    }
    out.result.total_books = local_map
        .values()
        .filter(|b| b.deleted_at.is_none())
        .count() as u32;

    let log_kind = if include_states {
        "sync ok"
    } else {
        "library sync ok"
    };
    append_log(
        storage,
        &format!(
            "{log_kind}: books={} added={} meta={} up={} down={} files={} failures={}",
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
/// Used when opening/closing a book so progress/notes/bookmarks catch up in 1 HTTP GET
/// without scanning `index.json` or other books.
pub fn sync_book_state(
    storage: &Storage,
    cfg: &WebDavConfig,
    book_id: &str,
) -> ReaderResult<SyncOutcome> {
    if !cfg.enabled || !is_backend_configured(cfg) {
        return Ok(SyncOutcome::default());
    }
    let client = RemoteClient::new(cfg)?;
    sync_book_state_with_client(storage, cfg, &client, book_id)
}

pub fn sync_book_state_with_client(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &RemoteClient,
    book_id: &str,
) -> ReaderResult<SyncOutcome> {
    sync_book_state_with_locks(storage, cfg, client, book_id, None)
}

/// Sync only global vocabulary mastery statuses (`vocab_status.json`).
/// Used when toggling a word's mastered state outside full library sync.
pub fn sync_vocab_status(storage: &Storage, cfg: &WebDavConfig) -> ReaderResult<()> {
    if !cfg.enabled || !cfg.sync_vocabulary || !is_backend_configured(cfg) {
        return Ok(());
    }
    let client = RemoteClient::new(cfg)?;
    sync_vocab_status_with_client(storage, cfg, &client)
}

pub fn sync_vocab_status_with_client(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &RemoteClient,
) -> ReaderResult<()> {
    if !cfg.enabled || !cfg.sync_vocabulary || !is_backend_configured(cfg) {
        return Ok(());
    }
    let base = build_sync_base_path(cfg);
    sync_vocab_word_statuses(storage, client, &base)
}

pub fn sync_book_state_with_locks(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &RemoteClient,
    book_id: &str,
    state_locks: Option<&BookStateLocks>,
) -> ReaderResult<SyncOutcome> {
    let mut out = SyncOutcome::default();
    if !cfg.enabled || !is_backend_configured(cfg) {
        return Ok(out);
    }
    let book_mutex = state_locks.map(|l| l.lock_for(book_id));
    let _book_guard = book_mutex
        .as_ref()
        .map(|m| m.lock().unwrap_or_else(|e| e.into_inner()));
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
    if !(cfg.sync_progress
        || cfg.sync_notes
        || cfg.sync_bookmarks
        || cfg.sync_vocabulary
        || reset_remote_state)
    {
        return Ok(out);
    }

    let base = build_sync_base_path(cfg);
    let scope = cache_scope_id(cfg, &base);
    let cached = load_book_state_cache(storage, &scope, &book.book_id);
    out.result.total_books = 1;

    if cfg.sync_progress || cfg.sync_notes || cfg.sync_bookmarks || cfg.sync_vocabulary {
        let new_entry = sync_state_cached(
            storage,
            cfg,
            client,
            &base,
            &book,
            reset_remote_state,
            cached.as_ref(),
            RemoteStateHint::Unknown,
            &mut out,
        )?;
        persist_book_state_cache_update(
            storage,
            &scope,
            &book.book_id,
            cached.as_ref(),
            new_entry.as_ref(),
        );
    } else if reset_remote_state {
        let state_path = format!("{}/state.json", book_dir(&base, &book.book_id));
        client.delete(&state_path)?;
        let _ = remove_pending_cloud_state_reset(storage, &book.book_id);
        if cached.is_some() {
            save_book_state_cache(storage, &scope, &book.book_id, None);
        }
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

fn fetch_remote_state(
    client: &RemoteClient,
    path: &str,
    book_id: &str,
) -> ReaderResult<(Option<RemoteState>, Option<String>)> {
    match client.get_if_none_match(path, None)? {
        ConditionalGet::Found { bytes, etag } => {
            Ok((Some(parse_remote_state(book_id, &bytes)?), etag))
        }
        ConditionalGet::NotFound | ConditionalGet::NotModified => Ok((None, None)),
    }
}

struct SyncedBookPrefs {
    tts_rate: Option<f64>,
    tts_rate_updated_at: i64,
    chinese_conversion: Option<ChineseConversionMode>,
    chinese_conversion_updated_at: i64,
    pdf_crop_paginated: Option<PdfCropInsets>,
    pdf_crop_paginated_updated_at: i64,
    pdf_crop_scrolled: Option<PdfCropInsets>,
    pdf_crop_scrolled_updated_at: i64,
    translation_lang: Option<String>,
    translation_lang_updated_at: i64,
}

impl SyncedBookPrefs {
    fn has_any(&self) -> bool {
        self.tts_rate.is_some()
            || self.chinese_conversion.is_some()
            || self.pdf_crop_paginated.is_some()
            || self.pdf_crop_scrolled.is_some()
            || self.translation_lang.is_some()
    }
}

#[allow(clippy::too_many_arguments)]
fn merge_pdf_crop(
    storage: &Storage,
    book_id: &str,
    is_scrolled: bool,
    policy: ConflictPolicy,
    local: Option<(PdfCropInsets, i64)>,
    remote_crop: Option<PdfCropInsets>,
    remote_updated_at: i64,
    upload: &mut bool,
    downloaded: &mut bool,
) -> ReaderResult<(Option<PdfCropInsets>, i64)> {
    let mut crop_for_remote = remote_crop.map(PdfCropInsets::clamped);
    let mut ts_for_remote = remote_updated_at;
    match (local, crop_for_remote) {
        (Some((lc, lts)), Some(rc)) => {
            if !lc.approx_eq(rc) {
                let remote_wins = match policy {
                    ConflictPolicy::Send => false,
                    ConflictPolicy::Receive => true,
                    ConflictPolicy::Silent | ConflictPolicy::Prompt => remote_updated_at > lts,
                };
                if remote_wins {
                    storage.save_book_pdf_crop(book_id, is_scrolled, rc, remote_updated_at)?;
                    *downloaded = true;
                } else {
                    crop_for_remote = Some(lc.clamped());
                    ts_for_remote = lts;
                    *upload = true;
                }
            } else if lts > remote_updated_at {
                crop_for_remote = Some(lc.clamped());
                ts_for_remote = lts;
            }
        }
        (Some((lc, lts)), None) => {
            crop_for_remote = Some(lc.clamped());
            ts_for_remote = lts;
            *upload = true;
        }
        (None, Some(rc)) => {
            storage.save_book_pdf_crop(book_id, is_scrolled, rc, remote_updated_at)?;
            *downloaded = true;
        }
        (None, None) => {}
    }
    Ok((crop_for_remote, ts_for_remote))
}

#[allow(clippy::too_many_arguments)]
fn sync_state_cached(
    storage: &Storage,
    cfg: &WebDavConfig,
    client: &RemoteClient,
    base: &str,
    book: &Book,
    reset_remote_state: bool,
    cached: Option<&CachedStateEntry>,
    hint: RemoteStateHint<'_>,
    out: &mut SyncOutcome,
) -> ReaderResult<Option<CachedStateEntry>> {
    if !reset_remote_state
        && matches!(hint, RemoteStateHint::Missing)
        && !has_local_syncable_state(storage, cfg, &book.book_id)?
    {
        return Ok(None);
    }

    let dir = book_dir(base, &book.book_id);
    let path = format!("{dir}/state.json");
    let local_sig_before = compute_local_state_sig(storage, cfg, &book.book_id)?;

    let (remote_opt, mut remote_etag): (Option<RemoteState>, Option<String>) = if reset_remote_state
    {
        if !matches!(hint, RemoteStateHint::Missing) {
            client.delete(&path)?;
        }
        (None, None)
    } else {
        match hint {
            RemoteStateHint::Missing => (None, None),
            RemoteStateHint::Exists {
                etag: Some(listed_etag),
            } => {
                if let Some(c) = cached.filter(|c| etags_match(&c.etag, listed_etag)) {
                    if local_sig_before == c.local_sig {
                        return Ok(Some(c.clone()));
                    }
                    if let Some(cached_remote) = c.remote.clone() {
                        (Some(cached_remote), Some(c.etag.clone()))
                    } else {
                        fetch_remote_state(client, &path, &book.book_id)?
                    }
                } else {
                    fetch_remote_state(client, &path, &book.book_id)?
                }
            }
            RemoteStateHint::Exists { etag: None } | RemoteStateHint::Unknown => {
                match client.get_if_none_match(&path, cached.map(|c| c.etag.as_str()))? {
                    ConditionalGet::NotModified => {
                        let c = cached.expect("etag only sent when cached entry exists");
                        if local_sig_before == c.local_sig {
                            return Ok(Some(c.clone()));
                        }
                        if let Some(cached_remote) = c.remote.clone() {
                            (Some(cached_remote), Some(c.etag.clone()))
                        } else {
                            fetch_remote_state(client, &path, &book.book_id)?
                        }
                    }
                    ConditionalGet::Found { bytes, etag } => {
                        (Some(parse_remote_state(&book.book_id, &bytes)?), etag)
                    }
                    ConditionalGet::NotFound => (None, None),
                }
            }
        }
    };

    let had_remote = remote_opt.is_some();
    let remote = remote_opt.unwrap_or_default();
    let mut upload = false;
    let mut downloaded = false;

    // per-book TTS playback rate
    let mut tts_rate_for_remote = remote.tts_rate.map(|r| {
        if r.is_finite() {
            r.clamp(0.5, 3.0)
        } else {
            1.0
        }
    });
    let mut tts_rate_updated_at_for_remote = remote.tts_rate_updated_at;
    let local_tts = storage.get_book_tts_rate(&book.book_id)?;
    match (local_tts, tts_rate_for_remote) {
        (Some((lr, lts)), Some(rr)) => {
            let rts = remote.tts_rate_updated_at;
            if (lr - rr).abs() > 0.001 {
                let remote_wins = match cfg.conflict_policy {
                    ConflictPolicy::Send => false,
                    ConflictPolicy::Receive => true,
                    ConflictPolicy::Silent | ConflictPolicy::Prompt => rts > lts,
                };
                if remote_wins {
                    storage.save_book_tts_rate(&book.book_id, rr, rts)?;
                    downloaded = true;
                } else {
                    tts_rate_for_remote = Some(lr);
                    tts_rate_updated_at_for_remote = lts;
                    upload = true;
                }
            } else if lts > rts {
                tts_rate_for_remote = Some(lr);
                tts_rate_updated_at_for_remote = lts;
            }
        }
        (Some((lr, lts)), None) => {
            tts_rate_for_remote = Some(lr);
            tts_rate_updated_at_for_remote = lts;
            upload = true;
        }
        (None, Some(rr)) => {
            storage.save_book_tts_rate(&book.book_id, rr, remote.tts_rate_updated_at)?;
            downloaded = true;
        }
        (None, None) => {}
    }

    // per-book Chinese conversion
    let mut chinese_conv_for_remote = remote.chinese_conversion;
    let mut chinese_conv_updated_at_for_remote = remote.chinese_conversion_updated_at;
    let local_conv = storage.get_book_chinese_conversion(&book.book_id)?;
    match (local_conv, chinese_conv_for_remote) {
        (Some((lm, lts)), Some(rm)) => {
            let rts = remote.chinese_conversion_updated_at;
            if lm != rm {
                let remote_wins = match cfg.conflict_policy {
                    ConflictPolicy::Send => false,
                    ConflictPolicy::Receive => true,
                    ConflictPolicy::Silent | ConflictPolicy::Prompt => rts > lts,
                };
                if remote_wins {
                    storage.save_book_chinese_conversion(&book.book_id, rm, rts)?;
                    downloaded = true;
                } else {
                    chinese_conv_for_remote = Some(lm);
                    chinese_conv_updated_at_for_remote = lts;
                    upload = true;
                }
            } else if lts > rts {
                chinese_conv_for_remote = Some(lm);
                chinese_conv_updated_at_for_remote = lts;
            }
        }
        (Some((lm, lts)), None) => {
            chinese_conv_for_remote = Some(lm);
            chinese_conv_updated_at_for_remote = lts;
            upload = true;
        }
        (None, Some(rm)) => {
            storage.save_book_chinese_conversion(
                &book.book_id,
                rm,
                remote.chinese_conversion_updated_at,
            )?;
            downloaded = true;
        }
        (None, None) => {}
    }

    // per-book PDF crop (paginated & scrolled modes)
    let (local_crop_pag, local_crop_scr) = storage.get_book_pdf_crops(&book.book_id)?;
    let (pdf_crop_paginated_for_remote, pdf_crop_paginated_updated_at_for_remote) = merge_pdf_crop(
        storage,
        &book.book_id,
        false,
        cfg.conflict_policy,
        local_crop_pag,
        remote.pdf_crop_paginated,
        remote.pdf_crop_paginated_updated_at,
        &mut upload,
        &mut downloaded,
    )?;
    let (pdf_crop_scrolled_for_remote, pdf_crop_scrolled_updated_at_for_remote) = merge_pdf_crop(
        storage,
        &book.book_id,
        true,
        cfg.conflict_policy,
        local_crop_scr,
        remote.pdf_crop_scrolled,
        remote.pdf_crop_scrolled_updated_at,
        &mut upload,
        &mut downloaded,
    )?;

    // per-book translation target language
    let mut translation_lang_for_remote = remote.translation_lang.clone();
    let mut translation_lang_updated_at_for_remote = remote.translation_lang_updated_at;
    let local_trans_lang = storage.get_book_translation_lang(&book.book_id)?;
    match (local_trans_lang, translation_lang_for_remote.clone()) {
        (Some((ll, lts)), Some(rl)) => {
            let rts = remote.translation_lang_updated_at;
            if ll != rl {
                let remote_wins = match cfg.conflict_policy {
                    ConflictPolicy::Send => false,
                    ConflictPolicy::Receive => true,
                    ConflictPolicy::Silent | ConflictPolicy::Prompt => rts > lts,
                };
                if remote_wins {
                    storage.save_book_translation_lang(&book.book_id, &rl, rts)?;
                    downloaded = true;
                } else {
                    translation_lang_for_remote = Some(ll);
                    translation_lang_updated_at_for_remote = lts;
                    upload = true;
                }
            } else if lts > rts {
                translation_lang_for_remote = Some(ll);
                translation_lang_updated_at_for_remote = lts;
            }
        }
        (Some((ll, lts)), None) => {
            translation_lang_for_remote = Some(ll);
            translation_lang_updated_at_for_remote = lts;
            upload = true;
        }
        (None, Some(rl)) => {
            storage.save_book_translation_lang(
                &book.book_id,
                &rl,
                remote.translation_lang_updated_at,
            )?;
            downloaded = true;
        }
        (None, None) => {}
    }

    let synced_prefs = SyncedBookPrefs {
        tts_rate: tts_rate_for_remote,
        tts_rate_updated_at: tts_rate_updated_at_for_remote,
        chinese_conversion: chinese_conv_for_remote,
        chinese_conversion_updated_at: chinese_conv_updated_at_for_remote,
        pdf_crop_paginated: pdf_crop_paginated_for_remote,
        pdf_crop_paginated_updated_at: pdf_crop_paginated_updated_at_for_remote,
        pdf_crop_scrolled: pdf_crop_scrolled_for_remote,
        pdf_crop_scrolled_updated_at: pdf_crop_scrolled_updated_at_for_remote,
        translation_lang: translation_lang_for_remote,
        translation_lang_updated_at: translation_lang_updated_at_for_remote,
    };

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
                                // leave both sides untouched and do not cache 304 fast-path until resolved
                                let _ = finish_notes(
                                    storage,
                                    cfg,
                                    client,
                                    &path,
                                    book,
                                    remote,
                                    progress_for_remote,
                                    synced_prefs,
                                    had_remote,
                                    &mut upload,
                                    &mut downloaded,
                                    reset_remote_state,
                                    out,
                                )?;
                                return Ok(None);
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
    let remote_for_cache = remote.clone();
    let (put_etag, uploaded_state) = finish_notes(
        storage,
        cfg,
        client,
        &path,
        book,
        remote,
        progress_for_remote,
        synced_prefs,
        had_remote,
        &mut upload,
        &mut downloaded,
        reset_remote_state,
        out,
    )?;
    if put_etag.is_some() {
        remote_etag = put_etag;
    } else if upload {
        remote_etag = None;
    }
    let final_remote = uploaded_state.or(if had_remote {
        Some(remote_for_cache)
    } else {
        None
    });
    let local_sig_after = if downloaded {
        compute_local_state_sig(storage, cfg, &book.book_id)?
    } else {
        local_sig_before
    };
    Ok(remote_etag.map(|etag| CachedStateEntry {
        etag,
        local_sig: local_sig_after,
        remote: final_remote,
    }))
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
        storage.upsert_notes(&merged)?;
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
    prefs: SyncedBookPrefs,
    had_remote: bool,
    upload: &mut bool,
    downloaded: &mut bool,
    reset_remote_state: bool,
    out: &mut SyncOutcome,
) -> ReaderResult<(Option<String>, Option<RemoteState>)> {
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
            downloaded,
            upload,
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
            downloaded,
            upload,
        )?
    } else {
        remote_other
    };
    let mut notes_for_remote =
        Vec::with_capacity(bookmarks_for_remote.len() + other_for_remote.len());
    notes_for_remote.extend(bookmarks_for_remote);
    notes_for_remote.extend(other_for_remote);
    notes_for_remote.sort_by(|a, b| a.note_id.cmp(&b.note_id));

    // Vocabulary sources: LWW merge per book. Trimming to three sources is a
    // cross-book rule and therefore happens after all books are synced (see
    // `enforce_vocab_limits`), never here.
    let vocab_for_remote = if cfg.sync_vocabulary {
        let local_vocab = storage.vocab_entries_for_book(&book.book_id, true)?;
        let (merged, local_changed, remote_changed) =
            merge_vocab_entries(&local_vocab, &remote.vocab_entries);
        if local_changed {
            for entry in &merged {
                storage.vocab_upsert_entry(entry)?;
            }
            *downloaded = true;
        }
        if remote_changed {
            *upload = true;
        }
        merged
    } else {
        remote.vocab_entries.clone()
    };

    if !had_remote
        && (progress_for_remote.is_some()
            || !notes_for_remote.is_empty()
            || !vocab_for_remote.is_empty()
            || prefs.has_any())
    {
        *upload = true;
    }
    if *downloaded {
        out.result.states_downloaded += 1;
    }
    let mut uploaded_etag = None;
    let mut uploaded_state = None;
    if *upload {
        let state = RemoteState {
            progress: progress_for_remote,
            notes: notes_for_remote,
            tts_rate: prefs.tts_rate,
            tts_rate_updated_at: prefs.tts_rate_updated_at,
            chinese_conversion: prefs.chinese_conversion,
            chinese_conversion_updated_at: prefs.chinese_conversion_updated_at,
            pdf_crop_paginated: prefs.pdf_crop_paginated,
            pdf_crop_paginated_updated_at: prefs.pdf_crop_paginated_updated_at,
            pdf_crop_scrolled: prefs.pdf_crop_scrolled,
            pdf_crop_scrolled_updated_at: prefs.pdf_crop_scrolled_updated_at,
            translation_lang: prefs.translation_lang,
            translation_lang_updated_at: prefs.translation_lang_updated_at,
            vocab_entries: vocab_for_remote,
        };
        uploaded_etag = client.put_with_etag(path, serde_json::to_vec(&state)?)?;
        uploaded_state = Some(state);
        out.result.states_uploaded += 1;
    }
    if reset_remote_state {
        let _ = remove_pending_cloud_state_reset(storage, &book.book_id);
    }
    Ok((uploaded_etag, uploaded_state))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// One combined case, mirroring `extension/test/parity.test.mjs`.
    ///
    /// The browser ports this merge, and the two must agree on every branch --
    /// a divergence here would let one side quietly drop a word the other kept.
    #[test]
    fn merge_vocab_entries_matches_the_browser_port() {
        fn entry(id: &str, updated_at: i64, sentence: &str, deleted_at: Option<i64>) -> VocabEntry {
            VocabEntry {
                entry_id: id.into(),
                lemma: "word".into(),
                word_form: "word".into(),
                book_id: "web:x.com".into(),
                section_index: 0,
                locator: format!("web|https://x.com/a|{id}|T"),
                sentence: sentence.into(),
                created_at: updated_at,
                updated_at,
                deleted_at,
            }
        }

        let local = vec![
            entry("local-only", 10, "l", None),
            entry("shared-newer-local", 50, "browser", None),
            entry("shared-newer-remote", 20, "old", None),
            entry("deleted-locally", 90, "gone", Some(90)),
            entry("shared-equal", 70, "same", None),
        ];
        let remote = vec![
            entry("remote-only", 30, "r", None),
            entry("shared-newer-local", 40, "app", None),
            entry("shared-newer-remote", 60, "new", None),
            entry("deleted-locally", 80, "resurrect-me", None),
            entry("shared-equal", 70, "same", None),
        ];

        let (merged, local_changed, remote_changed) = merge_vocab_entries(&local, &remote);
        let by_id: HashMap<&str, &VocabEntry> =
            merged.iter().map(|e| (e.entry_id.as_str(), e)).collect();

        // Union by entry_id.
        assert_eq!(merged.len(), 6);
        assert!(by_id.contains_key("local-only"));
        assert!(by_id.contains_key("remote-only"));

        // Newer side wins, in both directions.
        assert_eq!(by_id["shared-newer-local"].sentence, "browser");
        assert_eq!(by_id["shared-newer-remote"].sentence, "new");

        // Equal timestamps keep the local copy.
        assert_eq!(by_id["shared-equal"].sentence, "same");

        // A tombstone is not resurrected.
        assert_eq!(by_id["deleted-locally"].deleted_at, Some(90));

        assert!(local_changed);
        assert!(remote_changed);

        // Sorted by entry_id so repeated merges are byte-identical.
        let ids: Vec<&str> = merged.iter().map(|e| e.entry_id.as_str()).collect();
        let mut sorted = ids.clone();
        sorted.sort_unstable();
        assert_eq!(ids, sorted);
    }

    /// Mastery merge, same fixture as `parity.test.mjs`.
    #[test]
    fn merge_vocab_word_statuses_matches_the_browser_port() {
        fn status(lemma: &str, mastered_at: Option<i64>, updated_at: i64) -> VocabWordStatus {
            VocabWordStatus {
                lemma: lemma.into(),
                mastered_at,
                updated_at,
            }
        }

        let local = vec![
            status("equal-remote-mastered", None, 100),
            status("equal-local-mastered", Some(100), 100),
            status("equal-both-null", None, 100),
            status("newer-local", None, 200),
            status("newer-remote", Some(50), 300),
        ];
        let remote = vec![
            status("equal-remote-mastered", Some(100), 100),
            status("equal-local-mastered", None, 100),
            status("equal-both-null", None, 100),
            status("newer-local", Some(10), 150),
            status("newer-remote", None, 400),
        ];

        let (merged, _local_changed, _remote_changed) = merge_vocab_word_statuses(&local, &remote);
        let by_lemma: HashMap<&str, Option<i64>> = merged
            .iter()
            .map(|w| (w.lemma.as_str(), w.mastered_at))
            .collect();

        // Equal timestamps: mastered beats learning.
        assert_eq!(by_lemma["equal-remote-mastered"], Some(100));
        assert_eq!(by_lemma["equal-local-mastered"], Some(100));
        assert_eq!(by_lemma["equal-both-null"], None);
        // Newer timestamp wins, including an un-master.
        assert_eq!(by_lemma["newer-local"], None);
        assert_eq!(by_lemma["newer-remote"], None);
    }
    use reader_model::HighlightStyle;
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::sync::{Arc, Mutex};

    fn sample_cfg(url: &str) -> WebDavConfig {
        WebDavConfig {
            enabled: true,
            server_url: url.into(),
            username: "u".into(),
            password: "p".into(),
            root_path: "/sync".into(),
            sync_progress: true,
            sync_bookmarks: true,
            sync_notes: true,
            sync_shelf: true,
            sync_books: true,
            conflict_policy: ConflictPolicy::Silent,
            device_id: "dev1".into(),
            ..WebDavConfig::default()
        }
    }

    fn sample_book(id: &str) -> Book {
        Book {
            book_id: id.into(),
            format: BookFormat::Txt,
            title: "Title".into(),
            author: "Author".into(),
            language: None,
            description: None,
            page_count: None,
            file_size: 10,
            original_filename: "book.txt".into(),
            local_path: None,
            cover_path: None,
            cover_sha256: None,
            reading_status: ReadingStatus::Unread,
            group_name: None,
            progress_fraction: 0.0,
            has_file_on_remote: true,
            created_at: 10,
            updated_at: 10,
            meta_updated_at: 10,
            status_updated_at: 0,
            deleted_at: None,
        }
    }

    #[test]
    fn deleted_vocab_entry_tombstone_syncs_to_another_device() {
        let (url, _log) = start_state_mock_server(RemoteState::default(), true);
        let cfg = sample_cfg(&url);
        let book_id = "web:wikipedia.org";

        let storage_a = Storage::open_in_memory().unwrap();
        storage_a
            .upsert_book(&reader_model::web_site_book(book_id, 10))
            .unwrap();
        let e = VocabEntry {
            entry_id: "e1".into(),
            lemma: "the".into(),
            word_form: "the".into(),
            book_id: book_id.into(),
            section_index: 0,
            locator: "web|https://en.wikipedia.org/a|p1|Title".into(),
            sentence: "the".into(),
            created_at: 100,
            updated_at: 100,
            deleted_at: None,
        };
        storage_a.vocab_upsert_entry(&e).unwrap();
        sync_book_state(&storage_a, &cfg, book_id).unwrap();

        let storage_b = Storage::open_in_memory().unwrap();
        storage_b
            .upsert_book(&reader_model::web_site_book(book_id, 20))
            .unwrap();
        sync_book_state(&storage_b, &cfg, book_id).unwrap();
        assert_eq!(storage_b.vocab_entries_for_lemma("the").unwrap().len(), 1);

        assert!(storage_b.vocab_remove_entry("e1", 200).unwrap());
        let up = sync_book_state(&storage_b, &cfg, book_id).unwrap();
        assert_eq!(up.result.states_uploaded, 1);

        sync_book_state(&storage_a, &cfg, book_id).unwrap();
        assert!(storage_a.vocab_entries_for_lemma("the").unwrap().is_empty());
        let all = storage_a.vocab_entries_for_book(book_id, true).unwrap();
        assert_eq!(all.len(), 1);
        assert_eq!(all[0].deleted_at, Some(200));
    }

    #[test]
    fn is_backend_configured_checks_webdav_and_s3_fields() {
        let mut dav = WebDavConfig::default();
        assert!(!is_backend_configured(&dav));
        dav.server_url = "  ".into();
        assert!(!is_backend_configured(&dav));
        dav.server_url = "https://dav.example.com/dav".into();
        assert!(is_backend_configured(&dav));

        let mut s3 = WebDavConfig {
            backend: " S3 ".into(),
            s3_endpoint: "https://s3.example.com".into(),
            s3_bucket: "reader".into(),
            s3_access_key: "ak".into(),
            s3_secret_key: "sk".into(),
            ..WebDavConfig::default()
        };
        assert!(is_backend_configured(&s3));

        s3.s3_endpoint = " ".into();
        assert!(!is_backend_configured(&s3));
        s3.s3_endpoint = "https://s3.example.com".into();

        s3.s3_bucket = String::new();
        assert!(is_backend_configured(&s3));
        s3.s3_bucket = "reader".into();

        s3.s3_access_key = "   ".into();
        assert!(!is_backend_configured(&s3));
        s3.s3_access_key = "ak".into();

        s3.s3_secret_key = String::new();
        assert!(!is_backend_configured(&s3));
    }

    type StateRequestLog = Arc<Mutex<Vec<(String, Option<String>, u16)>>>;

    fn start_state_mock_server(
        initial_state: RemoteState,
        emit_put_etag: bool,
    ) -> (String, StateRequestLog) {
        struct Store {
            body: Vec<u8>,
            etag: String,
            seq: u64,
        }
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let log: StateRequestLog = Arc::new(Mutex::new(Vec::new()));
        let store = Arc::new(Mutex::new(Store {
            body: serde_json::to_vec(&initial_state).unwrap(),
            etag: "\"1\"".to_string(),
            seq: 1,
        }));
        let store_srv = Arc::clone(&store);
        let log_srv = Arc::clone(&log);
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let store = Arc::clone(&store_srv);
                let log = Arc::clone(&log_srv);
                std::thread::spawn(move || {
                    let mut buf = Vec::new();
                    let mut tmp = [0u8; 4096];
                    let header_end;
                    loop {
                        let n = stream.read(&mut tmp).unwrap_or(0);
                        if n == 0 {
                            return;
                        }
                        buf.extend_from_slice(&tmp[..n]);
                        if let Some(p) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
                            header_end = p + 4;
                            break;
                        }
                    }
                    let head = String::from_utf8_lossy(&buf[..header_end]).to_string();
                    let method = head
                        .lines()
                        .next()
                        .and_then(|l| l.split(' ').next())
                        .unwrap_or("")
                        .to_string();
                    let len: usize = head
                        .lines()
                        .find_map(|l| {
                            l.to_lowercase()
                                .strip_prefix("content-length:")
                                .and_then(|v| v.trim().parse().ok())
                        })
                        .unwrap_or(0);
                    while buf.len() < header_end + len {
                        let n = stream.read(&mut tmp).unwrap_or(0);
                        if n == 0 {
                            break;
                        }
                        buf.extend_from_slice(&tmp[..n]);
                    }
                    let inm = head.lines().find_map(|l| {
                        l.to_lowercase()
                            .strip_prefix("if-none-match:")
                            .and_then(|_| l.split_once(':').map(|(_, v)| v.trim().to_string()))
                    });

                    let mut st = store.lock().unwrap();
                    let (status_code, status_line, resp_etag, resp_body) = match method.as_str() {
                        "GET" => {
                            if inm.as_deref() == Some(st.etag.as_str()) {
                                (304u16, "304 Not Modified", None, Vec::new())
                            } else {
                                (200u16, "200 OK", Some(st.etag.clone()), st.body.clone())
                            }
                        }
                        "PUT" => {
                            st.seq += 1;
                            st.etag = format!("\"{}\"", st.seq);
                            st.body = buf[header_end..header_end + len].to_vec();
                            let etag = emit_put_etag.then(|| st.etag.clone());
                            (201u16, "201 Created", etag, Vec::new())
                        }
                        _ => (405u16, "405 Method Not Allowed", None, Vec::new()),
                    };
                    log.lock().unwrap().push((method, inm, status_code));
                    let etag_hdr = resp_etag
                        .map(|t| format!("ETag: {t}\r\n"))
                        .unwrap_or_default();
                    let reply_head = format!(
                        "HTTP/1.1 {status_line}\r\n{etag_hdr}Content-Length: {}\r\nConnection: close\r\n\r\n",
                        resp_body.len()
                    );
                    let _ = stream.write_all(reply_head.as_bytes());
                    let _ = stream.write_all(&resp_body);
                });
            }
        });
        (format!("http://127.0.0.1:{port}/dav"), log)
    }

    #[test]
    fn note_only_download_updates_cached_local_sig_and_hits_304_fast_path() {
        let note = BookNote {
            note_id: "n1".into(),
            book_id: "bk1".into(),
            note_type: NoteType::Note,
            section_index: 0,
            locator: "range:1:5".into(),
            quote_text: Some("quote".into()),
            note_text: Some("note".into()),
            color: "yellow".into(),
            style: HighlightStyle::Highlight,
            created_at: 100,
            updated_at: 100,
            deleted_at: None,
        };
        let (url, log) = start_state_mock_server(
            RemoteState {
                progress: None,
                notes: vec![note],
                ..Default::default()
            },
            true,
        );
        let storage = Storage::open_in_memory().unwrap();
        storage.upsert_book(&sample_book("bk1")).unwrap();
        let cfg = sample_cfg(&url);
        let base = build_sync_base_path(&cfg);
        let scope = cache_scope_id(&cfg, &base);

        let first = sync_book_state(&storage, &cfg, "bk1").unwrap();
        assert_eq!(first.result.states_downloaded, 1);
        assert_eq!(first.result.states_uploaded, 0);
        assert_eq!(storage.list_notes("bk1", false).unwrap().len(), 1);

        let cached = load_book_state_cache(&storage, &scope, "bk1").unwrap();
        let expected_sig = compute_local_state_sig(&storage, &cfg, "bk1").unwrap();
        assert_eq!(cached.local_sig, expected_sig);

        log.lock().unwrap().clear();
        let second = sync_book_state(&storage, &cfg, "bk1").unwrap();
        assert_eq!(second.result.states_downloaded, 0);
        assert_eq!(second.result.states_uploaded, 0);
        let reqs = log.lock().unwrap().clone();
        assert_eq!(reqs, vec![("GET".into(), Some("\"1\"".into()), 304)]);
    }

    #[test]
    fn note_only_upload_without_put_etag_clears_stale_cache_and_recovers() {
        let (url, log) = start_state_mock_server(RemoteState::default(), false);
        let storage = Storage::open_in_memory().unwrap();
        storage.upsert_book(&sample_book("bk1")).unwrap();
        let cfg = sample_cfg(&url);
        let base = build_sync_base_path(&cfg);
        let scope = cache_scope_id(&cfg, &base);

        // Initial GET returns 200 + ETag "1" and caches it.
        sync_book_state(&storage, &cfg, "bk1").unwrap();
        assert_eq!(
            load_book_state_cache(&storage, &scope, "bk1").unwrap().etag,
            "\"1\""
        );

        // Local note-only addition triggers PUT whose response omits ETag.
        storage
            .upsert_note(&BookNote {
                note_id: "n2".into(),
                book_id: "bk1".into(),
                note_type: NoteType::Highlight,
                section_index: 1,
                locator: "range:2:8".into(),
                quote_text: Some("text".into()),
                note_text: None,
                color: "yellow".into(),
                style: HighlightStyle::Highlight,
                created_at: 200,
                updated_at: 200,
                deleted_at: None,
            })
            .unwrap();
        log.lock().unwrap().clear();
        let up = sync_book_state(&storage, &cfg, "bk1").unwrap();
        assert_eq!(up.result.states_uploaded, 1);
        assert!(
            load_book_state_cache(&storage, &scope, "bk1").is_none(),
            "stale ETag must not remain cached after a note-only PUT without response ETag"
        );

        // Next sync fetches fresh ETag without sending stale If-None-Match, then 304 hits.
        log.lock().unwrap().clear();
        sync_book_state(&storage, &cfg, "bk1").unwrap();
        assert_eq!(log.lock().unwrap().clone(), vec![("GET".into(), None, 200)]);
        assert_eq!(
            load_book_state_cache(&storage, &scope, "bk1").unwrap().etag,
            "\"2\""
        );

        log.lock().unwrap().clear();
        sync_book_state(&storage, &cfg, "bk1").unwrap();
        assert_eq!(
            log.lock().unwrap().clone(),
            vec![("GET".into(), Some("\"2\"".into()), 304)]
        );
    }

    #[test]
    fn sync_book_state_syncs_per_book_tts_rate() {
        let (url, _log) = start_state_mock_server(RemoteState::default(), true);
        let cfg = sample_cfg(&url);

        // Device A saves a per-book TTS rate of 1.5x and uploads it.
        let storage_a = Storage::open_in_memory().unwrap();
        storage_a.upsert_book(&sample_book("bk1")).unwrap();
        storage_a.save_book_tts_rate("bk1", 1.5, 1000).unwrap();
        let up = sync_book_state(&storage_a, &cfg, "bk1").unwrap();
        assert_eq!(up.result.states_uploaded, 1);

        // Device B has no local rate yet and downloads 1.5x from remote.
        let storage_b = Storage::open_in_memory().unwrap();
        storage_b.upsert_book(&sample_book("bk1")).unwrap();
        let down = sync_book_state(&storage_b, &cfg, "bk1").unwrap();
        assert_eq!(down.result.states_downloaded, 1);
        assert_eq!(
            storage_b.get_book_tts_rate("bk1").unwrap(),
            Some((1.5, 1000))
        );

        // Device B updates rate to 1.8x with newer timestamp and uploads it.
        storage_b.save_book_tts_rate("bk1", 1.8, 2000).unwrap();
        let up2 = sync_book_state(&storage_b, &cfg, "bk1").unwrap();
        assert_eq!(up2.result.states_uploaded, 1);

        // Device A syncs and receives 1.8x.
        let down2 = sync_book_state(&storage_a, &cfg, "bk1").unwrap();
        assert_eq!(down2.result.states_downloaded, 1);
        assert_eq!(
            storage_a.get_book_tts_rate("bk1").unwrap(),
            Some((1.8, 2000))
        );
    }

    #[test]
    fn sync_book_state_syncs_chinese_conversion_and_reset() {
        let (url, log) = start_state_mock_server(RemoteState::default(), true);
        let cfg = sample_cfg(&url);

        // Device A sets per-book conversion to T2S and uploads it.
        let storage_a = Storage::open_in_memory().unwrap();
        storage_a.upsert_book(&sample_book("bk1")).unwrap();
        storage_a
            .save_book_chinese_conversion("bk1", ChineseConversionMode::T2S, 1000)
            .unwrap();
        let up = sync_book_state(&storage_a, &cfg, "bk1").unwrap();
        assert_eq!(up.result.states_uploaded, 1);

        // Second sync hits 304 fast-path until local edit changes signature.
        log.lock().unwrap().clear();
        sync_book_state(&storage_a, &cfg, "bk1").unwrap();
        assert_eq!(
            log.lock().unwrap().clone(),
            vec![("GET".into(), Some("\"2\"".into()), 304)]
        );

        // Device B downloads T2S.
        let storage_b = Storage::open_in_memory().unwrap();
        storage_b.upsert_book(&sample_book("bk1")).unwrap();
        let down = sync_book_state(&storage_b, &cfg, "bk1").unwrap();
        assert_eq!(down.result.states_downloaded, 1);
        assert_eq!(
            storage_b.get_book_chinese_conversion("bk1").unwrap(),
            Some((ChineseConversionMode::T2S, 1000))
        );

        // Device B explicitly resets to None with newer timestamp and uploads it.
        storage_b
            .save_book_chinese_conversion("bk1", ChineseConversionMode::None, 2000)
            .unwrap();
        let up2 = sync_book_state(&storage_b, &cfg, "bk1").unwrap();
        assert_eq!(up2.result.states_uploaded, 1);

        // Device A syncs and receives the reset to None (invalidating 304 after remote update).
        let down2 = sync_book_state(&storage_a, &cfg, "bk1").unwrap();
        assert_eq!(down2.result.states_downloaded, 1);
        assert_eq!(
            storage_a.get_book_chinese_conversion("bk1").unwrap(),
            Some((ChineseConversionMode::None, 2000))
        );
    }

    #[test]
    fn sync_book_state_syncs_pdf_crops_independently_and_reset() {
        let (url, _log) = start_state_mock_server(RemoteState::default(), true);
        let cfg = sample_cfg(&url);

        let pag_crop = PdfCropInsets {
            top: 0.1,
            bottom: 0.05,
            left: 0.08,
            right: 0.08,
        };
        let scr_crop = PdfCropInsets {
            top: 0.15,
            bottom: 0.12,
            left: 0.0,
            right: 0.0,
        };

        // Device A sets paginated crop and uploads it.
        let storage_a = Storage::open_in_memory().unwrap();
        storage_a.upsert_book(&sample_book("pdf1")).unwrap();
        storage_a
            .save_book_pdf_crop("pdf1", false, pag_crop, 1000)
            .unwrap();
        let up_a = sync_book_state(&storage_a, &cfg, "pdf1").unwrap();
        assert_eq!(up_a.result.states_uploaded, 1);

        // Device B sets scrolled crop locally, syncs to download paginated + upload scrolled.
        let storage_b = Storage::open_in_memory().unwrap();
        storage_b.upsert_book(&sample_book("pdf1")).unwrap();
        storage_b
            .save_book_pdf_crop("pdf1", true, scr_crop, 1500)
            .unwrap();
        let sync_b = sync_book_state(&storage_b, &cfg, "pdf1").unwrap();
        assert_eq!(sync_b.result.states_downloaded, 1);
        assert_eq!(sync_b.result.states_uploaded, 1);
        assert_eq!(
            storage_b.get_book_pdf_crops("pdf1").unwrap(),
            (Some((pag_crop, 1000)), Some((scr_crop, 1500)))
        );

        // Device B resets paginated crop to zero with newer timestamp.
        storage_b
            .save_book_pdf_crop("pdf1", false, PdfCropInsets::default(), 2000)
            .unwrap();
        let up_b = sync_book_state(&storage_b, &cfg, "pdf1").unwrap();
        assert_eq!(up_b.result.states_uploaded, 1);

        // Device A converges to zero paginated crop and keeps scrolled crop.
        let down_a = sync_book_state(&storage_a, &cfg, "pdf1").unwrap();
        assert_eq!(down_a.result.states_downloaded, 1);
        assert_eq!(
            storage_a.get_book_pdf_crops("pdf1").unwrap(),
            (
                Some((PdfCropInsets::default(), 2000)),
                Some((scr_crop, 1500))
            )
        );
    }

    #[test]
    fn sync_book_state_migrated_legacy_crop_yields_to_newer_remote() {
        let remote_crop = PdfCropInsets {
            top: 0.2,
            bottom: 0.1,
            left: 0.05,
            right: 0.05,
        };
        let (url, _log) = start_state_mock_server(
            RemoteState {
                pdf_crop_paginated: Some(remote_crop),
                pdf_crop_paginated_updated_at: 5000,
                ..Default::default()
            },
            true,
        );
        let cfg = sample_cfg(&url);

        let storage_a = Storage::open_in_memory().unwrap();
        storage_a.upsert_book(&sample_book("pdf_mig")).unwrap();
        let legacy_crop = PdfCropInsets {
            top: 0.05,
            bottom: 0.05,
            left: 0.02,
            right: 0.02,
        };
        // Migrated legacy local crop gets updated_at = 1, so newer cloud crop wins.
        storage_a
            .migrate_book_pdf_crop_if_absent("pdf_mig", false, legacy_crop)
            .unwrap();

        let res = sync_book_state(&storage_a, &cfg, "pdf_mig").unwrap();
        assert_eq!(res.result.states_downloaded, 1);
        assert_eq!(res.result.states_uploaded, 0);
        assert_eq!(
            storage_a.get_book_pdf_crop("pdf_mig", false).unwrap(),
            Some((remote_crop, 5000))
        );

        // When remote is empty, migrated legacy crop still uploads.
        let (url2, _log2) = start_state_mock_server(RemoteState::default(), true);
        let cfg2 = sample_cfg(&url2);
        let storage_up = Storage::open_in_memory().unwrap();
        storage_up.upsert_book(&sample_book("pdf_mig2")).unwrap();
        storage_up
            .migrate_book_pdf_crop_if_absent("pdf_mig2", false, legacy_crop)
            .unwrap();
        let up = sync_book_state(&storage_up, &cfg2, "pdf_mig2").unwrap();
        assert_eq!(up.result.states_uploaded, 1);
    }

    #[test]
    fn sync_book_state_parses_legacy_remote_state_without_new_fields() {
        let parsed = parse_remote_state("bk1", br#"{"progress":null,"notes":[]}"#).unwrap();
        assert!(parsed.progress.is_none());
        assert!(parsed.notes.is_empty());
        assert!(parsed.tts_rate.is_none());
        assert!(parsed.chinese_conversion.is_none());
        assert!(parsed.pdf_crop_paginated.is_none());
        assert!(parsed.pdf_crop_scrolled.is_none());
        assert!(parsed.translation_lang.is_none());
        assert_eq!(parsed.chinese_conversion_updated_at, 0);
        assert_eq!(parsed.pdf_crop_paginated_updated_at, 0);
        assert_eq!(parsed.pdf_crop_scrolled_updated_at, 0);
        assert_eq!(parsed.translation_lang_updated_at, 0);
    }

    #[test]
    fn sync_book_state_syncs_per_book_translation_lang_lww() {
        let (url, _log) = start_state_mock_server(RemoteState::default(), true);
        let cfg = sample_cfg(&url);

        let storage_a = Storage::open_in_memory().unwrap();
        storage_a.upsert_book(&sample_book("bk_tr")).unwrap();
        storage_a
            .save_book_translation_lang("bk_tr", "ja", 1000)
            .unwrap();

        let up = sync_book_state(&storage_a, &cfg, "bk_tr").unwrap();
        assert_eq!(up.result.states_uploaded, 1);

        let storage_b = Storage::open_in_memory().unwrap();
        storage_b.upsert_book(&sample_book("bk_tr")).unwrap();
        let down = sync_book_state(&storage_b, &cfg, "bk_tr").unwrap();
        assert_eq!(down.result.states_downloaded, 1);
        assert_eq!(
            storage_b.get_book_translation_lang("bk_tr").unwrap(),
            Some(("ja".to_string(), 1000))
        );

        // Newer update on B wins on A
        storage_b
            .save_book_translation_lang("bk_tr", "ko", 2000)
            .unwrap();
        let up_b = sync_book_state(&storage_b, &cfg, "bk_tr").unwrap();
        assert_eq!(up_b.result.states_uploaded, 1);

        let down_a = sync_book_state(&storage_a, &cfg, "bk_tr").unwrap();
        assert_eq!(down_a.result.states_downloaded, 1);
        assert_eq!(
            storage_a.get_book_translation_lang("bk_tr").unwrap(),
            Some(("ko".to_string(), 2000))
        );
    }

    #[test]
    fn etags_match_supports_weak_and_strong_comparison() {
        assert!(etags_match(r#""abc""#, r#""abc""#));
        assert!(etags_match(r#"W/"abc""#, r#""abc""#));
        assert!(etags_match(r#""abc""#, r#"W/"abc""#));
        assert!(etags_match(r#"W/"abc""#, r#"W/"abc""#));
        assert!(etags_match("abc", r#"W/"abc""#));
        assert!(!etags_match(r#"W/"abc""#, r#""def""#));
        assert!(!etags_match(r#"W/"""#, r#"W/"""#));
        assert!(!etags_match("", r#""abc""#));
    }
}

#[cfg(test)]
mod vocab_sync_tests {
    use super::*;

    fn entry(
        id: &str,
        lemma: &str,
        book: &str,
        updated_at: i64,
        deleted_at: Option<i64>,
    ) -> VocabEntry {
        VocabEntry {
            entry_id: id.to_string(),
            lemma: lemma.to_string(),
            word_form: lemma.to_string(),
            book_id: book.to_string(),
            section_index: 0,
            locator: format!("range:0:{id}"),
            sentence: format!("Sentence {id}"),
            created_at: updated_at,
            updated_at,
            deleted_at,
        }
    }

    #[test]
    fn merge_pushes_remote_entries_missing_locally() {
        let local: Vec<VocabEntry> = vec![];
        let remote = vec![entry("e1", "run", "b1", 10, None)];

        let (merged, local_changed, remote_changed) = merge_vocab_entries(&local, &remote);
        assert_eq!(merged.len(), 1);
        assert!(local_changed);
        assert!(
            !remote_changed,
            "no local-only entries, so nothing to upload"
        );
    }

    #[test]
    fn newer_updated_at_wins_in_both_directions() {
        let local = vec![entry("e1", "run", "b1", 20, None)];
        let remote = vec![entry("e1", "run", "b1", 10, None)];

        let (merged, local_changed, remote_changed) = merge_vocab_entries(&local, &remote);
        assert_eq!(merged[0].updated_at, 20);
        assert!(!local_changed);
        assert!(remote_changed);

        let (merged, local_changed, remote_changed) =
            merge_vocab_entries(&local, &[entry("e1", "run", "b1", 30, None)]);
        assert_eq!(merged[0].updated_at, 30);
        assert!(local_changed);
        assert!(!remote_changed);
    }

    #[test]
    fn soft_deletions_propagate_in_both_directions() {
        // Remote deleted it; local still has it live.
        let local = vec![entry("e1", "run", "b1", 10, None)];
        let remote = vec![entry("e1", "run", "b1", 20, Some(20))];
        let (merged, local_changed, _) = merge_vocab_entries(&local, &remote);
        assert_eq!(merged[0].deleted_at, Some(20));
        assert!(local_changed, "the local copy must be soft-deleted");

        // Local deleted it; remote still live.
        let (merged, _, remote_changed) =
            merge_vocab_entries(&remote, &[entry("e1", "run", "b1", 10, None)]);
        assert_eq!(merged[0].deleted_at, Some(20));
        assert!(remote_changed);
    }

    #[test]
    fn distinct_entries_are_kept_side_by_side() {
        let local = vec![entry("e1", "run", "b1", 10, None)];
        let remote = vec![entry("e2", "run", "b2", 10, None)];

        let (merged, local_changed, remote_changed) = merge_vocab_entries(&local, &remote);
        assert_eq!(merged.len(), 2);
        assert!(local_changed);
        assert!(remote_changed);
    }

    #[test]
    fn identical_state_requires_no_transfer() {
        let entries = vec![entry("e1", "run", "b1", 10, None)];
        let (merged, local_changed, remote_changed) = merge_vocab_entries(&entries, &entries);
        assert_eq!(merged.len(), 1);
        assert!(!local_changed);
        assert!(!remote_changed);
    }

    #[test]
    fn local_state_sig_and_syncable_check_track_vocab_entries() {
        let storage = Storage::open_in_memory().unwrap();
        let book_id = "book-vocab-sig";
        let now = 1_700_000_000_000_i64;
        let book = Book {
            book_id: book_id.to_string(),
            format: BookFormat::Epub,
            title: "Test Book".to_string(),
            author: String::new(),
            language: Some("en".to_string()),
            description: None,
            page_count: None,
            file_size: 128,
            original_filename: "test.epub".to_string(),
            local_path: Some("/tmp/test.epub".to_string()),
            cover_path: None,
            cover_sha256: None,
            reading_status: ReadingStatus::Unread,
            group_name: None,
            progress_fraction: 0.0,
            has_file_on_remote: false,
            created_at: now,
            updated_at: now,
            meta_updated_at: now,
            status_updated_at: now,
            deleted_at: None,
        };
        storage.upsert_book(&book).unwrap();

        let cfg = WebDavConfig {
            sync_vocabulary: true,
            ..WebDavConfig::default()
        };

        assert!(!has_local_syncable_state(&storage, &cfg, book_id).unwrap());
        let sig_before = compute_local_state_sig(&storage, &cfg, book_id).unwrap();

        let e = entry("e1", "multiple", book_id, now, None);
        storage.vocab_upsert_entry(&e).unwrap();

        assert!(has_local_syncable_state(&storage, &cfg, book_id).unwrap());
        let sig_after_add = compute_local_state_sig(&storage, &cfg, book_id).unwrap();
        assert_ne!(sig_before, sig_after_add);

        let mut deleted = e.clone();
        deleted.updated_at = now + 10;
        deleted.deleted_at = Some(now + 10);
        storage.vocab_upsert_entry(&deleted).unwrap();

        let sig_after_delete = compute_local_state_sig(&storage, &cfg, book_id).unwrap();
        assert_ne!(sig_after_add, sig_after_delete);
    }
}
