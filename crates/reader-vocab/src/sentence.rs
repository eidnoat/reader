//! Sentence extraction and token scanning shared by every renderer.
//!
//! The renderer reports a selection as `(start, end)` into the text it drew on
//! screen (the "B coordinates" from the design docs). Rust cannot reproduce
//! those offsets, so it receives a window of surrounding text plus the
//! selection's offset inside that window and slices the sentence here. Keeping
//! the rules in one place stops the JS and native paths from drifting.

/// Longest sentence kept; longer ones are cut at the nearest clause boundary.
pub const MAX_SENTENCE_CHARS: usize = 500;

/// Abbreviations that must not terminate a sentence when followed by a period.
const ABBREVIATIONS: [&str; 14] = [
    "mr.", "mrs.", "ms.", "dr.", "prof.", "st.", "jr.", "sr.", "vs.", "etc.", "e.g.", "i.e.",
    "fig.", "no.",
];

/// A word token located inside the scanned text.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Token {
    /// Byte offset of the token start (inclusive).
    pub start: usize,
    /// Byte offset of the token end (exclusive).
    pub end: usize,
    /// Lowercased token text.
    pub text: String,
}

/// Returns true for characters that may continue an English word.
///
/// Digits and CJK characters are excluded so `a1` or mixed text is rejected,
/// matching the collection rule.
fn is_word_core(ch: char) -> bool {
    ch.is_ascii_alphabetic()
}

/// Characters that may join two word parts (`don't`, `well-known`).
fn is_word_connector(ch: char) -> bool {
    matches!(ch, '\'' | '\u{2019}' | '-')
}

/// Splits `text` into candidate word tokens.
///
/// Connectors only join when a word character precedes and follows them, so a
/// trailing `-` or a standalone apostrophe is not absorbed.
pub fn tokenize(text: &str) -> Vec<Token> {
    let chars: Vec<(usize, char)> = text.char_indices().collect();
    let mut tokens = Vec::new();
    let mut i = 0;

    while i < chars.len() {
        if !is_word_core(chars[i].1) {
            i += 1;
            continue;
        }
        let start = chars[i].0;
        let mut end = i;
        // Consume the word body, following connectors only when they link into
        // another word character.
        loop {
            end += 1;
            if end >= chars.len() {
                break;
            }
            let ch = chars[end].1;
            if is_word_core(ch) {
                continue;
            }
            if is_word_connector(ch)
                && end + 1 < chars.len()
                && is_word_core(chars[end + 1].1)
                && end > i
            {
                end += 1; // step onto the connector; the word char follows
                continue;
            }
            break;
        }
        let byte_end = chars.get(end).map(|(pos, _)| *pos).unwrap_or(text.len());
        let raw = &text[start..byte_end];
        tokens.push(Token {
            start,
            end: byte_end,
            text: raw.to_ascii_lowercase(),
        });
        i = end;
    }

    tokens
}

/// Converts a UTF-16 code-unit offset (what JavaScript reports) into a UTF-8
/// byte offset in `text`.
///
/// Renderers hand us offsets from JS strings, where each surrogate pair counts
/// as two units. Rust slices by bytes, so a non-ASCII character before the
/// selection would otherwise shift or invalidate the range. Offsets past the
/// end clamp to `text.len()`.
pub fn utf16_offset_to_byte(text: &str, utf16_offset: usize) -> usize {
    let mut units = 0usize;
    for (byte_idx, ch) in text.char_indices() {
        if units >= utf16_offset {
            return byte_idx;
        }
        units += ch.len_utf16();
        if units >= utf16_offset {
            // Land on the boundary after this code point.
            return byte_idx + ch.len_utf8();
        }
    }
    text.len()
}

/// Extracts the sentence surrounding the selection.
///
/// * `text` — a window of renderer text containing the selection.
/// * `sel_start` / `sel_end` — byte offsets of the selection inside `text`.
///
/// Returns the trimmed sentence, or `None` when the offsets are invalid.
pub fn sentence_at(text: &str, sel_start: usize, sel_end: usize) -> Option<String> {
    // Offsets here are UTF-8 byte offsets. Use `sentence_at_utf16` when the
    // caller has JavaScript-style code-unit offsets.
    sentence_at_bytes(text, sel_start, sel_end)
}

/// Like [`sentence_at`] but takes UTF-16 code-unit offsets, as reported by the
/// renderer (and by PDF pages whose char stream contains non-ASCII text).
pub fn sentence_at_utf16(text: &str, sel_start: usize, sel_end: usize) -> Option<String> {
    if sel_start > sel_end {
        return None;
    }
    let start = utf16_offset_to_byte(text, sel_start);
    let end = utf16_offset_to_byte(text, sel_end);
    sentence_at_bytes(text, start, end)
}

fn sentence_at_bytes(text: &str, sel_start: usize, sel_end: usize) -> Option<String> {
    if sel_start > sel_end || sel_end > text.len() {
        return None;
    }
    if !text.is_char_boundary(sel_start) || !text.is_char_boundary(sel_end) {
        return None;
    }

    let mut start = find_sentence_start(text, sel_start);
    let end = find_sentence_end(text, sel_end);

    // Skipping a leading footnote marker can move the start past the
    // selection (it lands on the first character of the sentence), so clamp to
    // keep the slice valid.
    if start > sel_start {
        start = sel_start;
    }
    if start >= end {
        start = sel_start;
    }

    let mut sentence = text[start..end].trim().to_string();
    if sentence.chars().count() > MAX_SENTENCE_CHARS {
        sentence = truncate_at_clause(&sentence);
    }
    if sentence.is_empty() {
        return None;
    }
    Some(collapse_whitespace(&sentence))
}

/// Walks backwards to the previous sentence terminator.
/// Characters that terminate a sentence, including the CJK forms so a mixed
/// Chinese/English page does not bleed one sentence into the next.
fn is_sentence_terminator(ch: char) -> bool {
    matches!(ch, '.' | '!' | '?' | '。' | '！' | '？')
}

/// Skips closing quotes and brackets that belong to the sentence just ended,
/// so the next sentence starts at its first word.
/// Skips a leading footnote marker such as the `2` in
/// `". add the most value.2 International trade…"`.
///
/// PDF extraction places superscript markers inline, so without this the
/// sentence stored for a word starts with a stray digit. Only a marker that
/// directly precedes whitespace is dropped, which keeps numbers that are part
/// of the text (e.g. "2024 was…") intact.
fn skip_leading_footnote_marker(text: &str, idx: usize) -> usize {
    // `text` must be the full string: the digits are followed by the next
    // sentence, which lies past the selection start.
    let rest = &text[idx..];
    // Footnote markers appear both as plain digits and as superscript
    // characters (², ¹), which are numeric but not ASCII.
    let digits_end = rest
        .char_indices()
        .find(|(_, c)| !c.is_numeric())
        .map(|(i, _)| i)
        .unwrap_or(rest.len());
    if digits_end == 0 || digits_end > 3 {
        return idx;
    }
    // Require whitespace right after the digits: a marker stands alone. Any
    // whitespace counts, because the marker is often followed by a line break
    // in the XHTML rather than a space.
    let after = &rest[digits_end..];
    let trimmed = after.trim_start();
    if trimmed.len() == after.len() || trimmed.is_empty() {
        return idx;
    }
    if !trimmed.chars().next().is_some_and(|c| c.is_alphabetic()) {
        return idx;
    }
    // `rest.len() - trimmed.len()` already accounts for both the digits and the
    // whitespace that followed them.
    idx + (rest.len() - trimmed.len())
}

fn skip_closing_marks(text: &str, mut idx: usize) -> usize {
    while let Some(ch) = text[idx..].chars().next() {
        if matches!(ch, '"' | '\'' | ')' | ']' | '”' | '’' | '」' | '』' | '）') {
            idx += ch.len_utf8();
        } else {
            break;
        }
    }
    idx
}

fn find_sentence_start(text: &str, from: usize) -> usize {
    let prefix = &text[..from];
    let bytes = prefix.as_bytes();

    // Walk backwards by code point so multi-byte terminators are handled.
    for (idx, ch) in prefix.char_indices().rev() {
        // A blank line also ends a sentence.
        if ch == '\n' && idx > 0 && bytes[idx - 1] == b'\n' {
            return idx + 1;
        }
        if is_sentence_terminator(ch) && !is_abbreviation_period(text, idx) {
            let after_mark = skip_closing_marks(prefix, idx + ch.len_utf8());
            // Look ahead in the full string, not the truncated prefix.
            return skip_leading_footnote_marker(text, after_mark);
        }
    }
    0
}

/// Walks forwards to the next sentence terminator, including it.
fn find_sentence_end(text: &str, from: usize) -> usize {
    let bytes = text.as_bytes();
    let mut i = from;
    while i < bytes.len() {
        if !text.is_char_boundary(i) {
            i += 1;
            continue;
        }
        let ch = text[i..].chars().next().unwrap_or('\0');
        let width = ch.len_utf8();
        if ch == '\n' && i + 1 < bytes.len() && bytes[i + 1] == b'\n' {
            return i;
        }
        if is_sentence_terminator(ch) && !is_abbreviation_period(text, i) {
            // Swallow closing quotes/brackets so they stay with the sentence.
            let mut end = i + width;
            while end < bytes.len()
                && text.is_char_boundary(end)
                && matches!(bytes[end], b'"' | b'\'' | b')' | b']')
            {
                end += 1;
            }
            // Multi-byte closing quotes.
            for quote in ['”', '’', '」', '』', '）'] {
                if let Some(slice) = text.get(end..) {
                    if slice.starts_with(quote) {
                        end += quote.len_utf8();
                    }
                }
            }
            return end;
        }
        i += width;
    }
    bytes.len()
}

/// True when the period at `idx` closes a known abbreviation or initial.
fn is_abbreviation_period(text: &str, idx: usize) -> bool {
    let bytes = text.as_bytes();
    if bytes[idx] != b'.' {
        return false;
    }
    // Single-letter initial: "J. K. Rowling" — a lone capital immediately
    // before the period, standing at the start of a word.
    let prev = &text[..idx];
    if let Some(last) = prev.chars().last() {
        if last.is_ascii_uppercase() {
            let before = prev.chars().rev().nth(1);
            let at_word_start =
                before.is_none_or(|c| c.is_whitespace() || c == '(' || c == '"' || c == '\'');
            if at_word_start {
                return true;
            }
        }
    }
    // Known abbreviations.
    let tail_start = text[..idx]
        .char_indices()
        .rev()
        .take(8)
        .last()
        .map(|(pos, _)| pos)
        .unwrap_or(0);
    let tail = text[tail_start..idx].to_ascii_lowercase();
    for abbr in ABBREVIATIONS {
        let stem = &abbr[..abbr.len() - 1]; // drop the trailing '.'
        if tail.ends_with(stem) {
            // Only treat as abbreviation when it is a standalone word.
            let before_len = tail.len() - stem.len();
            let is_standalone = if before_len == 0 {
                true
            } else {
                let before = tail.as_bytes()[before_len - 1];
                !before.is_ascii_alphanumeric()
            };
            if is_standalone {
                return true;
            }
        }
    }
    false
}

/// Cuts an over-long sentence at the last comma/semicolon before the limit.
fn truncate_at_clause(sentence: &str) -> String {
    let limit_byte = sentence
        .char_indices()
        .take(MAX_SENTENCE_CHARS)
        .last()
        .map(|(pos, ch)| pos + ch.len_utf8())
        .unwrap_or(sentence.len());
    let head = &sentence[..limit_byte];
    let cut = head
        .char_indices()
        .rev()
        .find(|(_, ch)| matches!(ch, ',' | ';' | '，' | '；' | '、'))
        .map(|(pos, _)| pos + 1)
        .unwrap_or(limit_byte);
    format!("{}…", head[..cut].trim_end())
}

/// Collapses runs of whitespace into single spaces, keeping no newlines.
fn collapse_whitespace(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut prev_space = false;
    for ch in input.chars() {
        if ch.is_whitespace() {
            if !prev_space && !out.is_empty() {
                out.push(' ');
            }
            prev_space = true;
        } else {
            out.push(ch);
            prev_space = false;
        }
    }
    out.trim_end().to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn words(text: &str) -> Vec<String> {
        tokenize(text).into_iter().map(|t| t.text).collect()
    }

    #[test]
    fn tokenizes_simple_english_words() {
        assert_eq!(
            words("The quick brown fox."),
            vec!["the", "quick", "brown", "fox"]
        );
    }

    #[test]
    fn keeps_apostrophes_and_hyphens_inside_words() {
        assert_eq!(
            words("don't stop, well-known thing"),
            vec!["don't", "stop", "well-known", "thing"]
        );
    }

    #[test]
    fn does_not_absorb_trailing_connectors() {
        // A dash between words is not part of either token.
        assert_eq!(words("run - go"), vec!["run", "go"]);
        assert_eq!(words("end-"), vec!["end"]);
    }

    #[test]
    fn rejects_digits_and_mixed_scripts() {
        assert_eq!(words("abc123 中文 def"), vec!["abc", "def"]);
    }

    #[test]
    fn token_offsets_address_the_original_string() {
        let text = "Hello, world!";
        let tokens = tokenize(text);
        assert_eq!(&text[tokens[0].start..tokens[0].end], "Hello");
        assert_eq!(&text[tokens[1].start..tokens[1].end], "world");
    }

    #[test]
    fn extracts_the_sentence_around_the_selection() {
        let text = "First one. He was running fast. Third one.";
        let start = text.find("running").unwrap();
        let sentence = sentence_at(text, start, start + "running".len()).unwrap();
        assert_eq!(sentence, "He was running fast.");
    }

    #[test]
    fn sentence_at_the_start_and_end_of_text() {
        let text = "Leading sentence. Trailing one";
        let s = sentence_at(text, 0, "Leading".len()).unwrap();
        assert_eq!(s, "Leading sentence.");

        let start = text.find("Trailing").unwrap();
        let s = sentence_at(text, start, start + "Trailing".len()).unwrap();
        assert_eq!(s, "Trailing one");
    }

    #[test]
    fn does_not_break_on_common_abbreviations() {
        let text = "Mr. Smith met Dr. Jones at 5 p.m. and left.";
        let start = text.find("Smith").unwrap();
        let sentence = sentence_at(text, start, start + "Smith".len()).unwrap();
        assert!(sentence.starts_with("Mr. Smith met Dr. Jones"));
    }

    #[test]
    fn does_not_break_on_single_letter_initials() {
        let text = "J. K. Rowling wrote it.";
        let start = text.find("Rowling").unwrap();
        let sentence = sentence_at(text, start, start + "Rowling".len()).unwrap();
        assert!(sentence.contains("J. K. Rowling"));
    }

    #[test]
    fn paragraph_breaks_terminate_sentences() {
        let text = "Paragraph one\n\nParagraph two runs on";
        let start = text.find("two").unwrap();
        let sentence = sentence_at(text, start, start + 3).unwrap();
        assert_eq!(sentence, "Paragraph two runs on");
    }

    #[test]
    fn keeps_closing_quotes_with_the_sentence() {
        let text = r#"He said "stop it." Then he left."#;
        let start = text.find("stop").unwrap();
        let sentence = sentence_at(text, start, start + 4).unwrap();
        assert!(sentence.ends_with('"'), "got {sentence:?}");
    }

    #[test]
    fn long_sentences_are_truncated_at_a_clause() {
        let clause = "a clause that keeps going, ";
        let text = clause.repeat(40);
        let sentence = sentence_at(&text, 5, 10).unwrap();
        assert!(sentence.chars().count() <= MAX_SENTENCE_CHARS + 1);
        assert!(
            sentence.ends_with('…'),
            "got tail {:?}",
            &sentence[sentence.len().saturating_sub(20)..]
        );
    }

    #[test]
    fn whitespace_is_collapsed() {
        let text = "He   was\n  running   fast.";
        let start = text.find("running").unwrap();
        let sentence = sentence_at(text, start, start + 7).unwrap();
        assert_eq!(sentence, "He was running fast.");
    }

    #[test]
    fn invalid_offsets_return_none() {
        let text = "Short text.";
        assert!(sentence_at(text, 50, 60).is_none());
        assert!(sentence_at(text, 5, 2).is_none());
    }
}

#[cfg(test)]
mod utf16_tests {
    use super::*;

    #[test]
    fn converts_utf16_offsets_past_multibyte_characters() {
        // The curly quote and em dash before "run" are multi-byte in UTF-8 but
        // single UTF-16 units, so byte and unit offsets diverge.
        let text = "“So—” he said, run fast.";
        let utf16_start = text
            .encode_utf16()
            .collect::<Vec<_>>()
            .windows(3)
            .position(|w| w == "run".encode_utf16().collect::<Vec<_>>())
            .unwrap();
        let byte_start = text.find("run").unwrap();
        assert_ne!(
            utf16_start, byte_start,
            "the two offset systems differ here"
        );

        assert_eq!(utf16_offset_to_byte(text, utf16_start), byte_start);
        assert_eq!(utf16_offset_to_byte(text, utf16_start + 3), byte_start + 3);
    }

    #[test]
    fn extracts_the_sentence_from_utf16_offsets() {
        let text = "“一句话。” He was running fast. 结束。";
        let utf16_start = text
            .encode_utf16()
            .collect::<Vec<_>>()
            .windows(7)
            .position(|w| w == "running".encode_utf16().collect::<Vec<_>>())
            .unwrap();
        let sentence = sentence_at_utf16(text, utf16_start, utf16_start + 7).unwrap();
        assert_eq!(sentence, "He was running fast.");
    }

    #[test]
    fn surrogate_pairs_count_as_two_units() {
        // An emoji before the word makes unit offsets skip two per code point.
        let text = "😀 then run.";
        let utf16_start = text
            .encode_utf16()
            .collect::<Vec<_>>()
            .windows(3)
            .position(|w| w == "run".encode_utf16().collect::<Vec<_>>())
            .unwrap();
        let byte_start = text.find("run").unwrap();
        assert_eq!(utf16_offset_to_byte(text, utf16_start), byte_start);
        assert_eq!(
            sentence_at_utf16(text, utf16_start, utf16_start + 3).unwrap(),
            "😀 then run."
        );
    }

    #[test]
    fn out_of_range_offsets_clamp() {
        let text = "short";
        assert_eq!(utf16_offset_to_byte(text, 999), text.len());
    }

    #[test]
    fn byte_offsets_still_work_through_sentence_at() {
        // ASCII-only text keeps byte and unit offsets identical.
        let text = "One. Two run three.";
        let start = text.find("run").unwrap();
        assert_eq!(
            sentence_at(text, start, start + 3).unwrap(),
            "Two run three."
        );
    }
}

#[cfg(test)]
mod footnote_tests {
    use super::*;

    #[test]
    fn leading_footnote_marker_is_dropped() {
        // PDF extraction puts the superscript inline, so the next sentence
        // would otherwise begin with "2".
        let text = "focusing on how they can add the most value.2 International trade is simply an extension.";
        let start = text.find("International").unwrap();
        let sentence = sentence_at(text, start, start + 13).unwrap();
        assert!(
            sentence.starts_with("International trade"),
            "got {sentence:?}"
        );
    }

    #[test]
    fn a_real_leading_number_is_kept() {
        // No sentence terminator directly before it: this is prose, not a marker.
        let text = "The figure. 2024 was a strong year for trade.";
        let start = text.find("2024").unwrap();
        let sentence = sentence_at(text, start, start + 4).unwrap();
        assert!(sentence.contains("2024 was"), "got {sentence:?}");
    }

    #[test]
    fn marker_before_a_sentence_is_not_folded_into_the_previous_one() {
        let text = "value.2 The next word is be here.";
        let start = text.rfind("be").unwrap();
        let sentence = sentence_at(text, start, start + 2).unwrap();
        assert_eq!(sentence, "The next word is be here.");
    }
}

#[cfg(test)]
mod footnote_invariant_tests {
    use super::*;

    #[test]
    fn start_never_exceeds_the_selection() {
        // The footnote skip must not move the window past the selected word.
        let text = "value.2 The next word is be here.";
        let sel = text.rfind("be").unwrap();
        let sentence = sentence_at(text, sel, sel + 2).unwrap();
        assert!(sentence.contains("be"), "got {sentence:?}");
        assert!(!sentence.contains('2'), "stray marker: {sentence:?}");
        assert!(sentence.len() >= 2);
    }
}

#[cfg(test)]
mod footnote_superscript_tests {
    use super::*;

    #[test]
    fn superscript_markers_are_skipped() {
        // EPUB noterefs keep their text, and some editions use ² rather than 2.
        let text = "add the most value.² International trade is simply an extension.";
        let start = text.find("International").unwrap();
        let sentence = sentence_at(text, start, start + 13).unwrap();
        assert!(sentence.starts_with("International"), "got {sentence:?}");
    }

    #[test]
    fn marker_followed_by_newline_is_skipped() {
        let text = "value.2\nInternational trade is simply an extension.";
        let start = text.find("International").unwrap();
        let sentence = sentence_at(text, start, start + 13).unwrap();
        assert!(sentence.starts_with("International"), "got {sentence:?}");
    }
}

#[cfg(test)]
mod epub_noteref_end_to_end {
    use super::*;

    #[test]
    fn noteref_in_the_middle_of_a_paragraph_does_not_leak_into_the_sentence() {
        // Mirrors the reported card: the previous sentence ends with a noteref,
        // and the collected word lives in the sentence after it.
        let window = "…facing costs, they can add the most value.2 International \
                      trade is simply an extension of this process across national borders: \
                      England is bereft of sunshine but rich in freshwater, while much of \
                      Spain is sunny and dry.";
        let sel = window.rfind("be").unwrap();
        let sentence = sentence_at(window, sel, sel + 2).unwrap();
        assert!(!sentence.starts_with('2'), "got {sentence:?}");
        assert!(sentence.starts_with("International"), "got {sentence:?}");
    }
}
