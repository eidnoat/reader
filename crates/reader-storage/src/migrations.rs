use reader_model::{ChineseConversionMode, ReaderError, ReaderResult, ViewSettings};
use rusqlite::{params, Connection, OptionalExtension};
use std::collections::HashSet;

const LATEST_SCHEMA_VERSION: u32 = 6;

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

const MIGRATION_V3: &str = r#"
CREATE TABLE IF NOT EXISTS book_chinese_conversion (
    book_id TEXT PRIMARY KEY NOT NULL REFERENCES books(book_id) ON DELETE CASCADE,
    mode TEXT NOT NULL DEFAULT 'none',
    updated_at INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS book_pdf_crop (
    book_id TEXT NOT NULL REFERENCES books(book_id) ON DELETE CASCADE,
    flow TEXT NOT NULL,
    top REAL NOT NULL DEFAULT 0.0,
    bottom REAL NOT NULL DEFAULT 0.0,
    left REAL NOT NULL DEFAULT 0.0,
    right REAL NOT NULL DEFAULT 0.0,
    updated_at INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (book_id, flow)
);
"#;

const MIGRATION_V4: &str = r#"
CREATE TABLE IF NOT EXISTS translation_cache (
    cache_key     TEXT PRIMARY KEY NOT NULL,
    source_lang   TEXT NOT NULL,
    target_lang   TEXT NOT NULL,
    provider_sig  TEXT NOT NULL,
    translated    TEXT NOT NULL,
    byte_size     INTEGER NOT NULL,
    last_used_at  INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_translation_cache_lru ON translation_cache(last_used_at ASC);

CREATE TABLE IF NOT EXISTS book_translation_lang (
    book_id     TEXT PRIMARY KEY NOT NULL REFERENCES books(book_id) ON DELETE CASCADE,
    target_lang TEXT NOT NULL,
    updated_at  INTEGER NOT NULL DEFAULT 0
);
"#;

fn backfill_book_chinese_conversion_from_v2(tx: &rusqlite::Transaction<'_>) -> ReaderResult<()> {
    let mut global_modes: HashSet<ChineseConversionMode> = {
        let mut stmt = tx
            .prepare(
                "SELECT profile_json FROM view_settings WHERE scope IN ('global:phone', 'global:tablet')",
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let rows = stmt
            .query_map([], |row| row.get::<_, String>(0))
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let mut set = HashSet::new();
        for row in rows {
            let json = row.map_err(|e| ReaderError::Storage(e.to_string()))?;
            if let Ok(settings) = serde_json::from_str::<ViewSettings>(&json) {
                set.insert(settings.chinese_conversion);
            }
        }
        set
    };
    if global_modes.is_empty() {
        global_modes.insert(ChineseConversionMode::None);
    }

    let book_rows: Vec<(String, String, i64)> = {
        let mut stmt = tx
            .prepare("SELECT scope, profile_json, updated_at FROM view_settings WHERE scope LIKE 'book:%'")
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let rows = stmt
            .query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let mut items = Vec::new();
        for row in rows {
            items.push(row.map_err(|e| ReaderError::Storage(e.to_string()))?);
        }
        items
    };

    for (scope, json, updated_at) in book_rows {
        let Some(book_id) = scope.strip_prefix("book:") else {
            continue;
        };
        let Ok(settings) = serde_json::from_str::<ViewSettings>(&json) else {
            continue;
        };
        if global_modes.contains(&settings.chinese_conversion) {
            continue;
        }
        let active: Option<i64> = tx
            .query_row(
                "SELECT 1 FROM books WHERE book_id = ?1 AND deleted_at IS NULL LIMIT 1",
                params![book_id],
                |r| r.get(0),
            )
            .optional()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        if active.is_some() {
            tx.execute(
                "INSERT OR IGNORE INTO book_chinese_conversion(book_id, mode, updated_at) VALUES (?1, ?2, ?3)",
                params![
                    book_id,
                    settings.chinese_conversion.as_str(),
                    updated_at.max(1)
                ],
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        }
    }
    Ok(())
}

/// Vocabulary book tables.
///
/// `vocab_entries` intentionally has no table-level UNIQUE constraint: the
/// "one entry per location" rule is enforced by a *partial* unique index that
/// ignores soft-deleted rows, so a deleted location can be collected again.
const MIGRATION_V5: &str = r#"
CREATE TABLE IF NOT EXISTS vocab_words (
    lemma        TEXT PRIMARY KEY NOT NULL,
    created_at   INTEGER NOT NULL,
    updated_at   INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS vocab_entries (
    entry_id      TEXT PRIMARY KEY NOT NULL,
    lemma         TEXT NOT NULL REFERENCES vocab_words(lemma) ON DELETE CASCADE,
    book_id       TEXT NOT NULL REFERENCES books(book_id) ON DELETE CASCADE,
    locator       TEXT NOT NULL,
    section_index INTEGER NOT NULL,
    sentence      TEXT NOT NULL,
    word_form     TEXT NOT NULL,
    created_at    INTEGER NOT NULL,
    updated_at    INTEGER NOT NULL,
    deleted_at    INTEGER
);

CREATE INDEX IF NOT EXISTS idx_vocab_entries_lemma ON vocab_entries(lemma);
CREATE INDEX IF NOT EXISTS idx_vocab_entries_book ON vocab_entries(book_id, section_index);

CREATE UNIQUE INDEX IF NOT EXISTS uq_vocab_entry_active
    ON vocab_entries(lemma, book_id, locator) WHERE deleted_at IS NULL;
"#;

const MIGRATION_V6: &str = r#"
ALTER TABLE vocab_words ADD COLUMN mastered_at INTEGER;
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
        tx.pragma_update(None, "user_version", 2u32)
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.commit()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
    }
    if current < 3 {
        let tx = conn
            .transaction()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute_batch(MIGRATION_V3)
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        backfill_book_chinese_conversion_from_v2(&tx)?;
        tx.pragma_update(None, "user_version", 3u32)
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.commit()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
    }
    if current < 4 {
        let tx = conn
            .transaction()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute_batch(MIGRATION_V4)
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.pragma_update(None, "user_version", 4u32)
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.commit()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
    }
    if current < 5 {
        let tx = conn
            .transaction()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute_batch(MIGRATION_V5)
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.pragma_update(None, "user_version", 5u32)
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.commit()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
    }
    if current < 6 {
        let tx = conn
            .transaction()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute_batch(MIGRATION_V6)
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.pragma_update(None, "user_version", LATEST_SCHEMA_VERSION)
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.commit()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn migration_v2_to_v3_backfills_non_default_chinese_conversion() {
        let mut conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(MIGRATION_V1).unwrap();
        conn.execute_batch(MIGRATION_V2).unwrap();
        conn.pragma_update(None, "user_version", 2u32).unwrap();

        conn.execute(
            "INSERT INTO books(book_id, format, title, author, file_size, original_filename, created_at, updated_at, meta_updated_at, status_updated_at)
             VALUES ('b_t2s', 'epub', 'T2S', 'A', 10, 'a.epub', 1, 1, 1, 1),
                    ('b_none', 'epub', 'None', 'A', 10, 'b.epub', 1, 1, 1, 1)",
            [],
        )
        .unwrap();

        let mut custom = ViewSettings::default_for_phone();
        custom.chinese_conversion = ChineseConversionMode::T2S;
        conn.execute(
            "INSERT INTO view_settings(scope, profile_json, updated_at) VALUES (?1, ?2, ?3)",
            params![
                "book:b_t2s",
                serde_json::to_string(&custom).unwrap(),
                1234i64
            ],
        )
        .unwrap();

        let unchanged = ViewSettings::default_for_phone();
        conn.execute(
            "INSERT INTO view_settings(scope, profile_json, updated_at) VALUES (?1, ?2, ?3)",
            params![
                "book:b_none",
                serde_json::to_string(&unchanged).unwrap(),
                2345i64
            ],
        )
        .unwrap();

        // Stale book:<missing> row must not fail foreign key checks during backfill.
        conn.execute(
            "INSERT INTO view_settings(scope, profile_json, updated_at) VALUES (?1, ?2, ?3)",
            params![
                "book:b_missing",
                serde_json::to_string(&custom).unwrap(),
                3456i64
            ],
        )
        .unwrap();

        apply_migrations(&mut conn).unwrap();

        let version: u32 = conn
            .query_row("PRAGMA user_version;", [], |row| row.get(0))
            .unwrap();
        assert_eq!(version, 6);

        let backfilled: Option<(String, i64)> = conn
            .query_row(
                "SELECT mode, updated_at FROM book_chinese_conversion WHERE book_id = 'b_t2s'",
                [],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .optional()
            .unwrap();
        assert_eq!(backfilled, Some(("t2s".to_string(), 1234)));

        let skipped: Option<String> = conn
            .query_row(
                "SELECT mode FROM book_chinese_conversion WHERE book_id = 'b_none'",
                [],
                |row| row.get(0),
            )
            .optional()
            .unwrap();
        assert!(skipped.is_none());

        let orphan: Option<String> = conn
            .query_row(
                "SELECT mode FROM book_chinese_conversion WHERE book_id = 'b_missing'",
                [],
                |row| row.get(0),
            )
            .optional()
            .unwrap();
        assert!(orphan.is_none());
    }
}
