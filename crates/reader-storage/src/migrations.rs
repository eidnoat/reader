use reader_model::{ReaderError, ReaderResult};
use rusqlite::Connection;

const LATEST_SCHEMA_VERSION: u32 = 2;

const MIGRATION_V1: &str = r#"
CREATE TABLE IF NOT EXISTS books (
    book_id TEXT PRIMARY KEY NOT NULL,
    format TEXT NOT NULL,
    title TEXT NOT NULL,
    author TEXT NOT NULL,
    language TEXT,
    description TEXT,
    page_count INTEGER,
    file_size INTEGER NOT NULL,
    original_filename TEXT NOT NULL,
    local_path TEXT,
    cover_path TEXT,
    cover_sha256 TEXT,
    reading_status TEXT NOT NULL DEFAULT 'unread',
    group_name TEXT,
    progress_fraction REAL NOT NULL DEFAULT 0.0,
    has_file_on_remote INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    meta_updated_at INTEGER NOT NULL,
    status_updated_at INTEGER NOT NULL,
    deleted_at INTEGER
);

CREATE INDEX IF NOT EXISTS idx_books_updated ON books(updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_books_deleted ON books(deleted_at);

CREATE TABLE IF NOT EXISTS txt_meta (
    book_id TEXT PRIMARY KEY NOT NULL REFERENCES books(book_id) ON DELETE CASCADE,
    encoding TEXT NOT NULL,
    custom_regex TEXT
);

CREATE TABLE IF NOT EXISTS txt_chapters (
    book_id TEXT NOT NULL REFERENCES books(book_id) ON DELETE CASCADE,
    chapter_index INTEGER NOT NULL,
    title TEXT NOT NULL,
    start_byte INTEGER NOT NULL,
    end_byte INTEGER NOT NULL,
    is_volume INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (book_id, chapter_index)
);

CREATE TABLE IF NOT EXISTS book_progress (
    book_id TEXT PRIMARY KEY NOT NULL REFERENCES books(book_id) ON DELETE CASCADE,
    section_index INTEGER NOT NULL DEFAULT 0,
    locator TEXT NOT NULL,
    fraction REAL NOT NULL DEFAULT 0.0,
    page_current INTEGER NOT NULL DEFAULT 1,
    page_total INTEGER NOT NULL DEFAULT 1,
    updated_at INTEGER NOT NULL,
    device_id TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS book_notes (
    note_id TEXT PRIMARY KEY NOT NULL,
    book_id TEXT NOT NULL REFERENCES books(book_id) ON DELETE CASCADE,
    note_type TEXT NOT NULL,
    section_index INTEGER NOT NULL,
    locator TEXT NOT NULL,
    quote_text TEXT,
    note_text TEXT,
    color TEXT NOT NULL DEFAULT 'yellow',
    style TEXT NOT NULL DEFAULT 'highlight',
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    deleted_at INTEGER
);

CREATE INDEX IF NOT EXISTS idx_notes_book ON book_notes(book_id, section_index);

CREATE TABLE IF NOT EXISTS view_settings (
    scope TEXT PRIMARY KEY NOT NULL,
    profile_json TEXT NOT NULL,
    updated_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS custom_assets (
    asset_id TEXT PRIMARY KEY NOT NULL,
    kind TEXT NOT NULL,
    name TEXT NOT NULL,
    family TEXT,
    file_path TEXT NOT NULL,
    created_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS tts_cache (
    cache_key TEXT PRIMARY KEY NOT NULL,
    voice_id TEXT NOT NULL,
    audio_path TEXT NOT NULL,
    boundaries_json TEXT NOT NULL,
    byte_size INTEGER NOT NULL,
    last_used_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_tts_cache_lru ON tts_cache(last_used_at ASC);

CREATE TABLE IF NOT EXISTS sync_kv (
    key TEXT PRIMARY KEY NOT NULL,
    value TEXT NOT NULL
);

CREATE VIRTUAL TABLE IF NOT EXISTS book_fts USING fts5(
    book_id UNINDEXED,
    section_index UNINDEXED,
    content
);
"#;

const MIGRATION_V2: &str = r#"
CREATE TABLE IF NOT EXISTS book_tts_settings (
    book_id TEXT PRIMARY KEY NOT NULL REFERENCES books(book_id) ON DELETE CASCADE,
    rate REAL NOT NULL DEFAULT 1.0,
    updated_at INTEGER NOT NULL DEFAULT 0
);
"#;

pub fn apply_migrations(conn: &mut Connection) -> ReaderResult<()> {
    conn.execute_batch(
        "PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA temp_store = MEMORY; PRAGMA cache_size = -4000; PRAGMA foreign_keys = ON;",
    )
    .map_err(|e| ReaderError::Storage(e.to_string()))?;

    let current: u32 = conn
        .query_row("PRAGMA user_version;", [], |row| row.get(0))
        .map_err(|e| ReaderError::Storage(e.to_string()))?;

    if current < 1 {
        let tx = conn
            .transaction()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute_batch(MIGRATION_V1)
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.pragma_update(None, "user_version", 1u32)
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.commit()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
    }
    if current < 2 {
        let tx = conn
            .transaction()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute_batch(MIGRATION_V2)
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.pragma_update(None, "user_version", LATEST_SCHEMA_VERSION)
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.commit()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
    }
    Ok(())
}
