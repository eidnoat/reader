use crate::migrations::apply_migrations;
use reader_model::{
    AssetKind, Book, BookFormat, BookNote, BookProgress, ChineseConversionMode, CustomAsset,
    DeviceFormFactor, HighlightStyle, NoteType, PdfCropInsets, ReaderError, ReaderResult,
    ReadingStatus, SearchHit, ShelfState, TtsAudioArtifact, TtsWordBoundary, TxtChapterSpan,
    ViewSettings,
};
use rusqlite::{params, Connection, OptionalExtension};
use std::path::Path;
use std::sync::Mutex;

#[derive(Debug, Clone, Copy, Default)]
pub enum LibrarySort {
    #[default]
    UpdatedDesc,
    CreatedDesc,
    TitleAsc,
    AuthorAsc,
}

#[derive(Debug, Clone, Default)]
pub struct LibraryQuery {
    pub search: Option<String>,
    pub format: Option<BookFormat>,
    pub status: Option<ReadingStatus>,
    pub group_name: Option<String>,
    /// When true, restricts results to books that do not belong to any shelf.
    pub ungrouped_only: bool,
    pub sort: LibrarySort,
    pub include_deleted: bool,
    /// Include virtual site books created by the browser extension
    /// (`group_name = '__web_site__'`).
    ///
    /// Defaults to `false`, so every library surface filters them out without
    /// opting in. Only maintenance scans that must see every row — currently
    /// the sync engine — set this to `true`.
    pub include_web_sites: bool,
}

pub struct Storage {
    conn: Mutex<Connection>,
}

impl Storage {
    pub fn open(db_path: &Path) -> ReaderResult<Self> {
        if let Some(parent) = db_path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let mut conn =
            Connection::open(db_path).map_err(|e| ReaderError::Storage(e.to_string()))?;
        apply_migrations(&mut conn)?;
        Ok(Self {
            conn: Mutex::new(conn),
        })
    }

    pub fn open_in_memory() -> ReaderResult<Self> {
        let mut conn =
            Connection::open_in_memory().map_err(|e| ReaderError::Storage(e.to_string()))?;
        apply_migrations(&mut conn)?;
        Ok(Self {
            conn: Mutex::new(conn),
        })
    }

    pub(crate) fn lock(&self) -> ReaderResult<std::sync::MutexGuard<'_, Connection>> {
        self.conn
            .lock()
            .map_err(|_| ReaderError::Storage("database mutex poisoned".to_string()))
    }

    pub fn schema_version(&self) -> ReaderResult<u32> {
        let conn = self.lock()?;
        conn.query_row("PRAGMA user_version;", [], |row| row.get(0))
            .map_err(|e| ReaderError::Storage(e.to_string()))
    }

    pub fn upsert_book(&self, book: &Book) -> ReaderResult<()> {
        let conn = self.lock()?;
        conn.execute(
            r#"
            INSERT INTO books (
                book_id, format, title, author, language, description, page_count, file_size,
                original_filename, local_path, cover_path, cover_sha256, reading_status, group_name,
                progress_fraction, has_file_on_remote, created_at, updated_at, meta_updated_at,
                status_updated_at, deleted_at
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19, ?20, ?21)
            ON CONFLICT(book_id) DO UPDATE SET
                format = excluded.format,
                title = excluded.title,
                author = excluded.author,
                language = excluded.language,
                description = excluded.description,
                page_count = excluded.page_count,
                file_size = excluded.file_size,
                original_filename = excluded.original_filename,
                local_path = COALESCE(excluded.local_path, books.local_path),
                cover_path = COALESCE(excluded.cover_path, books.cover_path),
                cover_sha256 = COALESCE(excluded.cover_sha256, books.cover_sha256),
                reading_status = excluded.reading_status,
                group_name = excluded.group_name,
                progress_fraction = excluded.progress_fraction,
                has_file_on_remote = excluded.has_file_on_remote,
                created_at = excluded.created_at,
                updated_at = excluded.updated_at,
                meta_updated_at = excluded.meta_updated_at,
                status_updated_at = excluded.status_updated_at,
                deleted_at = excluded.deleted_at
            "#,
            params![
                book.book_id,
                book.format.as_str(),
                book.title,
                book.author,
                book.language,
                book.description,
                book.page_count,
                book.file_size as i64,
                book.original_filename,
                book.local_path,
                book.cover_path,
                book.cover_sha256,
                book.reading_status.as_str(),
                book.group_name,
                book.progress_fraction,
                book.has_file_on_remote as i32,
                book.created_at,
                book.updated_at,
                book.meta_updated_at,
                book.status_updated_at,
                book.deleted_at,
            ],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn get_book(&self, book_id: &str) -> ReaderResult<Option<Book>> {
        let conn = self.lock()?;
        conn.query_row(
            r#"
            SELECT book_id, format, title, author, language, description, page_count, file_size,
                   original_filename, local_path, cover_path, cover_sha256, reading_status,
                   group_name, progress_fraction, has_file_on_remote, created_at, updated_at,
                   meta_updated_at, status_updated_at, deleted_at
            FROM books WHERE book_id = ?1
            "#,
            params![book_id],
            row_to_book,
        )
        .optional()
        .map_err(|e| ReaderError::Storage(e.to_string()))
    }

    pub fn list_books(&self, query: &LibraryQuery) -> ReaderResult<Vec<Book>> {
        let conn = self.lock()?;
        let order_by = match query.sort {
            LibrarySort::UpdatedDesc => "updated_at DESC",
            LibrarySort::CreatedDesc => "created_at DESC",
            LibrarySort::TitleAsc => "title COLLATE NOCASE ASC",
            LibrarySort::AuthorAsc => "author COLLATE NOCASE ASC",
        };
        let sql = format!(
            r#"
            SELECT book_id, format, title, author, language, description, page_count, file_size,
                   original_filename, local_path, cover_path, cover_sha256, reading_status,
                   group_name, progress_fraction, has_file_on_remote, created_at, updated_at,
                   meta_updated_at, status_updated_at, deleted_at
            FROM books
            WHERE (?1 = 1 OR deleted_at IS NULL)
              AND (?2 IS NULL OR format = ?2)
              AND (?3 IS NULL OR reading_status = ?3)
              AND (?4 IS NULL OR group_name = ?4)
              AND (?5 = 0 OR group_name IS NULL OR TRIM(group_name) = '')
              AND (?6 IS NULL OR title LIKE ?6 ESCAPE '\' OR author LIKE ?6 ESCAPE '\')
              AND (?7 = 1 OR ((group_name IS NULL OR group_name != '__web_site__') AND book_id NOT LIKE 'web:%'))
            ORDER BY {order_by}
            "#
        );
        let like_pattern = query
            .search
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(|s| format!("%{}%", escape_like(s)));

        let mut stmt = conn
            .prepare(&sql)
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let rows = stmt
            .query_map(
                params![
                    query.include_deleted as i32,
                    query.format.map(|f| f.as_str()),
                    query.status.map(|s| s.as_str()),
                    // `ungrouped_only` takes precedence over a concrete shelf name.
                    query
                        .group_name
                        .as_deref()
                        .filter(|_| !query.ungrouped_only),
                    query.ungrouped_only as i32,
                    like_pattern.as_deref(),
                    query.include_web_sites as i32,
                ],
                row_to_book,
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?;

        let mut out = Vec::new();
        for row in rows {
            out.push(row.map_err(|e| ReaderError::Storage(e.to_string()))?);
        }
        Ok(out)
    }

    pub fn count_active_books(&self) -> ReaderResult<u32> {
        let conn = self.lock()?;
        conn.query_row(
            "SELECT COUNT(*) FROM books WHERE deleted_at IS NULL AND (group_name IS NULL OR group_name != '__web_site__') AND book_id NOT LIKE 'web:%'",
            [],
            |row| row.get::<_, u32>(0),
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))
    }

    pub fn save_txt_index(
        &self,
        book_id: &str,
        encoding: &str,
        custom_regex: Option<&str>,
        chapters: &[TxtChapterSpan],
    ) -> ReaderResult<()> {
        let mut conn = self.lock()?;
        let tx = conn
            .transaction()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute(
            r#"
            INSERT INTO txt_meta(book_id, encoding, custom_regex)
            VALUES (?1, ?2, ?3)
            ON CONFLICT(book_id) DO UPDATE SET
                encoding = excluded.encoding,
                custom_regex = excluded.custom_regex
            "#,
            params![book_id, encoding, custom_regex],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute(
            "DELETE FROM txt_chapters WHERE book_id = ?1",
            params![book_id],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        {
            let mut stmt = tx
                .prepare(
                    "INSERT INTO txt_chapters(book_id, chapter_index, title, start_byte, end_byte, is_volume) VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
                )
                .map_err(|e| ReaderError::Storage(e.to_string()))?;
            for c in chapters {
                stmt.execute(params![
                    book_id,
                    c.chapter_index,
                    c.title,
                    c.start_byte as i64,
                    c.end_byte as i64,
                    c.is_volume as i32,
                ])
                .map_err(|e| ReaderError::Storage(e.to_string()))?;
            }
        }
        tx.commit()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn get_txt_chapter(
        &self,
        book_id: &str,
        chapter_index: u32,
    ) -> ReaderResult<Option<TxtChapterSpan>> {
        let conn = self.lock()?;
        conn.query_row(
            "SELECT chapter_index, title, start_byte, end_byte, is_volume FROM txt_chapters WHERE book_id = ?1 AND chapter_index = ?2",
            params![book_id, chapter_index],
            |row| {
                Ok(TxtChapterSpan {
                    chapter_index: row.get(0)?,
                    title: row.get(1)?,
                    start_byte: row.get::<_, i64>(2)? as u64,
                    end_byte: row.get::<_, i64>(3)? as u64,
                    is_volume: row.get::<_, i32>(4)? != 0,
                })
            },
        )
        .optional()
        .map_err(|e| ReaderError::Storage(e.to_string()))
    }

    pub fn list_txt_chapters(&self, book_id: &str) -> ReaderResult<Vec<TxtChapterSpan>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                "SELECT chapter_index, title, start_byte, end_byte, is_volume FROM txt_chapters WHERE book_id = ?1 ORDER BY chapter_index ASC",
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let rows = stmt
            .query_map(params![book_id], |row| {
                Ok(TxtChapterSpan {
                    chapter_index: row.get(0)?,
                    title: row.get(1)?,
                    start_byte: row.get::<_, i64>(2)? as u64,
                    end_byte: row.get::<_, i64>(3)? as u64,
                    is_volume: row.get::<_, i32>(4)? != 0,
                })
            })
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row.map_err(|e| ReaderError::Storage(e.to_string()))?);
        }
        Ok(out)
    }

    pub fn upsert_progress(&self, progress: &BookProgress) -> ReaderResult<()> {
        let mut conn = self.lock()?;
        let tx = conn
            .transaction()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute(
            r#"
            INSERT INTO book_progress(book_id, section_index, locator, fraction, page_current, page_total, updated_at, device_id)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
            ON CONFLICT(book_id) DO UPDATE SET
                section_index = excluded.section_index,
                locator = excluded.locator,
                fraction = excluded.fraction,
                page_current = excluded.page_current,
                page_total = excluded.page_total,
                updated_at = excluded.updated_at,
                device_id = excluded.device_id
            "#,
            params![
                progress.book_id,
                progress.section_index,
                progress.locator,
                progress.fraction,
                progress.page_current,
                progress.page_total,
                progress.updated_at,
                progress.device_id,
            ],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute(
            "UPDATE books SET progress_fraction = ?2, updated_at = MAX(updated_at, ?3) WHERE book_id = ?1",
            params![progress.book_id, progress.fraction, progress.updated_at],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.commit()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn get_progress(&self, book_id: &str) -> ReaderResult<Option<BookProgress>> {
        let conn = self.lock()?;
        conn.query_row(
            "SELECT book_id, section_index, locator, fraction, page_current, page_total, updated_at, device_id FROM book_progress WHERE book_id = ?1",
            params![book_id],
            |row| {
                Ok(BookProgress {
                    book_id: row.get(0)?,
                    section_index: row.get(1)?,
                    locator: row.get(2)?,
                    fraction: row.get(3)?,
                    page_current: row.get(4)?,
                    page_total: row.get(5)?,
                    updated_at: row.get(6)?,
                    device_id: row.get(7)?,
                })
            },
        )
        .optional()
        .map_err(|e| ReaderError::Storage(e.to_string()))
    }

    pub fn upsert_note(&self, note: &BookNote) -> ReaderResult<()> {
        self.upsert_notes(std::slice::from_ref(note))
    }

    /// Insert or update multiple notes atomically within a single SQLite transaction.
    pub fn upsert_notes(&self, notes: &[BookNote]) -> ReaderResult<()> {
        if notes.is_empty() {
            return Ok(());
        }
        let mut conn = self.lock()?;
        let tx = conn
            .transaction()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let mut active_book_updates: std::collections::HashMap<&str, i64> =
            std::collections::HashMap::new();
        {
            let mut stmt = tx
                .prepare(
                    r#"
                    INSERT INTO book_notes(note_id, book_id, note_type, section_index, locator, quote_text, note_text, color, style, created_at, updated_at, deleted_at)
                    VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)
                    ON CONFLICT(note_id) DO UPDATE SET
                        section_index = excluded.section_index,
                        locator = excluded.locator,
                        quote_text = excluded.quote_text,
                        note_text = excluded.note_text,
                        color = excluded.color,
                        style = excluded.style,
                        updated_at = excluded.updated_at,
                        deleted_at = excluded.deleted_at
                    "#,
                )
                .map_err(|e| ReaderError::Storage(e.to_string()))?;
            for note in notes {
                stmt.execute(params![
                    note.note_id,
                    note.book_id,
                    note.note_type.as_str(),
                    note.section_index,
                    note.locator,
                    note.quote_text,
                    note.note_text,
                    note.color,
                    note.style.as_str(),
                    note.created_at,
                    note.updated_at,
                    note.deleted_at,
                ])
                .map_err(|e| ReaderError::Storage(e.to_string()))?;
                if note.deleted_at.is_none() {
                    active_book_updates
                        .entry(note.book_id.as_str())
                        .and_modify(|ts| *ts = (*ts).max(note.updated_at))
                        .or_insert(note.updated_at);
                }
            }
        }
        if !active_book_updates.is_empty() {
            let mut book_stmt = tx
                .prepare("UPDATE books SET updated_at = MAX(updated_at, ?2) WHERE book_id = ?1")
                .map_err(|e| ReaderError::Storage(e.to_string()))?;
            for (book_id, max_ts) in active_book_updates {
                book_stmt
                    .execute(params![book_id, max_ts])
                    .map_err(|e| ReaderError::Storage(e.to_string()))?;
            }
        }
        tx.commit()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn list_notes(&self, book_id: &str, include_deleted: bool) -> ReaderResult<Vec<BookNote>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                r#"
                SELECT note_id, book_id, note_type, section_index, locator, quote_text, note_text,
                       color, style, created_at, updated_at, deleted_at
                FROM book_notes
                WHERE book_id = ?1 AND (?2 = 1 OR deleted_at IS NULL)
                ORDER BY section_index ASC, created_at ASC
                "#,
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let rows = stmt
            .query_map(params![book_id, include_deleted as i32], |row| {
                Ok(BookNote {
                    note_id: row.get(0)?,
                    book_id: row.get(1)?,
                    note_type: NoteType::from_db_str(&row.get::<_, String>(2)?),
                    section_index: row.get(3)?,
                    locator: row.get(4)?,
                    quote_text: row.get(5)?,
                    note_text: row.get(6)?,
                    color: row.get(7)?,
                    style: HighlightStyle::from_db_str(&row.get::<_, String>(8)?),
                    created_at: row.get(9)?,
                    updated_at: row.get(10)?,
                    deleted_at: row.get(11)?,
                })
            })
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row.map_err(|e| ReaderError::Storage(e.to_string()))?);
        }
        Ok(out)
    }

    pub fn get_view_settings(&self, scope: &str) -> ReaderResult<Option<ViewSettings>> {
        let conn = self.lock()?;
        let raw: Option<String> = conn
            .query_row(
                "SELECT profile_json FROM view_settings WHERE scope = ?1",
                params![scope],
                |row| row.get(0),
            )
            .optional()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        match raw {
            Some(json) => Ok(Some(serde_json::from_str(&json)?)),
            None => Ok(None),
        }
    }

    pub fn save_view_settings(
        &self,
        scope: &str,
        settings: &ViewSettings,
        updated_at: i64,
    ) -> ReaderResult<()> {
        let json = serde_json::to_string(settings)?;
        let conn = self.lock()?;
        conn.execute(
            r#"
            INSERT INTO view_settings(scope, profile_json, updated_at)
            VALUES (?1, ?2, ?3)
            ON CONFLICT(scope) DO UPDATE SET
                profile_json = excluded.profile_json,
                updated_at = excluded.updated_at
            "#,
            params![scope, json, updated_at],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn clear_book_view_settings(&self, book_id: &str) -> ReaderResult<()> {
        let conn = self.lock()?;
        let scope = format!("book:{book_id}");
        conn.execute("DELETE FROM view_settings WHERE scope = ?1", params![scope])
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn get_effective_view_settings(
        &self,
        form_factor: DeviceFormFactor,
        book_id: Option<&str>,
    ) -> ReaderResult<ViewSettings> {
        let mut settings = if let Some(id) = book_id {
            let book_scope = format!("book:{id}");
            if let Some(book_settings) = self.get_view_settings(&book_scope)? {
                book_settings
            } else if let Some(global) = self.get_view_settings(form_factor.global_scope())? {
                global
            } else {
                ViewSettings::default_for(form_factor)
            }
        } else if let Some(global) = self.get_view_settings(form_factor.global_scope())? {
            global
        } else {
            ViewSettings::default_for(form_factor)
        };
        if let Some(id) = book_id {
            if let Some((mode, _)) = self.get_book_chinese_conversion(id)? {
                settings.chinese_conversion = mode;
            }
        }
        Ok(settings)
    }

    pub fn get_book_chinese_conversion(
        &self,
        book_id: &str,
    ) -> ReaderResult<Option<(ChineseConversionMode, i64)>> {
        let conn = self.lock()?;
        let row: Option<(String, i64)> = conn
            .query_row(
                "SELECT mode, updated_at FROM book_chinese_conversion WHERE book_id = ?1",
                params![book_id],
                |row| Ok((row.get::<_, String>(0)?, row.get::<_, i64>(1)?)),
            )
            .optional()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(row.map(|(raw, ts)| (ChineseConversionMode::from_db_str(&raw), ts)))
    }

    pub fn save_book_chinese_conversion(
        &self,
        book_id: &str,
        mode: ChineseConversionMode,
        updated_at: i64,
    ) -> ReaderResult<()> {
        let conn = self.lock()?;
        conn.execute(
            r#"
            INSERT INTO book_chinese_conversion(book_id, mode, updated_at)
            VALUES (?1, ?2, ?3)
            ON CONFLICT(book_id) DO UPDATE SET
                mode = excluded.mode,
                updated_at = excluded.updated_at
            "#,
            params![book_id, mode.as_str(), updated_at],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    fn pdf_crop_flow(is_scrolled: bool) -> &'static str {
        if is_scrolled {
            "scrolled"
        } else {
            "paginated"
        }
    }

    pub fn get_book_pdf_crop(
        &self,
        book_id: &str,
        is_scrolled: bool,
    ) -> ReaderResult<Option<(PdfCropInsets, i64)>> {
        let conn = self.lock()?;
        conn.query_row(
            "SELECT top, bottom, left, right, updated_at FROM book_pdf_crop WHERE book_id = ?1 AND flow = ?2",
            params![book_id, Self::pdf_crop_flow(is_scrolled)],
            |row| {
                let crop = PdfCropInsets {
                    top: row.get(0)?,
                    bottom: row.get(1)?,
                    left: row.get(2)?,
                    right: row.get(3)?,
                }
                .clamped();
                Ok((crop, row.get(4)?))
            },
        )
        .optional()
        .map_err(|e| ReaderError::Storage(e.to_string()))
    }

    #[allow(clippy::type_complexity)]
    pub fn get_book_pdf_crops(
        &self,
        book_id: &str,
    ) -> ReaderResult<(Option<(PdfCropInsets, i64)>, Option<(PdfCropInsets, i64)>)> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                "SELECT flow, top, bottom, left, right, updated_at FROM book_pdf_crop WHERE book_id = ?1",
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let rows = stmt
            .query_map(params![book_id], |row| {
                let flow: String = row.get(0)?;
                let crop = PdfCropInsets {
                    top: row.get(1)?,
                    bottom: row.get(2)?,
                    left: row.get(3)?,
                    right: row.get(4)?,
                }
                .clamped();
                let updated_at: i64 = row.get(5)?;
                Ok((flow, crop, updated_at))
            })
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let mut paginated = None;
        let mut scrolled = None;
        for row in rows {
            let (flow, crop, updated_at) = row.map_err(|e| ReaderError::Storage(e.to_string()))?;
            if flow == "scrolled" {
                scrolled = Some((crop, updated_at));
            } else if flow == "paginated" {
                paginated = Some((crop, updated_at));
            }
        }
        Ok((paginated, scrolled))
    }

    pub fn save_book_pdf_crop(
        &self,
        book_id: &str,
        is_scrolled: bool,
        crop: PdfCropInsets,
        updated_at: i64,
    ) -> ReaderResult<()> {
        let clamped = crop.clamped();
        let conn = self.lock()?;
        conn.execute(
            r#"
            INSERT INTO book_pdf_crop(book_id, flow, top, bottom, left, right, updated_at)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
            ON CONFLICT(book_id, flow) DO UPDATE SET
                top = excluded.top,
                bottom = excluded.bottom,
                left = excluded.left,
                right = excluded.right,
                updated_at = excluded.updated_at
            "#,
            params![
                book_id,
                Self::pdf_crop_flow(is_scrolled),
                clamped.top,
                clamped.bottom,
                clamped.left,
                clamped.right,
                updated_at,
            ],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn migrate_book_pdf_crop_if_absent(
        &self,
        book_id: &str,
        is_scrolled: bool,
        crop: PdfCropInsets,
    ) -> ReaderResult<()> {
        let clamped = crop.clamped();
        if clamped.is_empty() {
            return Ok(());
        }
        let conn = self.lock()?;
        conn.execute(
            r#"
            INSERT OR IGNORE INTO book_pdf_crop(book_id, flow, top, bottom, left, right, updated_at)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, 1)
            "#,
            params![
                book_id,
                Self::pdf_crop_flow(is_scrolled),
                clamped.top,
                clamped.bottom,
                clamped.left,
                clamped.right,
            ],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn get_book_tts_rate(&self, book_id: &str) -> ReaderResult<Option<(f64, i64)>> {
        let conn = self.lock()?;
        conn.query_row(
            "SELECT rate, updated_at FROM book_tts_settings WHERE book_id = ?1",
            params![book_id],
            |row| Ok((row.get::<_, f64>(0)?, row.get::<_, i64>(1)?)),
        )
        .optional()
        .map_err(|e| ReaderError::Storage(e.to_string()))
    }

    pub fn save_book_tts_rate(
        &self,
        book_id: &str,
        rate: f64,
        updated_at: i64,
    ) -> ReaderResult<()> {
        let conn = self.lock()?;
        conn.execute(
            r#"
            INSERT INTO book_tts_settings(book_id, rate, updated_at)
            VALUES (?1, ?2, ?3)
            ON CONFLICT(book_id) DO UPDATE SET
                rate = excluded.rate,
                updated_at = excluded.updated_at
            "#,
            params![book_id, rate, updated_at],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn upsert_custom_asset(&self, asset: &CustomAsset) -> ReaderResult<()> {
        let conn = self.lock()?;
        conn.execute(
            r#"
            INSERT INTO custom_assets(asset_id, kind, name, family, file_path, created_at)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6)
            ON CONFLICT(asset_id) DO UPDATE SET
                name = excluded.name,
                family = excluded.family,
                file_path = excluded.file_path
            "#,
            params![
                asset.asset_id,
                asset.kind.as_str(),
                asset.name,
                asset.family,
                asset.file_path,
                asset.created_at,
            ],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn list_custom_assets(&self, kind: AssetKind) -> ReaderResult<Vec<CustomAsset>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                "SELECT asset_id, kind, name, family, file_path, created_at FROM custom_assets WHERE kind = ?1 ORDER BY created_at DESC",
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let rows = stmt
            .query_map(params![kind.as_str()], |row| {
                Ok(CustomAsset {
                    asset_id: row.get(0)?,
                    kind: AssetKind::from_db_str(&row.get::<_, String>(1)?),
                    name: row.get(2)?,
                    family: row.get(3)?,
                    file_path: row.get(4)?,
                    created_at: row.get(5)?,
                })
            })
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row.map_err(|e| ReaderError::Storage(e.to_string()))?);
        }
        Ok(out)
    }

    pub fn get_tts_cache(
        &self,
        cache_key: &str,
        now_ms: i64,
    ) -> ReaderResult<Option<TtsAudioArtifact>> {
        let conn = self.lock()?;
        let row: Option<(String, String)> = conn
            .query_row(
                "SELECT audio_path, boundaries_json FROM tts_cache WHERE cache_key = ?1",
                params![cache_key],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        match row {
            Some((audio_path, boundaries_json)) => {
                let _ = conn.execute(
                    "UPDATE tts_cache SET last_used_at = ?2 WHERE cache_key = ?1",
                    params![cache_key, now_ms],
                );
                let boundaries: Vec<TtsWordBoundary> = serde_json::from_str(&boundaries_json)?;
                Ok(Some(TtsAudioArtifact {
                    cache_key: cache_key.to_string(),
                    audio_path,
                    boundaries,
                }))
            }
            None => Ok(None),
        }
    }

    pub fn put_tts_cache(
        &self,
        artifact: &TtsAudioArtifact,
        voice_id: &str,
        byte_size: u64,
        now_ms: i64,
        max_bytes: u64,
    ) -> ReaderResult<Vec<String>> {
        let boundaries_json = serde_json::to_string(&artifact.boundaries)?;
        let mut conn = self.lock()?;
        let tx = conn
            .transaction()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute(
            r#"
            INSERT INTO tts_cache(cache_key, voice_id, audio_path, boundaries_json, byte_size, last_used_at)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6)
            ON CONFLICT(cache_key) DO UPDATE SET
                audio_path = excluded.audio_path,
                boundaries_json = excluded.boundaries_json,
                byte_size = excluded.byte_size,
                last_used_at = excluded.last_used_at
            "#,
            params![
                artifact.cache_key,
                voice_id,
                artifact.audio_path,
                boundaries_json,
                byte_size as i64,
                now_ms,
            ],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;

        let mut total_bytes: u64 =
            tx.query_row(
                "SELECT COALESCE(SUM(byte_size), 0) FROM tts_cache",
                [],
                |r| r.get::<_, i64>(0),
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))? as u64;

        let mut evicted_paths = Vec::new();
        if total_bytes > max_bytes {
            let candidates: Vec<(String, String, u64)> = {
                let mut stmt = tx
                    .prepare(
                        "SELECT cache_key, audio_path, byte_size FROM tts_cache WHERE cache_key != ?1 ORDER BY last_used_at ASC",
                    )
                    .map_err(|e| ReaderError::Storage(e.to_string()))?;
                let rows = stmt
                    .query_map(params![artifact.cache_key], |r| {
                        Ok((r.get(0)?, r.get(1)?, r.get::<_, i64>(2)? as u64))
                    })
                    .map_err(|e| ReaderError::Storage(e.to_string()))?;
                let mut vec = Vec::new();
                for r in rows {
                    vec.push(r.map_err(|e| ReaderError::Storage(e.to_string()))?);
                }
                vec
            };
            for (k, path, sz) in candidates {
                if total_bytes <= max_bytes {
                    break;
                }
                tx.execute("DELETE FROM tts_cache WHERE cache_key = ?1", params![k])
                    .map_err(|e| ReaderError::Storage(e.to_string()))?;
                total_bytes = total_bytes.saturating_sub(sz);
                evicted_paths.push(path);
            }
        }
        tx.commit()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(evicted_paths)
    }

    pub fn index_fts_section(
        &self,
        book_id: &str,
        section_index: u32,
        content: &str,
    ) -> ReaderResult<()> {
        let mut conn = self.lock()?;
        let tx = conn
            .transaction()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute(
            "DELETE FROM book_fts WHERE book_id = ?1 AND section_index = ?2",
            params![book_id, section_index],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute(
            "INSERT INTO book_fts(book_id, section_index, content) VALUES (?1, ?2, ?3)",
            params![book_id, section_index, content],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.commit()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn search_book_fts(&self, book_id: &str, query: &str) -> ReaderResult<Vec<SearchHit>> {
        let trimmed = query.trim();
        if trimmed.is_empty() {
            return Ok(Vec::new());
        }
        let escaped = format!("\"{}\"", trimmed.replace('"', "\"\""));
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                r#"
                SELECT section_index, snippet(book_fts, 2, '[', ']', '...', 18)
                FROM book_fts
                WHERE book_id = ?1 AND book_fts MATCH ?2
                ORDER BY section_index ASC
                LIMIT 100
                "#,
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let rows = stmt
            .query_map(params![book_id, escaped], |row| {
                Ok(SearchHit {
                    section_index: row.get(0)?,
                    snippet: row.get(1)?,
                    match_offset: 0,
                })
            })
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row.map_err(|e| ReaderError::Storage(e.to_string()))?);
        }
        Ok(out)
    }

    pub fn list_book_fts_sections(&self, book_id: &str) -> ReaderResult<Vec<(u32, String)>> {
        let mut out = Vec::new();
        self.visit_book_fts_sections(book_id, |sec_idx, content| {
            out.push((sec_idx, content.to_string()));
            true
        })?;
        Ok(out)
    }

    pub fn visit_book_fts_sections<F>(&self, book_id: &str, mut on_section: F) -> ReaderResult<()>
    where
        F: FnMut(u32, &str) -> bool,
    {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                "SELECT section_index, content FROM book_fts WHERE book_id = ?1 ORDER BY section_index ASC",
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let mut rows = stmt
            .query(params![book_id])
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        while let Some(row) = rows
            .next()
            .map_err(|e| ReaderError::Storage(e.to_string()))?
        {
            let sec_idx: u32 = row
                .get(0)
                .map_err(|e| ReaderError::Storage(e.to_string()))?;
            let content = row
                .get_ref(1)
                .map_err(|e| ReaderError::Storage(e.to_string()))?
                .as_str()
                .map_err(|e| ReaderError::Storage(e.to_string()))?;
            if !on_section(sec_idx, content) {
                break;
            }
        }
        Ok(())
    }

    pub fn get_sync_kv(&self, key: &str) -> ReaderResult<Option<String>> {
        let conn = self.lock()?;
        conn.query_row(
            "SELECT value FROM sync_kv WHERE key = ?1",
            params![key],
            |r| r.get(0),
        )
        .optional()
        .map_err(|e| ReaderError::Storage(e.to_string()))
    }

    pub fn set_sync_kv(&self, key: &str, value: &str) -> ReaderResult<()> {
        let conn = self.lock()?;
        conn.execute(
            "INSERT INTO sync_kv(key, value) VALUES (?1, ?2) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            params![key, value],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn delete_sync_kv(&self, key: &str) -> ReaderResult<()> {
        let conn = self.lock()?;
        conn.execute("DELETE FROM sync_kv WHERE key = ?1", params![key])
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn get_shelf_state(&self) -> ReaderResult<ShelfState> {
        const SHELF_STATE_KEY: &str = "shelf.state";
        let Some(raw) = self.get_sync_kv(SHELF_STATE_KEY)? else {
            return Ok(ShelfState::default());
        };
        if raw.trim().is_empty() {
            return Ok(ShelfState::default());
        }
        Ok(serde_json::from_str(&raw)?)
    }

    pub fn save_shelf_state(&self, state: &ShelfState) -> ReaderResult<()> {
        const SHELF_STATE_KEY: &str = "shelf.state";
        let json = serde_json::to_string(state)?;
        self.set_sync_kv(SHELF_STATE_KEY, &json)
    }

    pub fn get_txt_meta(&self, book_id: &str) -> ReaderResult<Option<(String, Option<String>)>> {
        let conn = self.lock()?;
        conn.query_row(
            "SELECT encoding, custom_regex FROM txt_meta WHERE book_id = ?1",
            params![book_id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()
        .map_err(|e| ReaderError::Storage(e.to_string()))
    }

    pub fn list_groups(&self) -> ReaderResult<Vec<String>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                "SELECT DISTINCT group_name FROM books WHERE deleted_at IS NULL AND group_name IS NOT NULL AND TRIM(group_name) != '' AND group_name != '__web_site__' AND book_id NOT LIKE 'web:%' ORDER BY group_name COLLATE NOCASE ASC",
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let rows = stmt
            .query_map([], |r| r.get::<_, String>(0))
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row.map_err(|e| ReaderError::Storage(e.to_string()))?);
        }
        Ok(out)
    }

    #[allow(clippy::too_many_arguments)]
    pub fn update_book_metadata(
        &self,
        book_id: &str,
        title: &str,
        author: &str,
        description: Option<&str>,
        group_name: Option<&str>,
        reading_status: ReadingStatus,
        now_ms: i64,
    ) -> ReaderResult<Book> {
        let normalized_desc = description.map(str::trim).filter(|s| !s.is_empty());
        let normalized_group = group_name.map(str::trim).filter(|s| !s.is_empty());
        let rows_affected = {
            let conn = self.lock()?;
            conn.execute(
                r#"
                UPDATE books
                SET title = ?2,
                    author = ?3,
                    description = ?4,
                    group_name = ?5,
                    reading_status = ?6,
                    meta_updated_at = MAX(meta_updated_at + 1, ?7),
                    status_updated_at = MAX(status_updated_at + 1, ?7),
                    updated_at = MAX(updated_at, ?7)
                WHERE book_id = ?1 AND deleted_at IS NULL
                "#,
                params![
                    book_id,
                    title.trim(),
                    author.trim(),
                    normalized_desc,
                    normalized_group,
                    reading_status.as_str(),
                    now_ms,
                ],
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?
        };
        if rows_affected == 0 {
            return Err(ReaderError::NotFound(format!("book not found: {book_id}")));
        }
        self.get_book(book_id)?
            .ok_or_else(|| ReaderError::NotFound(format!("book not found: {book_id}")))
    }

    pub fn soft_delete_book(
        &self,
        book_id: &str,
        now_ms: i64,
        clear_local_path: bool,
        bump_meta_timestamp: bool,
    ) -> ReaderResult<()> {
        let conn = self.lock()?;
        let sql = match (clear_local_path, bump_meta_timestamp) {
            (true, true) => {
                "UPDATE books SET deleted_at = ?2, updated_at = ?2, local_path = NULL, cover_path = NULL, cover_sha256 = NULL, meta_updated_at = MAX(meta_updated_at + 1, ?2), has_file_on_remote = 0 WHERE book_id = ?1"
            }
            (true, false) => {
                "UPDATE books SET deleted_at = ?2, updated_at = ?2, local_path = NULL, cover_path = NULL, cover_sha256 = NULL WHERE book_id = ?1"
            }
            (false, true) => {
                "UPDATE books SET deleted_at = ?2, updated_at = ?2, meta_updated_at = MAX(meta_updated_at + 1, ?2), has_file_on_remote = 0 WHERE book_id = ?1"
            }
            (false, false) => {
                "UPDATE books SET deleted_at = ?2, updated_at = ?2 WHERE book_id = ?1"
            }
        };
        conn.execute(sql, params![book_id, now_ms])
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn purge_book_data(&self, book_id: &str) -> ReaderResult<()> {
        let mut conn = self.lock()?;
        let tx = conn
            .transaction()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute(
            "DELETE FROM book_progress WHERE book_id = ?1",
            params![book_id],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute(
            "DELETE FROM book_notes WHERE book_id = ?1",
            params![book_id],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute("DELETE FROM txt_meta WHERE book_id = ?1", params![book_id])
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute(
            "DELETE FROM txt_chapters WHERE book_id = ?1",
            params![book_id],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute("DELETE FROM book_fts WHERE book_id = ?1", params![book_id])
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute(
            "DELETE FROM book_tts_settings WHERE book_id = ?1",
            params![book_id],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute(
            "DELETE FROM book_chinese_conversion WHERE book_id = ?1",
            params![book_id],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute(
            "DELETE FROM book_translation_lang WHERE book_id = ?1",
            params![book_id],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute(
            "DELETE FROM book_pdf_crop WHERE book_id = ?1",
            params![book_id],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let book_scope = format!("book:{book_id}");
        tx.execute(
            "DELETE FROM view_settings WHERE scope = ?1",
            params![book_scope],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute(
            "UPDATE books SET progress_fraction = 0.0, reading_status = 'unread', group_name = NULL, cover_sha256 = NULL WHERE book_id = ?1",
            params![book_id],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.commit()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn clear_book_fts(&self, book_id: &str) -> ReaderResult<()> {
        let conn = self.lock()?;
        conn.execute("DELETE FROM book_fts WHERE book_id = ?1", params![book_id])
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn replace_book_fts_sections(
        &self,
        book_id: &str,
        sections: &[(u32, String)],
    ) -> ReaderResult<()> {
        self.replace_book_fts_sections_streaming(book_id, |push| {
            for (idx, content) in sections {
                push(*idx, content)?;
            }
            Ok(())
        })?;
        Ok(())
    }

    pub fn replace_book_fts_sections_streaming<F>(
        &self,
        book_id: &str,
        feed: F,
    ) -> ReaderResult<usize>
    where
        F: FnOnce(&mut dyn FnMut(u32, &str) -> ReaderResult<()>) -> ReaderResult<()>,
    {
        let mut conn = self.lock()?;
        let tx = conn
            .transaction()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute("DELETE FROM book_fts WHERE book_id = ?1", params![book_id])
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let mut inserted = 0usize;
        {
            let mut stmt = tx
                .prepare(
                    "INSERT INTO book_fts(book_id, section_index, content) VALUES (?1, ?2, ?3)",
                )
                .map_err(|e| ReaderError::Storage(e.to_string()))?;
            let mut push = |idx: u32, content: &str| -> ReaderResult<()> {
                let trimmed = content.trim();
                if trimmed.is_empty() {
                    return Ok(());
                }
                stmt.execute(params![book_id, idx, trimmed])
                    .map_err(|e| ReaderError::Storage(e.to_string()))?;
                inserted += 1;
                Ok(())
            };
            feed(&mut push)?;
        }
        tx.commit()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let _ = conn.execute_batch("PRAGMA shrink_memory;");
        Ok(inserted)
    }

    /// Append a chunk of FTS sections for an active book; returns `Ok(false)` and writes nothing
    /// if the book was missing or soft-deleted.
    pub fn append_book_fts_sections(
        &self,
        book_id: &str,
        sections: &[(u32, String)],
    ) -> ReaderResult<bool> {
        let mut conn = self.lock()?;
        let tx = conn
            .transaction()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let active: Option<i64> = tx
            .query_row(
                "SELECT 1 FROM books WHERE book_id = ?1 AND deleted_at IS NULL LIMIT 1",
                params![book_id],
                |r| r.get(0),
            )
            .optional()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        if active.is_none() {
            return Ok(false);
        }
        if !sections.is_empty() {
            let mut stmt = tx
                .prepare(
                    "INSERT INTO book_fts(book_id, section_index, content) VALUES (?1, ?2, ?3)",
                )
                .map_err(|e| ReaderError::Storage(e.to_string()))?;
            for (idx, content) in sections {
                let trimmed = content.trim();
                if trimmed.is_empty() {
                    continue;
                }
                stmt.execute(params![book_id, idx, trimmed])
                    .map_err(|e| ReaderError::Storage(e.to_string()))?;
            }
        }
        tx.commit()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(true)
    }

    pub fn shrink_memory(&self) {
        if let Ok(conn) = self.lock() {
            let _ = conn.execute_batch("PRAGMA shrink_memory;");
        }
    }

    pub fn soft_delete_note(&self, note_id: &str, now_ms: i64) -> ReaderResult<()> {
        let conn = self.lock()?;
        conn.execute(
            "UPDATE book_notes SET deleted_at = ?2, updated_at = ?2 WHERE note_id = ?1",
            params![note_id, now_ms],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn has_book_view_settings(&self, book_id: &str) -> ReaderResult<bool> {
        let conn = self.lock()?;
        let scope = format!("book:{book_id}");
        let exists: Option<i64> = conn
            .query_row(
                "SELECT 1 FROM view_settings WHERE scope = ?1 LIMIT 1",
                params![scope],
                |r| r.get(0),
            )
            .optional()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(exists.is_some())
    }

    pub fn get_custom_asset(&self, asset_id: &str) -> ReaderResult<Option<CustomAsset>> {
        let conn = self.lock()?;
        conn.query_row(
            "SELECT asset_id, kind, name, family, file_path, created_at FROM custom_assets WHERE asset_id = ?1",
            params![asset_id],
            |row| {
                Ok(CustomAsset {
                    asset_id: row.get(0)?,
                    kind: AssetKind::from_db_str(&row.get::<_, String>(1)?),
                    name: row.get(2)?,
                    family: row.get(3)?,
                    file_path: row.get(4)?,
                    created_at: row.get(5)?,
                })
            },
        )
        .optional()
        .map_err(|e| ReaderError::Storage(e.to_string()))
    }

    pub fn delete_custom_asset(&self, asset_id: &str) -> ReaderResult<()> {
        let conn = self.lock()?;
        conn.execute(
            "DELETE FROM custom_assets WHERE asset_id = ?1",
            params![asset_id],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn update_book_reading_status(
        &self,
        book_id: &str,
        status: ReadingStatus,
        now_ms: i64,
    ) -> ReaderResult<()> {
        let conn = self.lock()?;
        conn.execute(
            "UPDATE books SET reading_status = ?2, status_updated_at = ?3, updated_at = MAX(updated_at, ?3) WHERE book_id = ?1",
            params![book_id, status.as_str(), now_ms],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn update_book_cover(
        &self,
        book_id: &str,
        cover_path: &str,
        cover_sha256: &str,
        now_ms: i64,
    ) -> ReaderResult<Book> {
        let rows_affected = {
            let conn = self.lock()?;
            conn.execute(
                r#"
                UPDATE books
                SET cover_path = ?2,
                    cover_sha256 = ?3,
                    meta_updated_at = ?4,
                    updated_at = ?4
                WHERE book_id = ?1 AND deleted_at IS NULL
                "#,
                params![book_id, cover_path, cover_sha256, now_ms],
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?
        };
        if rows_affected == 0 {
            return Err(ReaderError::NotFound(format!("book not found: {book_id}")));
        }
        self.get_book(book_id)?
            .ok_or_else(|| ReaderError::NotFound(format!("book not found: {book_id}")))
    }

    pub fn get_tts_cache_stats(&self) -> ReaderResult<(u64, u32)> {
        let conn = self.lock()?;
        conn.query_row(
            "SELECT COALESCE(SUM(byte_size), 0), COUNT(*) FROM tts_cache",
            [],
            |r| Ok((r.get::<_, i64>(0)? as u64, r.get::<_, u32>(1)?)),
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))
    }

    pub fn clear_tts_cache(&self) -> ReaderResult<Vec<String>> {
        let mut conn = self.lock()?;
        let tx = conn
            .transaction()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        let paths: Vec<String> = {
            let mut stmt = tx
                .prepare("SELECT audio_path FROM tts_cache")
                .map_err(|e| ReaderError::Storage(e.to_string()))?;
            let rows = stmt
                .query_map([], |r| r.get::<_, String>(0))
                .map_err(|e| ReaderError::Storage(e.to_string()))?;
            let mut out = Vec::new();
            for row in rows {
                out.push(row.map_err(|e| ReaderError::Storage(e.to_string()))?);
            }
            out
        };
        tx.execute("DELETE FROM tts_cache", [])
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.commit()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(paths)
    }

    pub fn get_book_translation_lang(&self, book_id: &str) -> ReaderResult<Option<(String, i64)>> {
        let conn = self.lock()?;
        conn.query_row(
            "SELECT target_lang, updated_at FROM book_translation_lang WHERE book_id = ?1",
            params![book_id],
            |row| Ok((row.get::<_, String>(0)?, row.get::<_, i64>(1)?)),
        )
        .optional()
        .map_err(|e| ReaderError::Storage(e.to_string()))
    }

    pub fn save_book_translation_lang(
        &self,
        book_id: &str,
        target_lang: &str,
        updated_at: i64,
    ) -> ReaderResult<()> {
        let conn = self.lock()?;
        conn.execute(
            r#"
            INSERT INTO book_translation_lang(book_id, target_lang, updated_at)
            VALUES (?1, ?2, ?3)
            ON CONFLICT(book_id) DO UPDATE SET
                target_lang = excluded.target_lang,
                updated_at = excluded.updated_at
            "#,
            params![book_id, target_lang, updated_at],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn get_translation_cache(
        &self,
        cache_key: &str,
        now_ms: i64,
    ) -> ReaderResult<Option<String>> {
        let conn = self.lock()?;
        let row: Option<String> = conn
            .query_row(
                "SELECT translated FROM translation_cache WHERE cache_key = ?1",
                params![cache_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        if row.is_some() {
            conn.execute(
                "UPDATE translation_cache SET last_used_at = ?2 WHERE cache_key = ?1",
                params![cache_key, now_ms],
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        }
        Ok(row)
    }

    #[allow(clippy::too_many_arguments)]
    pub fn put_translation_cache(
        &self,
        cache_key: &str,
        source_lang: &str,
        target_lang: &str,
        provider_sig: &str,
        translated: &str,
        now_ms: i64,
        max_bytes: u64,
    ) -> ReaderResult<()> {
        let byte_size = translated.len() as i64;
        let mut conn = self.lock()?;
        let tx = conn
            .transaction()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        tx.execute(
            r#"
            INSERT INTO translation_cache(
                cache_key, source_lang, target_lang, provider_sig, translated, byte_size, last_used_at
            )
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
            ON CONFLICT(cache_key) DO UPDATE SET
                source_lang = excluded.source_lang,
                target_lang = excluded.target_lang,
                provider_sig = excluded.provider_sig,
                translated = excluded.translated,
                byte_size = excluded.byte_size,
                last_used_at = excluded.last_used_at
            "#,
            params![
                cache_key,
                source_lang,
                target_lang,
                provider_sig,
                translated,
                byte_size,
                now_ms,
            ],
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))?;

        let mut total_bytes: u64 =
            tx.query_row(
                "SELECT COALESCE(SUM(byte_size), 0) FROM translation_cache",
                [],
                |r| r.get::<_, i64>(0),
            )
            .map_err(|e| ReaderError::Storage(e.to_string()))? as u64;

        if total_bytes > max_bytes {
            let candidates: Vec<(String, u64)> = {
                let mut stmt = tx
                    .prepare(
                        "SELECT cache_key, byte_size FROM translation_cache WHERE cache_key != ?1 ORDER BY last_used_at ASC",
                    )
                    .map_err(|e| ReaderError::Storage(e.to_string()))?;
                let rows = stmt
                    .query_map(params![cache_key], |r| {
                        Ok((r.get(0)?, r.get::<_, i64>(1)? as u64))
                    })
                    .map_err(|e| ReaderError::Storage(e.to_string()))?;
                let mut vec = Vec::new();
                for r in rows {
                    vec.push(r.map_err(|e| ReaderError::Storage(e.to_string()))?);
                }
                vec
            };
            for (k, sz) in candidates {
                if total_bytes <= max_bytes {
                    break;
                }
                tx.execute(
                    "DELETE FROM translation_cache WHERE cache_key = ?1",
                    params![k],
                )
                .map_err(|e| ReaderError::Storage(e.to_string()))?;
                total_bytes = total_bytes.saturating_sub(sz);
            }
        }

        tx.commit()
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(())
    }

    pub fn get_translation_cache_stats(&self) -> ReaderResult<(u64, u32)> {
        let conn = self.lock()?;
        conn.query_row(
            "SELECT COALESCE(SUM(byte_size), 0), COUNT(*) FROM translation_cache",
            [],
            |r| Ok((r.get::<_, i64>(0)? as u64, r.get::<_, u32>(1)?)),
        )
        .map_err(|e| ReaderError::Storage(e.to_string()))
    }

    pub fn clear_translation_cache(&self) -> ReaderResult<u32> {
        let conn = self.lock()?;
        let affected = conn
            .execute("DELETE FROM translation_cache", [])
            .map_err(|e| ReaderError::Storage(e.to_string()))?;
        Ok(affected as u32)
    }
}

fn row_to_book(row: &rusqlite::Row<'_>) -> rusqlite::Result<Book> {
    let fmt_str: String = row.get(1)?;
    let status_str: String = row.get(12)?;
    Ok(Book {
        book_id: row.get(0)?,
        format: BookFormat::from_db_str(&fmt_str).unwrap_or(BookFormat::Txt),
        title: row.get(2)?,
        author: row.get(3)?,
        language: row.get(4)?,
        description: row.get(5)?,
        page_count: row.get(6)?,
        file_size: row.get::<_, i64>(7)? as u64,
        original_filename: row.get(8)?,
        local_path: row.get(9)?,
        cover_path: row.get(10)?,
        cover_sha256: row.get(11)?,
        reading_status: ReadingStatus::from_db_str(&status_str),
        group_name: row.get(13)?,
        progress_fraction: row.get(14)?,
        has_file_on_remote: row.get::<_, i32>(15)? != 0,
        created_at: row.get(16)?,
        updated_at: row.get(17)?,
        meta_updated_at: row.get(18)?,
        status_updated_at: row.get(19)?,
        deleted_at: row.get(20)?,
    })
}

fn escape_like(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for ch in input.chars() {
        match ch {
            '\\' | '%' | '_' => {
                out.push('\\');
                out.push(ch);
            }
            _ => out.push(ch),
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_book(id: &str) -> Book {
        Book {
            book_id: id.to_string(),
            format: BookFormat::Epub,
            title: "Three Body".to_string(),
            author: "Liu Cixin".to_string(),
            language: Some("zh".to_string()),
            description: None,
            page_count: Some(300),
            file_size: 1024,
            original_filename: "three_body.epub".to_string(),
            local_path: Some("/books/three_body.epub".to_string()),
            cover_path: None,
            cover_sha256: None,
            reading_status: ReadingStatus::Reading,
            group_name: Some("SciFi".to_string()),
            progress_fraction: 0.25,
            has_file_on_remote: false,
            created_at: 100,
            updated_at: 200,
            meta_updated_at: 100,
            status_updated_at: 150,
            deleted_at: None,
        }
    }

    #[test]
    fn migration_and_book_crud_work() {
        let db = Storage::open_in_memory().unwrap();
        assert_eq!(db.schema_version().unwrap(), 6);
        let book = sample_book("0123456789abcdef0123456789abcdef");
        db.upsert_book(&book).unwrap();
        let loaded = db.get_book(&book.book_id).unwrap().unwrap();
        assert_eq!(loaded, book);
        assert_eq!(db.count_active_books().unwrap(), 1);
    }

    #[test]
    fn ungrouped_only_query_matches_books_without_shelf() {
        let db = Storage::open_in_memory().unwrap();
        let grouped = sample_book("b_grouped");
        db.upsert_book(&grouped).unwrap();

        let mut ungrouped = sample_book("b_ungrouped");
        ungrouped.group_name = None;
        db.upsert_book(&ungrouped).unwrap();

        let mut blank = sample_book("b_blank");
        blank.group_name = Some("   ".to_string());
        db.upsert_book(&blank).unwrap();

        let all = db
            .list_books(&LibraryQuery {
                ungrouped_only: true,
                sort: LibrarySort::TitleAsc,
                ..Default::default()
            })
            .unwrap();
        let mut ids: Vec<&str> = all.iter().map(|b| b.book_id.as_str()).collect();
        ids.sort_unstable();
        assert_eq!(ids, vec!["b_blank", "b_ungrouped"]);

        // A concrete shelf name is ignored while `ungrouped_only` is set.
        let scoped = db
            .list_books(&LibraryQuery {
                group_name: Some("SciFi".to_string()),
                ungrouped_only: true,
                ..Default::default()
            })
            .unwrap();
        assert_eq!(scoped.len(), 2);

        let shelf = db
            .list_books(&LibraryQuery {
                group_name: Some("SciFi".to_string()),
                ..Default::default()
            })
            .unwrap();
        assert_eq!(shelf.len(), 1);
        assert_eq!(shelf[0].book_id, "b_grouped");
    }

    #[test]
    fn view_settings_three_layer_resolution() {
        let db = Storage::open_in_memory().unwrap();
        let phone_default = db
            .get_effective_view_settings(DeviceFormFactor::Phone, Some("b1"))
            .unwrap();
        assert_eq!(phone_default, ViewSettings::default_for_phone());

        let mut custom_tablet = ViewSettings::default_for_tablet();
        custom_tablet.font_size_sp = 26.0;
        db.save_view_settings(DeviceFormFactor::Tablet.global_scope(), &custom_tablet, 10)
            .unwrap();

        let tablet_resolved = db
            .get_effective_view_settings(DeviceFormFactor::Tablet, Some("b1"))
            .unwrap();
        assert_eq!(tablet_resolved.font_size_sp, 26.0);

        let mut per_book = custom_tablet.clone();
        per_book.font_size_sp = 17.0;
        db.save_view_settings("book:b1", &per_book, 20).unwrap();
        let book_resolved = db
            .get_effective_view_settings(DeviceFormFactor::Tablet, Some("b1"))
            .unwrap();
        assert_eq!(book_resolved.font_size_sp, 17.0);

        db.clear_book_view_settings("b1").unwrap();
        let reverted = db
            .get_effective_view_settings(DeviceFormFactor::Tablet, Some("b1"))
            .unwrap();
        assert_eq!(reverted.font_size_sp, 26.0);
    }

    #[test]
    fn fts5_search_and_tts_lru_eviction() {
        let db = Storage::open_in_memory().unwrap();
        let b = sample_book("b_fts");
        db.upsert_book(&b).unwrap();
        db.index_fts_section(
            &b.book_id,
            0,
            "Rust makes native readers fast and reliable.",
        )
        .unwrap();
        let hits = db.search_book_fts(&b.book_id, "native").unwrap();
        assert_eq!(hits.len(), 1);
        assert!(hits[0].snippet.contains("[native]"));

        let a1 = TtsAudioArtifact {
            cache_key: "k1".into(),
            audio_path: "/tmp/1.mp3".into(),
            boundaries: vec![],
        };
        let a2 = TtsAudioArtifact {
            cache_key: "k2".into(),
            audio_path: "/tmp/2.mp3".into(),
            boundaries: vec![],
        };
        db.put_tts_cache(&a1, "zh-CN-XiaoxiaoNeural", 60, 100, 100)
            .unwrap();
        let evicted = db
            .put_tts_cache(&a2, "zh-CN-XiaoxiaoNeural", 60, 200, 100)
            .unwrap();
        assert_eq!(evicted, vec!["/tmp/1.mp3".to_string()]);
        assert!(db.get_tts_cache("k1", 300).unwrap().is_none());
        assert!(db.get_tts_cache("k2", 300).unwrap().is_some());

        let (bytes, count) = db.get_tts_cache_stats().unwrap();
        assert_eq!(bytes, 60);
        assert_eq!(count, 1);
        let cleared = db.clear_tts_cache().unwrap();
        assert_eq!(cleared, vec!["/tmp/2.mp3".to_string()]);
        assert_eq!(db.get_tts_cache_stats().unwrap(), (0, 0));

        let updated = db
            .update_book_cover("b_fts", "/tmp/new_cover.jpg", "abc123", 999)
            .unwrap();
        assert_eq!(updated.cover_path.as_deref(), Some("/tmp/new_cover.jpg"));
        assert_eq!(updated.cover_sha256.as_deref(), Some("abc123"));
    }

    #[test]
    fn soft_delete_modes_preserve_or_bump_meta_timestamp() {
        let db = Storage::open_in_memory().unwrap();
        let mut local_only = sample_book("b_del_local");
        local_only.has_file_on_remote = true;
        local_only.meta_updated_at = 500;
        db.upsert_book(&local_only).unwrap();

        db.soft_delete_book("b_del_local", 700, true, false)
            .unwrap();
        let after_local = db.get_book("b_del_local").unwrap().unwrap();
        assert_eq!(after_local.deleted_at, Some(700));
        assert!(after_local.local_path.is_none());
        assert!(after_local.cover_path.is_none());
        assert_eq!(after_local.meta_updated_at, 500);
        assert!(after_local.has_file_on_remote);

        let mut cloud = sample_book("b_del_cloud");
        cloud.has_file_on_remote = true;
        cloud.meta_updated_at = 1000;
        db.upsert_book(&cloud).unwrap();

        db.soft_delete_book("b_del_cloud", 800, true, true).unwrap();
        let after_cloud = db.get_book("b_del_cloud").unwrap().unwrap();
        assert_eq!(after_cloud.deleted_at, Some(800));
        assert!(after_cloud.local_path.is_none());
        assert_eq!(after_cloud.meta_updated_at, 1001);
        assert!(!after_cloud.has_file_on_remote);
    }

    #[test]
    fn purge_book_data_clears_progress_notes_fts_settings_and_resets_book_fields() {
        let db = Storage::open_in_memory().unwrap();
        let mut b = sample_book("b_purge");
        b.cover_sha256 = Some("cov_sha".into());
        db.upsert_book(&b).unwrap();
        db.upsert_progress(&BookProgress {
            book_id: "b_purge".into(),
            section_index: 3,
            locator: "char:450".into(),
            fraction: 0.65,
            page_current: 12,
            page_total: 20,
            updated_at: 500,
            device_id: "dev".into(),
        })
        .unwrap();
        db.upsert_note(&BookNote {
            note_id: "n_purge".into(),
            book_id: "b_purge".into(),
            note_type: NoteType::Note,
            section_index: 1,
            locator: "range:1:5".into(),
            quote_text: Some("quote".into()),
            note_text: Some("note".into()),
            color: "yellow".into(),
            style: HighlightStyle::Highlight,
            created_at: 100,
            updated_at: 100,
            deleted_at: None,
        })
        .unwrap();
        db.index_fts_section("b_purge", 0, "purgeable keyword")
            .unwrap();
        db.save_view_settings("book:b_purge", &ViewSettings::default_for_phone(), 100)
            .unwrap();

        db.purge_book_data("b_purge").unwrap();

        assert!(db.get_progress("b_purge").unwrap().is_none());
        assert!(db.list_notes("b_purge", true).unwrap().is_empty());
        assert!(db
            .search_book_fts("b_purge", "purgeable")
            .unwrap()
            .is_empty());
        assert!(!db.has_book_view_settings("b_purge").unwrap());
        let cleaned = db.get_book("b_purge").unwrap().unwrap();
        assert_eq!(cleaned.progress_fraction, 0.0);
        assert_eq!(cleaned.reading_status, ReadingStatus::Unread);
        assert!(cleaned.group_name.is_none());
        assert!(cleaned.cover_sha256.is_none());
    }

    #[test]
    fn get_txt_chapter_returns_exact_span_or_none() {
        let db = Storage::open_in_memory().unwrap();
        db.upsert_book(&sample_book("b_txt")).unwrap();
        let spans = vec![
            TxtChapterSpan {
                chapter_index: 0,
                title: "序章".into(),
                start_byte: 0,
                end_byte: 120,
                is_volume: false,
            },
            TxtChapterSpan {
                chapter_index: 1,
                title: "第一章".into(),
                start_byte: 120,
                end_byte: 450,
                is_volume: false,
            },
        ];
        db.save_txt_index("b_txt", "UTF-8", None, &spans).unwrap();

        let ch1 = db.get_txt_chapter("b_txt", 1).unwrap().unwrap();
        assert_eq!(ch1.title, "第一章");
        assert_eq!(ch1.start_byte, 120);
        assert_eq!(ch1.end_byte, 450);
        assert!(db.get_txt_chapter("b_txt", 99).unwrap().is_none());
        assert!(db.get_txt_chapter("nonexistent", 0).unwrap().is_none());
    }

    #[test]
    fn upsert_notes_inserts_and_updates_atomically() {
        let db = Storage::open_in_memory().unwrap();
        db.upsert_book(&sample_book("b_notes")).unwrap();

        db.upsert_notes(&[]).unwrap();
        assert!(db.list_notes("b_notes", true).unwrap().is_empty());

        let n1 = BookNote {
            note_id: "n1".into(),
            book_id: "b_notes".into(),
            note_type: NoteType::Highlight,
            section_index: 0,
            locator: "range:1:4".into(),
            quote_text: Some("first".into()),
            note_text: None,
            color: "yellow".into(),
            style: HighlightStyle::Highlight,
            created_at: 100,
            updated_at: 100,
            deleted_at: None,
        };
        let n2 = BookNote {
            note_id: "n2".into(),
            book_id: "b_notes".into(),
            note_type: NoteType::Bookmark,
            section_index: 2,
            locator: "char:10".into(),
            quote_text: Some("bm".into()),
            note_text: None,
            color: "yellow".into(),
            style: HighlightStyle::Highlight,
            created_at: 200,
            updated_at: 200,
            deleted_at: None,
        };
        db.upsert_notes(&[n1.clone(), n2]).unwrap();
        assert_eq!(db.list_notes("b_notes", false).unwrap().len(), 2);

        let mut n1_updated = n1;
        n1_updated.note_type = NoteType::Note;
        n1_updated.note_text = Some("edited".into());
        n1_updated.updated_at = 300;
        let n3 = BookNote {
            note_id: "n3".into(),
            book_id: "b_notes".into(),
            note_type: NoteType::Note,
            section_index: 3,
            locator: "range:2:8".into(),
            quote_text: Some("third".into()),
            note_text: Some("added".into()),
            color: "blue".into(),
            style: HighlightStyle::Underline,
            created_at: 300,
            updated_at: 300,
            deleted_at: None,
        };
        db.upsert_notes(&[n1_updated, n3]).unwrap();

        let all = db.list_notes("b_notes", false).unwrap();
        assert_eq!(all.len(), 3);
        let got_n1 = all.iter().find(|n| n.note_id == "n1").unwrap();
        assert_eq!(got_n1.note_text.as_deref(), Some("edited"));
        assert_eq!(got_n1.updated_at, 300);
    }

    #[test]
    fn upsert_notes_updates_book_updated_at_for_active_notes_only() {
        let db = Storage::open_in_memory().unwrap();
        let mut book = sample_book("b_note_ts");
        book.updated_at = 200;
        db.upsert_book(&book).unwrap();

        let older_active = BookNote {
            note_id: "n_older".into(),
            book_id: book.book_id.clone(),
            note_type: NoteType::Bookmark,
            section_index: 0,
            locator: "char:0".into(),
            quote_text: None,
            note_text: None,
            color: "yellow".into(),
            style: HighlightStyle::Highlight,
            created_at: 100,
            updated_at: 150,
            deleted_at: None,
        };
        db.upsert_notes(&[older_active]).unwrap();
        assert_eq!(db.get_book(&book.book_id).unwrap().unwrap().updated_at, 200);

        let newer_active = BookNote {
            note_id: "n_newer".into(),
            book_id: book.book_id.clone(),
            note_type: NoteType::Note,
            section_index: 1,
            locator: "range:1:5".into(),
            quote_text: Some("quote".into()),
            note_text: Some("note".into()),
            color: "yellow".into(),
            style: HighlightStyle::Highlight,
            created_at: 350,
            updated_at: 350,
            deleted_at: None,
        };
        db.upsert_notes(&[newer_active]).unwrap();
        assert_eq!(db.get_book(&book.book_id).unwrap().unwrap().updated_at, 350);

        let deleted_tombstone = BookNote {
            note_id: "n_deleted".into(),
            book_id: book.book_id.clone(),
            note_type: NoteType::Highlight,
            section_index: 2,
            locator: "range:6:9".into(),
            quote_text: Some("del".into()),
            note_text: None,
            color: "yellow".into(),
            style: HighlightStyle::Highlight,
            created_at: 400,
            updated_at: 500,
            deleted_at: Some(500),
        };
        db.upsert_notes(&[deleted_tombstone]).unwrap();
        assert_eq!(db.get_book(&book.book_id).unwrap().unwrap().updated_at, 350);
    }

    #[test]
    fn fts_streaming_index_and_visit_supports_early_exit() {
        let db = Storage::open_in_memory().unwrap();
        let b = sample_book("b_stream_fts");
        db.upsert_book(&b).unwrap();

        let count = db
            .replace_book_fts_sections_streaming(&b.book_id, |push| {
                push(0, "  ")?;
                push(1, "Alpha chapter text")?;
                push(2, "Beta chapter text")?;
                push(3, "Gamma chapter text")?;
                Ok(())
            })
            .unwrap();
        assert_eq!(count, 3);

        let mut visited = Vec::new();
        db.visit_book_fts_sections(&b.book_id, |sec, content| {
            visited.push((sec, content.to_string()));
            sec < 2
        })
        .unwrap();
        assert_eq!(
            visited,
            vec![
                (1, "Alpha chapter text".to_string()),
                (2, "Beta chapter text".to_string()),
            ]
        );
    }

    #[test]
    fn append_book_fts_sections_writes_active_and_rejects_deleted_book() {
        let db = Storage::open_in_memory().unwrap();
        let active = sample_book("b_append_active");
        db.upsert_book(&active).unwrap();

        let wrote = db
            .append_book_fts_sections(
                &active.book_id,
                &[
                    (0, "   ".to_string()),
                    (1, "First chunk".to_string()),
                    (2, "Second chunk".to_string()),
                ],
            )
            .unwrap();
        assert!(wrote);
        assert_eq!(
            db.list_book_fts_sections(&active.book_id).unwrap(),
            vec![
                (1, "First chunk".to_string()),
                (2, "Second chunk".to_string()),
            ]
        );

        db.soft_delete_book(&active.book_id, 999, false, false)
            .unwrap();
        let wrote_deleted = db
            .append_book_fts_sections(&active.book_id, &[(3, "Should not insert".to_string())])
            .unwrap();
        assert!(!wrote_deleted);
        assert_eq!(db.list_book_fts_sections(&active.book_id).unwrap().len(), 2);
        assert!(!db
            .append_book_fts_sections("missing_book", &[(0, "noop".to_string())])
            .unwrap());
    }

    #[test]
    fn book_chinese_conversion_overlays_effective_view_settings_and_survives_clear() {
        let db = Storage::open_in_memory().unwrap();
        let b = sample_book("b_conv");
        db.upsert_book(&b).unwrap();

        let mut tablet_global = ViewSettings::default_for_tablet();
        tablet_global.font_size_sp = 27.0;
        db.save_view_settings(DeviceFormFactor::Tablet.global_scope(), &tablet_global, 10)
            .unwrap();

        let mut book_override = tablet_global.clone();
        book_override.font_size_sp = 19.0;
        book_override.chinese_conversion = ChineseConversionMode::None;
        db.save_view_settings("book:b_conv", &book_override, 20)
            .unwrap();

        db.save_book_chinese_conversion("b_conv", ChineseConversionMode::S2T, 300)
            .unwrap();

        let effective = db
            .get_effective_view_settings(DeviceFormFactor::Tablet, Some("b_conv"))
            .unwrap();
        assert_eq!(effective.font_size_sp, 19.0);
        assert_eq!(effective.chinese_conversion, ChineseConversionMode::S2T);

        db.clear_book_view_settings("b_conv").unwrap();
        let after_clear = db
            .get_effective_view_settings(DeviceFormFactor::Tablet, Some("b_conv"))
            .unwrap();
        assert_eq!(after_clear.font_size_sp, 27.0);
        assert_eq!(after_clear.chinese_conversion, ChineseConversionMode::S2T);
        assert_eq!(db.get_book("b_conv").unwrap().unwrap().updated_at, 200);
    }

    #[test]
    fn book_pdf_crop_crud_migration_and_purge_work() {
        let db = Storage::open_in_memory().unwrap();
        let b = sample_book("b_pdf_crop");
        db.upsert_book(&b).unwrap();

        let pag = PdfCropInsets {
            top: 0.12,
            bottom: 0.08,
            left: 0.05,
            right: 0.06,
        };
        db.save_book_pdf_crop("b_pdf_crop", false, pag, 500)
            .unwrap();
        let scr = PdfCropInsets {
            top: 0.2,
            bottom: 0.1,
            left: 0.0,
            right: 0.0,
        };
        db.save_book_pdf_crop("b_pdf_crop", true, scr, 600).unwrap();

        let (got_pag, got_scr) = db.get_book_pdf_crops("b_pdf_crop").unwrap();
        assert_eq!(got_pag, Some((pag, 500)));
        assert_eq!(got_scr, Some((scr, 600)));

        // Legacy migration must not overwrite an existing crop row.
        db.migrate_book_pdf_crop_if_absent(
            "b_pdf_crop",
            false,
            PdfCropInsets {
                top: 0.4,
                bottom: 0.4,
                left: 0.0,
                right: 0.0,
            },
        )
        .unwrap();
        assert_eq!(
            db.get_book_pdf_crop("b_pdf_crop", false).unwrap(),
            Some((pag, 500))
        );

        // Explicit zero reset is persisted with the new timestamp.
        db.save_book_pdf_crop("b_pdf_crop", false, PdfCropInsets::default(), 700)
            .unwrap();
        assert_eq!(
            db.get_book_pdf_crop("b_pdf_crop", false).unwrap(),
            Some((PdfCropInsets::default(), 700))
        );
        assert_eq!(db.get_book("b_pdf_crop").unwrap().unwrap().updated_at, 200);

        // Purge clears per-book synced settings too.
        db.save_book_tts_rate("b_pdf_crop", 1.5, 800).unwrap();
        db.save_book_chinese_conversion("b_pdf_crop", ChineseConversionMode::T2S, 900)
            .unwrap();
        db.save_book_translation_lang("b_pdf_crop", "ja", 950)
            .unwrap();
        assert_eq!(
            db.get_book_translation_lang("b_pdf_crop").unwrap(),
            Some(("ja".to_string(), 950))
        );
        db.purge_book_data("b_pdf_crop").unwrap();
        assert!(db.get_book_tts_rate("b_pdf_crop").unwrap().is_none());
        assert!(db
            .get_book_chinese_conversion("b_pdf_crop")
            .unwrap()
            .is_none());
        assert!(db
            .get_book_translation_lang("b_pdf_crop")
            .unwrap()
            .is_none());
        assert_eq!(db.get_book_pdf_crops("b_pdf_crop").unwrap(), (None, None));
    }

    #[test]
    fn translation_cache_lru_eviction_and_clear() {
        let db = Storage::open_in_memory().unwrap();
        db.put_translation_cache("k1", "auto", "zh-Hans", "sig1", "123456", 100, 10)
            .unwrap();
        db.put_translation_cache("k2", "auto", "zh-Hans", "sig1", "abcdef", 200, 10)
            .unwrap();
        // k1 (6 bytes) + k2 (6 bytes) = 12 > 10 => k1 evicted
        assert!(db.get_translation_cache("k1", 250).unwrap().is_none());
        assert_eq!(
            db.get_translation_cache("k2", 250).unwrap().as_deref(),
            Some("abcdef")
        );
        assert_eq!(db.get_translation_cache_stats().unwrap(), (6, 1));
        assert_eq!(db.clear_translation_cache().unwrap(), 1);
        assert_eq!(db.get_translation_cache_stats().unwrap(), (0, 0));
    }
}
