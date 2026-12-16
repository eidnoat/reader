use reader_model::{ReaderError, ReaderResult, VocabEntry, VocabWord, VocabWordStatus};
use rusqlite::{params, OptionalExtension};

use crate::db::Storage;

/// Outcome of an attempted collection.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum VocabAddOutcome {
    Inserted(VocabEntry),
    /// This exact (lemma, book, locator) is already collected.
    Duplicate,
    /// The book row does not exist (or is deleted).
    BookNotFound,
}

impl Storage {
    /// Collects one source for `lemma`, rejecting duplicate active locations
    /// atomically via `BEGIN IMMEDIATE`.
    #[allow(clippy::too_many_arguments)]
    pub fn vocab_add_entry(
        &self,
        entry_id: &str,
        lemma: &str,
        word_form: &str,
        book_id: &str,
        section_index: u32,
        locator: &str,
        sentence: &str,
        now: i64,
    ) -> ReaderResult<VocabAddOutcome> {
        let mut conn = self.lock()?;
        let tx = conn
            .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
            .map_err(|e| ReaderError::Storage(e.to_string()))?;

        let book_exists: Option<i64> = tx
            .query_row(
                "SELECT 1 FROM books WHERE book_id = ?1 AND deleted_at IS NULL",
                params![book_id],
                |row| row.get(0),
            )
            .optional()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        if book_exists.is_none() {
            return Ok(VocabAddOutcome::BookNotFound);
        }

        let duplicate: Option<i64> = tx
            .query_row(
                "SELECT 1 FROM vocab_entries
                  WHERE lemma = ?1 AND book_id = ?2 AND locator = ?3 AND deleted_at IS NULL",
                params![lemma, book_id, locator],
                |row| row.get(0),
            )
            .optional()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        if duplicate.is_some() {
            return Ok(VocabAddOutcome::Duplicate);
        }

        tx.execute(
            "INSERT OR IGNORE INTO vocab_words(lemma, created_at, updated_at) VALUES (?1, ?2, ?2)",
            params![lemma, now],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;

        // Re-collecting a previously mastered word brings it back into active study.
        tx.execute(
            "UPDATE vocab_words
                SET mastered_at = NULL, updated_at = ?2
              WHERE lemma = ?1 AND mastered_at IS NOT NULL",
            params![lemma, now],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;

        tx.execute(
            "INSERT INTO vocab_entries(
                entry_id, lemma, book_id, locator, section_index, sentence, word_form,
                created_at, updated_at, deleted_at
             ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?8, NULL)",
            params![
                entry_id,
                lemma,
                book_id,
                locator,
                section_index,
                sentence,
                word_form,
                now
            ],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;

        tx.commit()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;

        Ok(VocabAddOutcome::Inserted(VocabEntry {
            entry_id: entry_id.to_string(),
            lemma: lemma.to_string(),
            word_form: word_form.to_string(),
            book_id: book_id.to_string(),
            section_index,
            locator: locator.to_string(),
            sentence: sentence.to_string(),
            created_at: now,
            updated_at: now,
            deleted_at: None,
        }))
    }

    /// Soft-deletes one source. Returns false when the entry does not exist or
    /// was already deleted.
    pub fn vocab_remove_entry(&self, entry_id: &str, now: i64) -> ReaderResult<bool> {
        let conn = self.lock()?;
        let changed = conn
            .execute(
                "UPDATE vocab_entries SET deleted_at = ?2, updated_at = ?2
                  WHERE entry_id = ?1 AND deleted_at IS NULL",
                params![entry_id, now],
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(changed > 0)
    }

    /// Live sources for a lemma, newest first.
    pub fn vocab_entries_for_lemma(&self, lemma: &str) -> ReaderResult<Vec<VocabEntry>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                "SELECT entry_id, lemma, word_form, book_id, section_index, locator, sentence,
                        created_at, updated_at, deleted_at
                   FROM vocab_entries
                  WHERE lemma = ?1 AND deleted_at IS NULL
                  ORDER BY created_at DESC, entry_id ASC",
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let rows = stmt
            .query_map(params![lemma], map_entry)
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row.map_err(|e| ReaderError::Storage(e.to_string()))?);
        }
        Ok(out)
    }

    /// Entries for one book, optionally including soft-deleted rows (used by
    /// the sync merge so deletions propagate).
    pub fn vocab_entries_for_book(
        &self,
        book_id: &str,
        include_deleted: bool,
    ) -> ReaderResult<Vec<VocabEntry>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                "SELECT entry_id, lemma, word_form, book_id, section_index, locator, sentence,
                        created_at, updated_at, deleted_at
                   FROM vocab_entries
                  WHERE book_id = ?1 AND (?2 = 1 OR deleted_at IS NULL)
                  ORDER BY created_at ASC, entry_id ASC",
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let rows = stmt
            .query_map(params![book_id, include_deleted as i32], map_entry)
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row.map_err(|e| ReaderError::Storage(e.to_string()))?);
        }
        Ok(out)
    }

    /// Every lemma with a live source, ordered by most recent collection.
    pub fn vocab_list_words(&self) -> ReaderResult<Vec<VocabWord>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                "SELECT e.lemma, COUNT(*) AS cnt, MAX(e.created_at) AS last_at, w.mastered_at
                   FROM vocab_entries e
                   LEFT JOIN vocab_words w ON w.lemma = e.lemma
                  WHERE e.deleted_at IS NULL
                  GROUP BY e.lemma
                  HAVING cnt > 0
                  ORDER BY last_at DESC, e.lemma ASC",
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let rows = stmt
            .query_map([], |row| {
                Ok(VocabWord {
                    lemma: row.get(0)?,
                    count: row.get::<_, i64>(1)? as u32,
                    last_created_at: row.get(2)?,
                    mastered_at: row.get(3)?,
                })
            })
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row.map_err(|e| ReaderError::Storage(e.to_string()))?);
        }
        Ok(out)
    }

    /// Marks or unmarks a lemma as mastered.
    pub fn vocab_set_mastered(&self, lemma: &str, mastered: bool, now: i64) -> ReaderResult<bool> {
        let conn = self.lock()?;
        let mastered_at = if mastered { Some(now) } else { None };
        let changed = conn
            .execute(
                "UPDATE vocab_words SET mastered_at = ?2, updated_at = ?3 WHERE lemma = ?1",
                params![lemma, mastered_at, now],
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(changed > 0)
    }

    /// Returns whether `lemma` is currently marked mastered.
    pub fn vocab_is_mastered(&self, lemma: &str) -> ReaderResult<bool> {
        let conn = self.lock()?;
        let mastered: Option<Option<i64>> = conn
            .query_row(
                "SELECT mastered_at FROM vocab_words WHERE lemma = ?1",
                params![lemma],
                |row| row.get(0),
            )
            .optional()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(mastered.flatten().is_some())
    }

    /// Lists all word-level mastery statuses for cross-device sync.
    pub fn vocab_list_word_statuses(&self) -> ReaderResult<Vec<VocabWordStatus>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                "SELECT lemma, mastered_at, updated_at
                   FROM vocab_words
                  ORDER BY lemma ASC",
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let rows = stmt
            .query_map([], |row| {
                Ok(VocabWordStatus {
                    lemma: row.get(0)?,
                    mastered_at: row.get(1)?,
                    updated_at: row.get(2)?,
                })
            })
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row.map_err(|e| ReaderError::Storage(e.to_string()))?);
        }
        Ok(out)
    }

    /// Inserts or updates one word-level mastery status (used by sync merge).
    pub fn vocab_upsert_word_status(&self, status: &VocabWordStatus) -> ReaderResult<()> {
        let conn = self.lock()?;
        conn.execute(
            "INSERT INTO vocab_words(lemma, created_at, updated_at, mastered_at)
             VALUES (?1, ?2, ?2, ?3)
             ON CONFLICT(lemma) DO UPDATE SET
                mastered_at = excluded.mastered_at,
                updated_at = excluded.updated_at",
            params![status.lemma, status.updated_at, status.mastered_at],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    /// Live source count for a lemma.
    pub fn vocab_count_for_lemma(&self, lemma: &str) -> ReaderResult<u32> {
        let conn = self.lock()?;
        let count: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM vocab_entries WHERE lemma = ?1 AND deleted_at IS NULL",
                params![lemma],
                |row| row.get(0),
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(count as u32)
    }

    /// Inserts or replaces a complete entry. Used by the sync merge, which
    /// already resolved conflicts and must be able to resurrect or update rows.
    pub fn vocab_upsert_entry(&self, entry: &VocabEntry) -> ReaderResult<()> {
        let mut conn = self.lock()?;
        let tx = conn
            .transaction()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute(
            "INSERT OR IGNORE INTO vocab_words(lemma, created_at, updated_at)
             VALUES (?1, ?2, ?2)",
            params![entry.lemma, entry.created_at],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute(
            "INSERT INTO vocab_entries(
                entry_id, lemma, book_id, locator, section_index, sentence, word_form,
                created_at, updated_at, deleted_at
             ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
             ON CONFLICT(entry_id) DO UPDATE SET
                lemma = excluded.lemma,
                book_id = excluded.book_id,
                locator = excluded.locator,
                section_index = excluded.section_index,
                sentence = excluded.sentence,
                word_form = excluded.word_form,
                updated_at = excluded.updated_at,
                deleted_at = excluded.deleted_at",
            params![
                entry.entry_id,
                entry.lemma,
                entry.book_id,
                entry.locator,
                entry.section_index,
                entry.sentence,
                entry.word_form,
                entry.created_at,
                entry.updated_at,
                entry.deleted_at
            ],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.commit()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    /// Historically trimmed a lemma down to 3 live sources. Sources are now
    /// unlimited per lemma, so this is kept as a no-op for sync callers.
    pub fn vocab_enforce_lemma_limit(
        &self,
        _lemma: &str,
        _now: i64,
    ) -> ReaderResult<Vec<(String, String)>> {
        Ok(Vec::new())
    }

    /// All lemmas that currently have at least one live source.
    pub fn vocab_lemmas(&self) -> ReaderResult<Vec<String>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                "SELECT DISTINCT lemma FROM vocab_entries WHERE deleted_at IS NULL ORDER BY lemma",
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let rows = stmt
            .query_map([], |row| row.get::<_, String>(0))
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row.map_err(|e| ReaderError::Storage(e.to_string()))?);
        }
        Ok(out)
    }

    /// Distinct `book_id`s of web-site sources present in `vocab_entries`.
    ///
    /// Used by the fallback that re-creates missing site-book rows. The normal
    /// discovery path is the remote `books/` listing in `reader-sync`.
    pub fn vocab_distinct_web_book_ids(&self) -> ReaderResult<Vec<String>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                "SELECT DISTINCT book_id FROM vocab_entries
                  WHERE deleted_at IS NULL AND book_id LIKE 'web:%'
                  ORDER BY book_id",
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let rows = stmt
            .query_map([], |row| row.get::<_, String>(0))
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row.map_err(|e| ReaderError::Storage(e.to_string()))?);
        }
        Ok(out)
    }
}

fn map_entry(row: &rusqlite::Row<'_>) -> rusqlite::Result<VocabEntry> {
    Ok(VocabEntry {
        entry_id: row.get(0)?,
        lemma: row.get(1)?,
        word_form: row.get(2)?,
        book_id: row.get(3)?,
        section_index: row.get(4)?,
        locator: row.get(5)?,
        sentence: row.get(6)?,
        created_at: row.get(7)?,
        updated_at: row.get(8)?,
        deleted_at: row.get(9)?,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::LibraryQuery;

    fn book(id: &str) -> reader_model::Book {
        reader_model::Book {
            book_id: id.to_string(),
            format: reader_model::BookFormat::Epub,
            title: format!("Book {id}"),
            author: "Author".to_string(),
            language: None,
            description: None,
            page_count: None,
            file_size: 1,
            original_filename: "b.epub".to_string(),
            local_path: None,
            cover_path: None,
            cover_sha256: None,
            reading_status: reader_model::ReadingStatus::Unread,
            group_name: None,
            progress_fraction: 0.0,
            has_file_on_remote: false,
            created_at: 1,
            updated_at: 1,
            meta_updated_at: 1,
            status_updated_at: 1,
            deleted_at: None,
        }
    }

    fn storage_with_books(ids: &[&str]) -> Storage {
        let db = Storage::open_in_memory().unwrap();
        for id in ids {
            db.upsert_book(&book(id)).unwrap();
        }
        db
    }

    #[test]
    fn web_site_books_are_hidden_from_every_library_surface() {
        let db = Storage::open_in_memory().unwrap();
        db.upsert_book(&book("bk1")).unwrap();
        let mut normal = book("bk2");
        normal.group_name = Some("Shelf".to_string());
        db.upsert_book(&normal).unwrap();
        db.upsert_book(&reader_model::web_site_book("web:medium.com", 5))
            .unwrap();

        // Library list: excluded by default, visible only when opted in.
        let default_ids: Vec<String> = db
            .list_books(&LibraryQuery::default())
            .unwrap()
            .into_iter()
            .map(|b| b.book_id)
            .collect();
        assert_eq!(default_ids.len(), 2);
        assert!(!default_ids.contains(&"web:medium.com".to_string()));

        let all_ids: Vec<String> = db
            .list_books(&LibraryQuery {
                include_web_sites: true,
                ..Default::default()
            })
            .unwrap()
            .into_iter()
            .map(|b| b.book_id)
            .collect();
        assert_eq!(all_ids.len(), 3);
        assert!(all_ids.contains(&"web:medium.com".to_string()));

        // Shelf picker: the reserved group must not become a filter option.
        let groups = db.list_groups().unwrap();
        assert_eq!(groups, vec!["Shelf".to_string()]);

        // Sidebar count: site books do not inflate the library size.
        assert_eq!(db.count_active_books().unwrap(), 2);
    }

    #[test]
    fn distinct_web_book_ids_ignore_deleted_and_regular_books() {
        let db = storage_with_books(&["bk1"]);
        // Site books must exist before sources can reference them (FK).
        for site in ["web:medium.com", "web:other.org"] {
            db.upsert_book(&reader_model::web_site_book(site, 1))
                .unwrap();
        }
        add(&db, "e1", "run", "bk1", "range:0:3", 1);
        add(
            &db,
            "e2",
            "run",
            "web:medium.com",
            "web|https://m/x|p1|T",
            2,
        );
        add(&db, "e3", "run", "web:other.org", "web|https://o/y|p2|T", 3);
        add(
            &db,
            "e4",
            "ran",
            "web:medium.com",
            "web|https://m/z|p3|T",
            4,
        );

        let ids = db.vocab_distinct_web_book_ids().unwrap();
        assert_eq!(
            ids,
            vec!["web:medium.com".to_string(), "web:other.org".to_string()]
        );

        // Soft-deleting the only other.org source drops it from the set.
        let other = db.vocab_entries_for_lemma("run").unwrap();
        let entry = other.iter().find(|e| e.book_id == "web:other.org").unwrap();
        db.vocab_remove_entry(&entry.entry_id, 9).unwrap();
        assert_eq!(
            db.vocab_distinct_web_book_ids().unwrap(),
            vec!["web:medium.com".to_string()]
        );
    }

    fn add(
        db: &Storage,
        id: &str,
        lemma: &str,
        book: &str,
        locator: &str,
        now: i64,
    ) -> VocabAddOutcome {
        db.vocab_add_entry(id, lemma, lemma, book, 0, locator, "A sentence.", now)
            .unwrap()
    }

    #[test]
    fn collecting_records_the_sentence_and_book() {
        let db = storage_with_books(&["b1"]);
        let VocabAddOutcome::Inserted(entry) = add(&db, "e1", "run", "b1", "range:1:4", 10) else {
            panic!("expected insert");
        };
        assert_eq!(entry.lemma, "run");
        assert_eq!(entry.sentence, "A sentence.");
        assert_eq!(entry.book_id, "b1");

        let listed = db.vocab_list_words().unwrap();
        assert_eq!(listed.len(), 1);
        assert_eq!(listed[0].count, 1);
        assert_eq!(listed[0].depth(), 1);
    }

    #[test]
    fn same_location_cannot_be_collected_twice() {
        let db = storage_with_books(&["b1"]);
        assert!(matches!(
            add(&db, "e1", "run", "b1", "range:1:4", 10),
            VocabAddOutcome::Inserted(_)
        ));
        assert_eq!(
            add(&db, "e2", "run", "b1", "range:1:4", 11),
            VocabAddOutcome::Duplicate
        );
        assert_eq!(db.vocab_count_for_lemma("run").unwrap(), 1);
    }

    #[test]
    fn a_lemma_can_accumulate_more_than_three_sources() {
        let db = storage_with_books(&["b1", "b2", "b3", "b4"]);
        assert!(matches!(
            add(&db, "e1", "run", "b1", "range:1:4", 10),
            VocabAddOutcome::Inserted(_)
        ));
        assert!(matches!(
            add(&db, "e2", "run", "b2", "range:5:8", 11),
            VocabAddOutcome::Inserted(_)
        ));
        assert!(matches!(
            add(&db, "e3", "run", "b3", "range:9:12", 12),
            VocabAddOutcome::Inserted(_)
        ));
        assert!(matches!(
            add(&db, "e4", "run", "b4", "range:13:16", 13),
            VocabAddOutcome::Inserted(_)
        ));
        assert_eq!(db.vocab_count_for_lemma("run").unwrap(), 4);
        assert_eq!(db.vocab_list_words().unwrap()[0].depth(), 3);
    }

    #[test]
    fn removing_a_source_frees_a_slot_and_allows_recollecting_the_same_location() {
        let db = storage_with_books(&["b1"]);
        add(&db, "e1", "run", "b1", "range:1:4", 10);
        assert!(db.vocab_remove_entry("e1", 20).unwrap());

        // Soft-deleted rows must not block the partial unique index.
        assert!(matches!(
            add(&db, "e2", "run", "b1", "range:1:4", 21),
            VocabAddOutcome::Inserted(_)
        ));
        assert_eq!(db.vocab_count_for_lemma("run").unwrap(), 1);
    }

    #[test]
    fn removing_an_unknown_entry_reports_false() {
        let db = storage_with_books(&["b1"]);
        assert!(!db.vocab_remove_entry("nope", 1).unwrap());
    }

    #[test]
    fn a_lemma_with_no_sources_disappears_from_the_list() {
        let db = storage_with_books(&["b1"]);
        add(&db, "e1", "rose", "b1", "range:0:4", 10);
        assert_eq!(db.vocab_list_words().unwrap().len(), 1);
        db.vocab_remove_entry("e1", 20).unwrap();
        assert!(db.vocab_list_words().unwrap().is_empty());
        assert!(db.vocab_lemmas().unwrap().is_empty());
    }

    #[test]
    fn collecting_against_a_missing_book_is_rejected() {
        let db = storage_with_books(&["b1"]);
        assert_eq!(
            add(&db, "e1", "run", "ghost", "range:1:4", 10),
            VocabAddOutcome::BookNotFound
        );
    }

    #[test]
    fn enforcing_limit_keeps_all_entries_when_unlimited() {
        let db = storage_with_books(&["b1", "b2", "b3", "b4", "b5"]);
        for (i, book_id) in ["b1", "b2", "b3", "b4"].iter().enumerate() {
            let now = 10 + i as i64;
            db.vocab_upsert_entry(&VocabEntry {
                entry_id: format!("e{i}"),
                lemma: "run".to_string(),
                word_form: "run".to_string(),
                book_id: (*book_id).to_string(),
                section_index: 0,
                locator: format!("range:{i}:{}", i + 1),
                sentence: format!("Sentence {i}"),
                created_at: now,
                updated_at: now,
                deleted_at: None,
            })
            .unwrap();
        }
        assert_eq!(db.vocab_count_for_lemma("run").unwrap(), 4);

        let trimmed = db.vocab_enforce_lemma_limit("run", 100).unwrap();
        assert!(trimmed.is_empty());
        assert_eq!(db.vocab_count_for_lemma("run").unwrap(), 4);
    }

    #[test]
    fn entries_for_book_can_include_deleted_rows_for_sync() {
        let db = storage_with_books(&["b1"]);
        add(&db, "e1", "run", "b1", "range:1:4", 10);
        db.vocab_remove_entry("e1", 20).unwrap();

        assert!(db.vocab_entries_for_book("b1", false).unwrap().is_empty());
        let all = db.vocab_entries_for_book("b1", true).unwrap();
        assert_eq!(all.len(), 1);
        assert_eq!(all[0].deleted_at, Some(20));
    }

    #[test]
    fn repeated_forms_resolve_to_the_same_lemma_slot() {
        let db = storage_with_books(&["b1", "b2"]);
        // `running` and `ran` were both normalized to `run` by the core layer,
        // so they share the three-source budget.
        add(&db, "e1", "run", "b1", "range:1:4", 10);
        add(&db, "e2", "run", "b2", "range:1:4", 11);
        assert_eq!(db.vocab_count_for_lemma("run").unwrap(), 2);
    }
}
