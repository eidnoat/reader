use serde::{Deserialize, Serialize};

/// A word collected into the vocabulary book.
///
/// `lemma` is the normalized dictionary headword (`running` → `run`), and it is
/// the identity used by the vocabulary book and its sources.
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

/// Maximum visual marker depth (`1..=3` bars). This is a display scale and is
/// independent of how many sources a lemma has.
pub const MAX_VOCAB_MARK_DEPTH: u32 = 3;

impl VocabWord {
    /// Clamped marker depth, so the renderer always gets 1..=3.
    pub fn depth(&self) -> u8 {
        self.count.clamp(1, MAX_VOCAB_MARK_DEPTH) as u8
    }
}

/// Splits a browser locator (`web|<url>|<anchor>|<title>`) into its parts.
///
/// Returns `None` for locators that are not browser sources, so callers can
/// fall back to the reader's own section resolution.
fn split_web_locator(locator: &str) -> Option<(&str, &str, &str)> {
    let rest = locator.strip_prefix(crate::book::WEB_LOCATOR_PREFIX)?;
    let mut parts = rest.splitn(3, '|');
    let url = parts.next()?;
    let anchor = parts.next()?;
    let title = parts.next().unwrap_or("");
    Some((url, anchor, title))
}

/// Display title for a browser source, read out of its locator.
///
/// Site books carry only the domain as their `Book::title`, so without this the
/// vocabulary card would show the same "第 1 节" for every web source. The page
/// title captured at collection time lives in the locator
/// (`web|<url>|<anchor>|<title>`) and is what the citation line renders.
///
/// Falls back to the URL path when no title was captured, and to an empty
/// string for non-web or malformed locators.
pub fn web_source_title(locator: &str) -> String {
    let Some((url, _anchor, title)) = split_web_locator(locator) else {
        return String::new();
    };
    let title = title.trim();
    if !title.is_empty() {
        return title.to_string();
    }
    web_url_path(url)
}

/// Path portion of an already-canonicalized URL (`https://x.com/a/b` -> `a/b`).
///
/// Deliberately string-only: `reader-model` has no `url` dependency, and the
/// extension always hands us normalized `http(s)` URLs.
fn web_url_path(url: &str) -> String {
    let without_scheme = match url.find("://") {
        Some(idx) => &url[idx + 3..],
        None => url,
    };
    let without_query = without_scheme.split(['?', '#']).next().unwrap_or("");
    let path = match without_query.find('/') {
        Some(idx) => &without_query[idx..],
        None => "",
    };
    path.trim_start_matches('/')
        .trim_end_matches('/')
        .to_string()
}

#[cfg(test)]
mod web_source_title_tests {
    use super::*;

    #[test]
    fn reads_the_captured_title() {
        assert_eq!(
            web_source_title("web|https://medium.com/@u/post|p3f2a1b8|How I Learned Rust"),
            "How I Learned Rust"
        );
    }

    #[test]
    fn trims_surrounding_whitespace_in_the_title() {
        assert_eq!(
            web_source_title("web|https://x.com/a|p0000|   Padded Title  "),
            "Padded Title"
        );
    }

    #[test]
    fn empty_title_falls_back_to_the_url_path() {
        assert_eq!(
            web_source_title("web|https://medium.com/@u/how-i-learned-rust|p3f2|"),
            "@u/how-i-learned-rust"
        );
    }

    #[test]
    fn missing_title_segment_falls_back_to_the_url_path() {
        assert_eq!(web_source_title("web|https://x.com/a/b|p1"), "a/b");
    }

    #[test]
    fn a_title_containing_the_separator_is_preserved() {
        // The extension escapes `|` to a full-width bar, but be forgiving if a
        // legacy row still carries one: splitn(3) keeps the remainder intact.
        assert_eq!(
            web_source_title("web|https://x.com/a|p1|Part 1 | Part 2"),
            "Part 1 | Part 2"
        );
    }

    #[test]
    fn root_url_without_path_yields_empty() {
        assert_eq!(web_source_title("web|https://x.com/|p1|"), "");
        assert_eq!(web_source_title("web|https://x.com|p1|"), "");
    }

    #[test]
    fn non_web_locators_yield_empty() {
        assert_eq!(web_source_title("range:12:34"), "");
        assert_eq!(web_source_title("pdf:3:12:34"), "");
        assert_eq!(web_source_title(""), "");
    }
}
