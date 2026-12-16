use serde::{Deserialize, Serialize};

/// A word collected into the vocabulary book.
///
/// `lemma` is the normalized dictionary headword (`running` → `run`), and it is
/// the identity used for the "at most three sources per word" rule.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VocabEntry {
    pub entry_id: String,
    /// Normalized headword; always lowercase.
    pub lemma: String,
    /// The surface form the user actually selected (`running`, `ran`, …).
    pub word_form: String,
    pub book_id: String,
    pub section_index: u32,
    /// Same shape as `BookNote::locator` (`range:{start}:{end}` in renderer
    /// coordinates).
    pub locator: String,
    /// The full sentence surrounding the selection, captured at collect time.
    pub sentence: String,
    pub created_at: i64,
    pub updated_at: i64,
    pub deleted_at: Option<i64>,
}

/// Aggregate row used by the vocabulary list and by marker depth. `count` is
/// the number of live sources, 1..=3.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VocabWord {
    pub lemma: String,
    pub count: u32,
    pub last_created_at: i64,
    #[serde(default)]
    pub mastered_at: Option<i64>,
}

/// Word-level mastery status synced across devices.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VocabWordStatus {
    pub lemma: String,
    #[serde(default)]
    pub mastered_at: Option<i64>,
    pub updated_at: i64,
}

/// Per-lemma marker payload handed to the renderer.
///
/// `depth` drives underline darkness (1..=3) and `forms` lists every surface
/// form to look for in the text.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VocabLexiconItem {
    pub lemma: String,
    pub depth: u8,
    pub forms: Vec<String>,
}

/// Maximum marker depth (`1..=3` dots) shown in the reader UI.
pub const MAX_VOCAB_ENTRIES_PER_LEMMA: u32 = 3;

impl VocabWord {
    /// Clamped marker depth, so the renderer always gets 1..=3.
    pub fn depth(&self) -> u8 {
        self.count.clamp(1, MAX_VOCAB_ENTRIES_PER_LEMMA) as u8
    }
}
