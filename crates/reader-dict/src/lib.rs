//! Offline English→Chinese dictionary built from a trimmed ECDICT dataset.
//!
//! The database ships as a read-only `dict.sqlite` resource (see
//! `scripts/build-dict.py`). Two tables are relevant:
//!
//! * `dict(word, phonetic, translation, pos_json, examples, rank)` — one row
//!   per **independent** headword (lemma).
//! * `dict_form(form, lemma)` — inflected forms expanded from ECDICT's
//!   `exchange` field.
//!
//! # Lemmatization order (IMPORTANT)
//!
//! `dict.word` must be consulted **before** `dict_form`. English has many
//! forms that are both an inflection and an independent word (`found`,
//! `left`, `saw`, `rose`, `building`, `felt`). Those exist in *both* tables.
//! Checking `dict_form` first would rewrite `rose` (the flower) into `rise`
//! and make the noun impossible to collect. Pure inflections (`ran`,
//! `children`) are deliberately *not* written into `dict.word` by the build
//! script, so they fall through to `dict_form` and normalize correctly.

mod error;
#[cfg(test)]
mod tests;

pub use error::{DictError, DictResult};

use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use std::borrow::Cow;
use std::collections::HashMap;
use std::path::Path;

/// A single meaning group as parsed from ECDICT's `translation` column.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DictSense {
    /// Part-of-speech marker such as `n.`, `v.`, `adj.`, or `other`.
    pub pos: String,
    pub meanings: Vec<String>,
}

/// A bilingual example sentence. `zh` is optional; most entries have none.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DictExample {
    pub en: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub zh: Option<String>,
}

/// Full dictionary entry returned to the UI.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DictEntry {
    pub word: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub phonetic: Option<String>,
    pub senses: Vec<DictSense>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub examples: Vec<DictExample>,
}

/// The dictionary. `None` from [`Dictionary::open`] means the resource is
/// missing or unusable; callers must degrade gracefully rather than fail.
pub struct Dictionary {
    /// `rusqlite::Connection` is not `Sync`, so the dictionary owns a mutex to
    /// stay shareable across threads (it is read-only, so contention is mild).
    conn: std::sync::Mutex<Connection>,
}

/// Maximum accepted word length, matching the collection rule in the PRD.
const MAX_WORD_LEN: usize = 45;

impl Dictionary {
    /// Opens `dict.sqlite` read-only. Returns `Ok(None)` when the file is
    /// absent or the schema cannot be read — a missing dictionary disables
    /// collection but must never crash the app.
    pub fn open(path: impl AsRef<Path>) -> ReaderDictResult<Option<Self>> {
        let path = path.as_ref();
        if !path.exists() {
            tracing::warn!("dictionary not found at {}", path.display());
            return Ok(None);
        }
        match Self::open_inner(path) {
            Ok(dict) => Ok(Some(dict)),
            Err(err) => {
                tracing::warn!("dictionary unusable at {}: {err}", path.display());
                Ok(None)
            }
        }
    }

    fn open_inner(path: &Path) -> DictResult<Self> {
        let conn = Connection::open_with_flags(
            path,
            rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY | rusqlite::OpenFlags::SQLITE_OPEN_NO_MUTEX,
        )?;
        // Verify the expected schema exists so a corrupt file degrades cleanly.
        conn.query_row("SELECT COUNT(*) FROM dict LIMIT 1", [], |row| {
            row.get::<_, i64>(0)
        })?;
        Ok(Self {
            conn: std::sync::Mutex::new(conn),
        })
    }

    /// Opens an in-memory dictionary seeded with the given rows. Used by tests
    /// and by callers that already built the schema themselves.
    #[doc(hidden)]
    pub fn open_in_memory() -> DictResult<Self> {
        let conn = Connection::open_in_memory()?;
        conn.execute_batch(
            "CREATE TABLE dict (
                word        TEXT PRIMARY KEY NOT NULL,
                phonetic    TEXT,
                translation TEXT NOT NULL,
                pos_json    TEXT,
                examples    TEXT,
                rank        INTEGER NOT NULL DEFAULT 0
            );
            CREATE TABLE dict_form (
                form  TEXT NOT NULL,
                lemma TEXT NOT NULL,
                PRIMARY KEY (form, lemma)
            );
            CREATE INDEX idx_dict_form_lemma ON dict_form(lemma);",
        )?;
        Ok(Self {
            conn: std::sync::Mutex::new(conn),
        })
    }

    /// Copies the whole database to `dest`. Test/support helper used to turn an
    /// in-memory dictionary into a file the read-only open path can exercise.
    #[doc(hidden)]
    pub fn backup_to(&self, dest: impl AsRef<Path>) -> DictResult<()> {
        let conn = self.lock()?;
        let dest = dest.as_ref();
        if dest.exists() {
            std::fs::remove_file(dest)?;
        }
        conn.execute(
            "VACUUM INTO ?1",
            params![dest.to_string_lossy().to_string()],
        )?;
        Ok(())
    }

    fn lock(&self) -> DictResult<std::sync::MutexGuard<'_, Connection>> {
        self.conn.lock().map_err(|_| DictError::Unavailable)
    }

    /// Inserts a raw entry; `translation` is the newline-separated ECDICT
    /// value and is parsed into `pos_json` on the fly.
    #[doc(hidden)]
    pub fn insert_raw(
        &self,
        word: &str,
        phonetic: Option<&str>,
        translation: &str,
        examples: Option<&str>,
        rank: i64,
    ) -> DictResult<()> {
        let conn = self.lock()?;
        let pos_json = serde_json::to_string(&parse_translation(translation))
            .unwrap_or_else(|_| "[]".to_string());
        conn.execute(
            "INSERT OR REPLACE INTO dict(word, phonetic, translation, pos_json, examples, rank)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
            params![word, phonetic, translation, pos_json, examples, rank],
        )?;
        Ok(())
    }

    #[doc(hidden)]
    pub fn insert_form(&self, form: &str, lemma: &str) -> DictResult<()> {
        let conn = self.lock()?;
        conn.execute(
            "INSERT OR IGNORE INTO dict_form(form, lemma) VALUES (?1, ?2)",
            params![form, lemma],
        )?;
        Ok(())
    }

    /// Returns true when `word` is an independent headword.
    pub fn contains_word(&self, word: &str) -> DictResult<bool> {
        let conn = self.lock()?;
        let found = conn
            .query_row("SELECT 1 FROM dict WHERE word = ?1", params![word], |row| {
                row.get::<_, i64>(0)
            })
            .optional()?;
        Ok(found.is_some())
    }

    /// Look up a headword. `None` when the word is not in the dictionary.
    pub fn lookup(&self, word: &str) -> DictResult<Option<DictEntry>> {
        let conn = self.lock()?;
        let normalized = normalize_word(word).unwrap_or_else(|| word.trim().to_lowercase());
        let row = conn
            .query_row(
                "SELECT word, phonetic, translation, pos_json, examples
                   FROM dict WHERE word = ?1",
                params![normalized],
                |row| {
                    Ok((
                        row.get::<_, String>(0)?,
                        row.get::<_, Option<String>>(1)?,
                        row.get::<_, String>(2)?,
                        row.get::<_, Option<String>>(3)?,
                        row.get::<_, Option<String>>(4)?,
                    ))
                },
            )
            .optional()?;

        let Some((word, phonetic, translation, pos_json, examples)) = row else {
            return Ok(None);
        };

        let senses = match pos_json
            .as_deref()
            .map(serde_json::from_str::<Vec<DictSense>>)
        {
            Some(Ok(senses)) if !senses.is_empty() => senses,
            _ => parse_translation(&translation),
        };
        let examples = examples
            .as_deref()
            .and_then(|raw| serde_json::from_str::<Vec<DictExample>>(raw).ok())
            .unwrap_or_default();

        Ok(Some(DictEntry {
            word,
            phonetic,
            senses,
            examples,
        }))
    }

    /// Resolves any word form to its lemma.
    ///
    /// Returns `None` when the word cannot be resolved to a dictionary entry,
    /// which means the word must not be offered for collection.
    pub fn lemmatize(&self, raw: &str) -> DictResult<Option<String>> {
        // 1. Independent headword wins outright (found/left/saw/rose/...).
        for candidate in candidate_forms(raw) {
            if self.contains_word(&candidate)? {
                return Ok(Some(candidate));
            }
            // 2. Pure inflection via the reverse index (ran -> run).
            if let Some(lemma) = self.lemma_from_form(&candidate)? {
                return Ok(Some(lemma));
            }
            // 3. Minimal suffix heuristics, validated against `dict.word`.
            for stem in suffix_candidates(&candidate) {
                if self.contains_word(&stem)? {
                    return Ok(Some(stem));
                }
            }
        }
        Ok(None)
    }

    /// Best lemma for a form, ranked by word frequency (lower `rank` wins).
    fn lemma_from_form(&self, form: &str) -> DictResult<Option<String>> {
        let conn = self.lock()?;
        let found = conn
            .query_row(
                "SELECT f.lemma
                   FROM dict_form f
                   JOIN dict d ON d.word = f.lemma
                  WHERE f.form = ?1
                  ORDER BY d.rank ASC, f.lemma ASC
                  LIMIT 1",
                params![form],
                |row| row.get::<_, String>(0),
            )
            .optional()?;
        Ok(found)
    }

    /// All surface forms for a lemma, including the lemma itself. Used to
    /// build the highlight lexicon.
    pub fn forms_for_lemma(&self, lemma: &str) -> DictResult<Vec<String>> {
        let conn = self.lock()?;
        let mut forms = vec![lemma.to_string()];
        let mut stmt = conn.prepare("SELECT form FROM dict_form WHERE lemma = ?1 ORDER BY form")?;
        let rows = stmt.query_map(params![lemma], |row| row.get::<_, String>(0))?;
        for row in rows {
            let form = row?;
            if !forms.iter().any(|existing| existing == &form) {
                forms.push(form);
            }
        }
        Ok(forms)
    }
}

type ReaderDictResult<T> = std::result::Result<T, DictError>;

/// Normalizes a raw selection: trims surrounding punctuation and lowercases.
///
/// Only ASCII letters are lowercased so byte/char offsets into surrounding
/// text stay stable for callers that map results back onto the page.
pub fn normalize_word(raw: &str) -> Option<String> {
    // PDF pages are rebuilt line by line, so a selection often carries stray
    // newlines or non-breaking spaces around the word. Collapse whitespace
    // first; a genuine multi-word phrase still fails the check below.
    let collapsed = collapse_whitespace(raw);
    let trimmed = collapsed.trim_matches(|c: char| {
        c.is_whitespace()
            || matches!(
                c,
                '\'' | '"'
                    | '“'
                    | '”'
                    | '‘'
                    | '’'
                    | '('
                    | ')'
                    | '['
                    | ']'
                    | '.'
                    | ','
                    | ';'
                    | ':'
                    | '!'
                    | '?'
                    | '…'
                    | '—'
                    | '–'
                    | '«'
                    | '»'
            )
    });
    if trimmed.is_empty() || trimmed.chars().count() > MAX_WORD_LEN {
        return None;
    }
    let mut out = String::with_capacity(trimmed.len());
    for ch in trimmed.chars() {
        if ch.is_ascii_alphabetic() {
            out.push(ch.to_ascii_lowercase());
        } else if ch == '-' || ch == '\'' || ch == '\u{2019}' {
            out.push(ch);
        } else {
            // Any digit, CJK character, or other symbol disqualifies the word.
            return None;
        }
    }
    if !out.chars().any(|c| c.is_ascii_alphabetic()) {
        return None;
    }
    Some(out)
}

/// Collapses runs of whitespace (including NBSP) into single spaces.
fn collapse_whitespace(input: &str) -> Cow<'_, str> {
    if !input.chars().any(|c| c.is_whitespace() && c != ' ') && !input.contains("  ") {
        return Cow::Borrowed(input);
    }
    let mut out = String::with_capacity(input.len());
    let mut prev_space = false;
    for ch in input.chars() {
        if ch.is_whitespace() {
            if !out.is_empty() && !prev_space {
                out.push(' ');
            }
            prev_space = true;
        } else {
            out.push(ch);
            prev_space = false;
        }
    }
    Cow::Owned(out)
}

/// Candidate spellings to try for a raw selection, most specific first.
fn candidate_forms(raw: &str) -> Vec<String> {
    let Some(normalized) = normalize_word(raw) else {
        return Vec::new();
    };
    if !normalized.contains(char::is_whitespace) {
        return vec![normalized];
    }
    // Multi-word input: try the whole phrase, then its final token.
    let mut out = vec![normalized.clone()];
    if let Some(last) = normalized.split_whitespace().last() {
        if last != normalized {
            out.push(last.to_string());
        }
    }
    out
}

/// Suffix heuristics used only when `dict_form` misses. Every candidate is
/// verified against `dict.word` by the caller.
fn suffix_candidates(word: &str) -> Vec<String> {
    let mut out = Vec::new();
    let push = |out: &mut Vec<String>, s: String| {
        if !s.is_empty() && s.len() >= 2 && !out.contains(&s) {
            out.push(s);
        }
    };

    // Plurals.
    if let Some(stem) = word.strip_suffix("ies") {
        push(&mut out, format!("{stem}y"));
    }
    if let Some(stem) = word.strip_suffix("ves") {
        push(&mut out, format!("{stem}f"));
        push(&mut out, format!("{stem}fe"));
    }
    if let Some(stem) = word.strip_suffix("es") {
        push(&mut out, stem.to_string());
        push(&mut out, stem.to_string() + "e");
    }
    if let Some(stem) = word.strip_suffix('s') {
        let blocked = word.ends_with("ss") || word.ends_with("us") || word.ends_with("is");
        if !blocked {
            push(&mut out, stem.to_string());
        }
    }

    // Past tense.
    if let Some(stem) = word.strip_suffix("ied") {
        push(&mut out, format!("{stem}y"));
    }
    if let Some(stem) = word.strip_suffix("ed") {
        push(&mut out, stem.to_string());
        push(&mut out, format!("{stem}e"));
        if let Some(dedup) = dedupe_double(stem) {
            push(&mut out, dedup);
        }
    }

    // Progressive.
    if let Some(stem) = word.strip_suffix("ing") {
        push(&mut out, stem.to_string());
        push(&mut out, format!("{stem}e"));
        if let Some(dedup) = dedupe_double(stem) {
            push(&mut out, dedup);
        }
    }

    // Comparatives.
    if let Some(stem) = word.strip_suffix("est") {
        push(&mut out, stem.to_string());
        push(&mut out, format!("{stem}e"));
        if let Some(dedup) = dedupe_double(stem) {
            push(&mut out, dedup);
        }
    }
    if let Some(stem) = word.strip_suffix("er") {
        push(&mut out, stem.to_string());
        push(&mut out, format!("{stem}e"));
        if let Some(dedup) = dedupe_double(stem) {
            push(&mut out, dedup);
        }
    }

    out
}

/// `runn` -> `run`, `stopp` -> `stop`; `None` when the last two bytes differ.
fn dedupe_double(stem: &str) -> Option<String> {
    let bytes = stem.as_bytes();
    if bytes.len() >= 2 && bytes[bytes.len() - 1] == bytes[bytes.len() - 2] {
        let trimmed = &stem[..stem.len() - 1];
        if trimmed.len() >= 2 {
            return Some(trimmed.to_string());
        }
    }
    None
}

/// Splits ECDICT's newline-separated `translation` value into POS groups.
///
/// Lines such as `n. 跑步` become `DictSense { pos: "n.", meanings: ["跑步"] }`;
/// lines without a recognized POS marker go into a catch-all group.
pub fn parse_translation(translation: &str) -> Vec<DictSense> {
    const MARKERS: [&str; 14] = [
        "n.", "v.", "vt.", "vi.", "adj.", "adv.", "prep.", "conj.", "pron.", "num.", "art.",
        "aux.", "int.", "phr.",
    ];

    let mut groups: Vec<DictSense> = Vec::new();
    for line in translation.lines() {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        let (pos, text) = match split_pos(line) {
            Some((pos, rest)) if MARKERS.contains(&pos) => (pos.to_string(), rest),
            _ => ("other".to_string(), line.to_string()),
        };
        if let Some(group) = groups.iter_mut().find(|g| g.pos == pos) {
            group.meanings.push(text);
        } else {
            groups.push(DictSense {
                pos,
                meanings: vec![text],
            });
        }
    }
    groups
}

fn split_pos(line: &str) -> Option<(&str, String)> {
    let idx = line.find(char::is_whitespace)?;
    let (pos, rest) = line.split_at(idx);
    let rest = rest.trim();
    if rest.is_empty() {
        return None;
    }
    Some((pos, rest.to_string()))
}

/// Turns a set of lemmas into `Map<form, lemma>` for token lookups.
///
/// Used by the renderer-facing lexicon and by PDF page matching.
pub fn build_form_index(
    dict: &Dictionary,
    lemmas: &[String],
) -> DictResult<HashMap<String, String>> {
    let mut index = HashMap::new();
    for lemma in lemmas {
        for form in dict.forms_for_lemma(lemma)? {
            index.entry(form).or_insert_with(|| lemma.clone());
        }
    }
    Ok(index)
}
