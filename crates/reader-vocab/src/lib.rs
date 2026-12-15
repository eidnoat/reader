//! Vocabulary domain rules: what may be collected and how markers are built.
//!
//! This crate depends on `reader-dict` for lookups and lemmatization but on
//! storage only through the arguments it is given, so the rules stay testable
//! without a database.

pub mod sentence;

use reader_dict::Dictionary;
use reader_model::{VocabLexiconItem, MAX_VOCAB_ENTRIES_PER_LEMMA};
use serde::{Deserialize, Serialize};

/// Result of testing a selection against the dictionary.
///
/// `None` from [`Vocabulary::inspect`] means "do not offer collection at all".
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CollectibleInfo {
    /// Normalized dictionary headword.
    pub lemma: String,
    /// The surface form the user selected (lowercased).
    pub word_form: String,
    /// This exact location already holds a source for this lemma.
    pub already_collected: bool,
    /// The lemma already has three live sources.
    pub limit_reached: bool,
}

impl CollectibleInfo {
    /// The selection should show the "collect" action.
    pub fn can_collect(&self) -> bool {
        !self.already_collected && !self.limit_reached
    }
}

/// Wraps the dictionary so callers do not need to know whether it is available.
pub struct Vocabulary<'a> {
    dict: Option<&'a Dictionary>,
}

impl<'a> Vocabulary<'a> {
    pub fn new(dict: Option<&'a Dictionary>) -> Self {
        Self { dict }
    }

    /// Resolves a selection to a lemma.
    ///
    /// Returns `None` when the dictionary is unavailable, the text is not a
    /// valid English word, or the word is absent from the dictionary. All three
    /// cases hide the collection action.
    pub fn resolve_lemma(&self, selected: &str) -> Option<(String, String)> {
        let dict = self.dict?;
        let word_form = reader_dict::normalize_word(selected)?;
        let lemma = match dict.lemmatize(&word_form) {
            Ok(Some(lemma)) => lemma,
            Ok(None) => return None,
            Err(err) => {
                tracing::warn!("lemmatize failed for {word_form}: {err}");
                return None;
            }
        };
        Some((lemma, word_form))
    }

    /// Resolves a selection that may contain surrounding whitespace or a whole
    /// line of text (PDF selections often do), by extracting the single word.
    ///
    /// Returns `None` when the text holds more than one word: a phrase is not a
    /// dictionary entry and must not offer the action.
    pub fn resolve_single_word(&self, selected: &str) -> Option<(String, String)> {
        let trimmed = selected.trim();
        if trimmed.is_empty() {
            return None;
        }
        if let Some(found) = self.resolve_lemma(trimmed) {
            return Some(found);
        }
        // Split on whitespace: exactly one token means the selection is a word
        // wrapped in noise, which container formats commonly produce.
        let tokens: Vec<&str> = trimmed.split_whitespace().collect();
        if tokens.len() == 1 {
            return self.resolve_lemma(tokens[0]);
        }
        None
    }

    /// Full collectibility check for a selection at a known location.
    ///
    /// `existing_count` is the current number of live sources for the resolved
    /// lemma and `already_collected` says whether this very location is taken.
    /// Callers fetch both from storage before calling.
    pub fn inspect(
        &self,
        selected: &str,
        existing_count: u32,
        already_collected: bool,
    ) -> Option<CollectibleInfo> {
        // Uses the tolerant resolver: PDF selections carry surrounding
        // whitespace, and a strict check would hide the action entirely.
        let (lemma, word_form) = self.resolve_single_word(selected)?;
        Some(CollectibleInfo {
            lemma,
            word_form,
            already_collected,
            limit_reached: existing_count >= MAX_VOCAB_ENTRIES_PER_LEMMA,
        })
    }

    /// Builds the marker lexicon for the renderer.
    ///
    /// Every collected lemma is included with its depth (1..=3) and all of its
    /// surface forms, so any book can mark any collected word.
    pub fn build_lexicon(&self, lemmas: &[String]) -> Vec<VocabLexiconItem> {
        let Some(dict) = self.dict else {
            return Vec::new();
        };
        let mut out = Vec::new();
        for lemma in lemmas {
            let forms = match dict.forms_for_lemma(lemma) {
                Ok(forms) => forms,
                Err(err) => {
                    tracing::warn!("forms_for_lemma failed for {lemma}: {err}");
                    continue;
                }
            };
            out.push(VocabLexiconItem {
                lemma: lemma.clone(),
                // Depth is filled in by the caller from the live count; a
                // placeholder of 1 keeps the type non-optional.
                depth: 1,
                forms,
            });
        }
        out.retain(|item| !item.forms.is_empty());
        out
    }
}

/// Finds words of a known lexicon inside a page/segment of text.
///
/// Returns offsets paired with the lemma each token resolves to. Used by the
/// PDF path, which cannot run the JavaScript scanner.
pub fn find_marked_words(
    text: &str,
    index: &std::collections::HashMap<String, String>,
) -> Vec<(usize, usize, String)> {
    let mut out = Vec::new();
    for token in sentence::tokenize(text) {
        if let Some(lemma) = index.get(&token.text) {
            out.push((token.start, token.end, lemma.clone()));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use reader_dict::Dictionary;
    use std::collections::HashMap;

    fn dict() -> Dictionary {
        let dict = Dictionary::open_in_memory().unwrap();
        for (word, translation, rank) in [
            ("run", "v. 跑", 10),
            ("found", "v. 建立", 20),
            ("find", "v. 发现", 30),
            ("rose", "n. 玫瑰", 40),
            ("rise", "v. 上升", 50),
        ] {
            dict.insert_raw(word, None, translation, None, rank)
                .unwrap();
        }
        for (form, lemma) in [
            ("running", "run"),
            ("ran", "run"),
            ("found", "find"),
            ("rose", "rise"),
        ] {
            dict.insert_form(form, lemma).unwrap();
        }
        dict
    }

    #[test]
    fn inspect_resolves_inflections_to_the_lemma() {
        let dict = dict();
        let vocab = Vocabulary::new(Some(&dict));
        let info = vocab.inspect("Running", 0, false).unwrap();
        assert_eq!(info.lemma, "run");
        assert_eq!(info.word_form, "running");
        assert!(info.can_collect());
    }

    #[test]
    fn independent_headwords_are_their_own_lemma() {
        let dict = dict();
        let vocab = Vocabulary::new(Some(&dict));
        assert_eq!(vocab.inspect("rose", 0, false).unwrap().lemma, "rose");
        assert_eq!(vocab.inspect("found", 0, false).unwrap().lemma, "found");
    }

    #[test]
    fn unknown_words_are_not_offered() {
        let dict = dict();
        let vocab = Vocabulary::new(Some(&dict));
        assert!(vocab.inspect("zzzz", 0, false).is_none());
        assert!(vocab.inspect("123", 0, false).is_none());
    }

    #[test]
    fn missing_dictionary_hides_every_action() {
        let vocab = Vocabulary::new(None);
        assert!(vocab.inspect("run", 0, false).is_none());
        assert!(vocab.build_lexicon(&["run".to_string()]).is_empty());
    }

    #[test]
    fn can_collect_is_false_when_already_collected_or_full() {
        let dict = dict();
        let vocab = Vocabulary::new(Some(&dict));

        let dup = vocab.inspect("run", 1, true).unwrap();
        assert!(!dup.can_collect());

        let full = vocab
            .inspect("run", MAX_VOCAB_ENTRIES_PER_LEMMA, false)
            .unwrap();
        assert!(!full.can_collect());

        let ok = vocab.inspect("run", 2, false).unwrap();
        assert!(ok.can_collect());
    }

    #[test]
    fn lexicon_lists_every_surface_form() {
        let dict = dict();
        let vocab = Vocabulary::new(Some(&dict));
        let lexicon = vocab.build_lexicon(&["run".to_string()]);
        assert_eq!(lexicon.len(), 1);
        assert!(lexicon[0].forms.contains(&"ran".to_string()));
        assert!(lexicon[0].forms.contains(&"running".to_string()));
    }

    #[test]
    fn find_marked_words_maps_tokens_to_lemmas() {
        let mut index = HashMap::new();
        index.insert("ran".to_string(), "run".to_string());
        index.insert("running".to_string(), "run".to_string());

        let text = "He ran while running.";
        let hits = find_marked_words(text, &index);
        assert_eq!(hits.len(), 2);
        assert_eq!(&text[hits[0].0..hits[0].1], "ran");
        assert_eq!(&text[hits[1].0..hits[1].1], "running");
    }
}

#[cfg(test)]
mod whitespace_tests {
    use super::*;
    use reader_dict::Dictionary;

    fn dict() -> Dictionary {
        let dict = Dictionary::open_in_memory().unwrap();
        for (word, rank) in [("nothing", 10), ("run", 20)] {
            dict.insert_raw(word, None, "释义", None, rank).unwrap();
        }
        dict.insert_form("running", "run").unwrap();
        dict
    }

    #[test]
    fn pdf_style_whitespace_still_resolves() {
        let dict = dict();
        let vocab = Vocabulary::new(Some(&dict));
        // PDF selections commonly arrive padded with newlines / NBSP.
        for input in [
            "nothing",
            " nothing",
            "nothing\n",
            "nothing\u{a0}",
            "  nothing\t",
        ] {
            assert!(
                vocab.resolve_single_word(input).is_some(),
                "{input:?} should resolve"
            );
        }
    }

    #[test]
    fn inspect_accepts_padded_text() {
        let dict = dict();
        let vocab = Vocabulary::new(Some(&dict));
        let info = vocab.inspect("\nnothing ", 0, false).expect("collectible");
        assert_eq!(info.lemma, "nothing");
        assert!(info.can_collect());
    }

    #[test]
    fn a_real_phrase_is_still_rejected() {
        let dict = dict();
        let vocab = Vocabulary::new(Some(&dict));
        // Two words are not a dictionary entry, so no action should appear.
        assert!(vocab.resolve_single_word("nothing here").is_none());
    }
}
