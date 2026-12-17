use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "UPPERCASE")]
pub enum BookFormat {
    Txt,
    Epub,
    Pdf,
}

impl BookFormat {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Txt => "TXT",
            Self::Epub => "EPUB",
            Self::Pdf => "PDF",
        }
    }

    pub fn from_extension(ext: &str) -> Option<Self> {
        match ext
            .trim()
            .trim_start_matches('.')
            .to_ascii_lowercase()
            .as_str()
        {
            "txt" => Some(Self::Txt),
            "epub" => Some(Self::Epub),
            "pdf" => Some(Self::Pdf),
            _ => None,
        }
    }

    pub fn from_db_str(s: &str) -> Option<Self> {
        Self::from_extension(s)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ReadingStatus {
    #[default]
    Unread,
    Reading,
    Finished,
    Abandoned,
}

impl ReadingStatus {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Unread => "unread",
            Self::Reading => "reading",
            Self::Finished => "finished",
            Self::Abandoned => "abandoned",
        }
    }

    pub fn from_db_str(s: &str) -> Self {
        match s.trim().to_ascii_lowercase().as_str() {
            "reading" => Self::Reading,
            "finished" => Self::Finished,
            "abandoned" => Self::Abandoned,
            _ => Self::Unread,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Book {
    pub book_id: String,
    pub format: BookFormat,
    pub title: String,
    pub author: String,
    pub language: Option<String>,
    pub description: Option<String>,
    pub page_count: Option<u32>,
    pub file_size: u64,
    pub original_filename: String,
    pub local_path: Option<String>,
    pub cover_path: Option<String>,
    pub cover_sha256: Option<String>,
    pub reading_status: ReadingStatus,
    pub group_name: Option<String>,
    pub progress_fraction: f64,
    pub has_file_on_remote: bool,
    pub created_at: i64,
    pub updated_at: i64,
    pub meta_updated_at: i64,
    pub status_updated_at: i64,
    pub deleted_at: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BookProgress {
    pub book_id: String,
    pub section_index: u32,
    pub locator: String,
    pub fraction: f64,
    pub page_current: u32,
    pub page_total: u32,
    pub updated_at: i64,
    pub device_id: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum NoteType {
    Bookmark,
    Highlight,
    Note,
}

impl NoteType {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Bookmark => "bookmark",
            Self::Highlight => "highlight",
            Self::Note => "note",
        }
    }

    pub fn from_db_str(s: &str) -> Self {
        match s {
            "highlight" => Self::Highlight,
            "note" => Self::Note,
            _ => Self::Bookmark,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum HighlightStyle {
    #[default]
    Highlight,
    Underline,
}

impl HighlightStyle {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Highlight => "highlight",
            Self::Underline => "underline",
        }
    }

    pub fn from_db_str(s: &str) -> Self {
        match s {
            "underline" => Self::Underline,
            _ => Self::Highlight,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BookNote {
    pub note_id: String,
    pub book_id: String,
    pub note_type: NoteType,
    pub section_index: u32,
    pub locator: String,
    pub quote_text: Option<String>,
    pub note_text: Option<String>,
    pub color: String,
    pub style: HighlightStyle,
    pub created_at: i64,
    pub updated_at: i64,
    pub deleted_at: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TocItem {
    pub index: u32,
    pub title: String,
    pub href: String,
    pub level: u8,
    pub page: Option<u32>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TxtChapterSpan {
    pub chapter_index: u32,
    pub title: String,
    pub start_byte: u64,
    pub end_byte: u64,
    pub is_volume: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SearchHit {
    pub section_index: u32,
    pub snippet: String,
    pub match_offset: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct CustomAsset {
    pub asset_id: String,
    pub kind: AssetKind,
    pub name: String,
    pub family: Option<String>,
    pub file_path: String,
    pub created_at: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum AssetKind {
    Font,
    Texture,
}

impl AssetKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Font => "font",
            Self::Texture => "texture",
        }
    }

    pub fn from_db_str(s: &str) -> Self {
        match s {
            "texture" => Self::Texture,
            _ => Self::Font,
        }
    }
}

/// `books.group_name` reserved value marking a virtual site book created by the
/// browser extension. These books must never reach any library surface.
pub const WEB_SITE_GROUP: &str = "__web_site__";

/// `book_id` prefix for virtual site books (`web:medium.com`).
pub const WEB_BOOK_PREFIX: &str = "web:";

/// `vocab_entries.locator` prefix for browser sources
/// (`web|<url>|<anchor>|<title>`).
pub const WEB_LOCATOR_PREFIX: &str = "web|";

/// True when `book` is a virtual site book owned by the browser extension.
///
/// Checked by both the reserved `group_name` and the `book_id` prefix: the
/// prefix is a backstop for rows that lost their group (e.g. re-created from a
/// remote payload that did not carry it).
pub fn is_web_site_book(book: &Book) -> bool {
    book.group_name.as_deref() == Some(WEB_SITE_GROUP) || book.book_id.starts_with(WEB_BOOK_PREFIX)
}

/// The host part of a site book id (`web:medium.com` -> `medium.com`).
pub fn web_site_host(book_id: &str) -> &str {
    book_id.strip_prefix(WEB_BOOK_PREFIX).unwrap_or(book_id)
}

/// Builds the canonical `Book` row for a virtual site book.
///
/// Kept in one place so `sync_all`'s discovery pass and the storage backfill
/// cannot drift apart. The row is deliberately shaped so every existing
/// code path treats it safely:
///
/// - `format = Txt` (no new `BookFormat` variant, so no UI match arm changes)
/// - `local_path = None` + `has_file_on_remote = false` (both upload guards bail)
/// - `file_size = 0` (storage accounting is unaffected)
/// - `deleted_at = None` (a deleted row is skipped by the state sync loop)
pub fn web_site_book(book_id: &str, now: i64) -> Book {
    Book {
        book_id: book_id.to_string(),
        format: BookFormat::Txt,
        title: web_site_host(book_id).to_string(),
        author: String::new(),
        language: None,
        description: None,
        page_count: None,
        file_size: 0,
        original_filename: String::new(),
        local_path: None,
        cover_path: None,
        cover_sha256: None,
        reading_status: ReadingStatus::Unread,
        group_name: Some(WEB_SITE_GROUP.to_string()),
        progress_fraction: 0.0,
        has_file_on_remote: false,
        created_at: now,
        updated_at: now,
        meta_updated_at: now,
        status_updated_at: now,
        deleted_at: None,
    }
}

#[cfg(test)]
mod web_site_tests {
    use super::*;

    #[test]
    fn web_site_book_is_shaped_for_existing_code_paths() {
        let book = web_site_book("web:medium.com", 1_700_000_000_000);
        assert_eq!(book.book_id, "web:medium.com");
        assert_eq!(book.title, "medium.com");
        assert_eq!(book.group_name.as_deref(), Some(WEB_SITE_GROUP));
        assert_eq!(book.format, BookFormat::Txt);
        assert!(book.local_path.is_none());
        assert!(!book.has_file_on_remote);
        assert_eq!(book.file_size, 0);
        assert_eq!(book.reading_status, ReadingStatus::Unread);
        assert!(book.deleted_at.is_none());
    }

    #[test]
    fn is_web_site_book_detects_group_and_prefix() {
        let mut book = web_site_book("web:example.org", 0);
        assert!(is_web_site_book(&book));

        // Lost group name: the id prefix still identifies it.
        book.group_name = None;
        assert!(is_web_site_book(&book));

        // A normal book is not filtered unless it took the reserved group.
        let mut normal = web_site_book("bk1", 0);
        normal.book_id = "bk1".to_string();
        normal.group_name = None;
        assert!(!is_web_site_book(&normal));
        normal.group_name = Some(WEB_SITE_GROUP.to_string());
        assert!(is_web_site_book(&normal));
    }

    #[test]
    fn web_site_host_strips_only_the_prefix() {
        assert_eq!(web_site_host("web:medium.com"), "medium.com");
        assert_eq!(web_site_host("web:a.b.c"), "a.b.c");
        assert_eq!(web_site_host("bk1"), "bk1");
    }
}
