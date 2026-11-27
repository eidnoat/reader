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
