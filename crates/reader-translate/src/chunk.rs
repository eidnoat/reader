/// A text chunk with the exact separator that preceded it so translated chunks can be rejoined
/// while preserving paragraph structure.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TextChunk {
    pub separator_before: String,
    pub text: String,
}

/// Split text into translation chunks:
/// 1. Prefer splitting by paragraph breaks (`\n\n` or more).
/// 2. Merge adjacent short paragraphs up to `max_chars` (counted by Unicode scalar values).
/// 3. If a single paragraph exceeds `max_chars`, split at sentence-ending punctuation
///    (and closing quotes), then single `\n`, and finally at UTF-8 char boundaries.
pub fn chunk_text(input: &str, max_chars: usize) -> Vec<TextChunk> {
    let max_chars = max_chars.max(1);
    let trimmed = input.trim();
    if trimmed.is_empty() {
        return Vec::new();
    }

    let paragraphs = split_paragraphs_with_separators(trimmed);
    let mut atomic_pieces: Vec<(String, String)> = Vec::new();

    for (sep, para) in paragraphs {
        if para.chars().count() <= max_chars {
            atomic_pieces.push((sep, para));
        } else {
            let sub_pieces = split_oversized_paragraph(&para, max_chars);
            for (idx, piece) in sub_pieces.into_iter().enumerate() {
                let piece_sep = if idx == 0 {
                    sep.clone()
                } else {
                    " ".to_string()
                };
                atomic_pieces.push((piece_sep, piece));
            }
        }
    }

    let mut chunks: Vec<TextChunk> = Vec::new();
    for (sep, piece) in atomic_pieces {
        if let Some(last) = chunks.last_mut() {
            let sep_len = sep.chars().count();
            let piece_len = piece.chars().count();
            let cur_len = last.text.chars().count();
            if cur_len + sep_len + piece_len <= max_chars {
                last.text.push_str(&sep);
                last.text.push_str(&piece);
                continue;
            }
        }
        chunks.push(TextChunk {
            separator_before: if chunks.is_empty() {
                String::new()
            } else {
                sep
            },
            text: piece,
        });
    }

    chunks
}

pub fn rejoin_chunks(chunks: &[TextChunk], translated_parts: &[String]) -> String {
    let mut out = String::new();
    for (idx, (chunk, translated)) in chunks.iter().zip(translated_parts.iter()).enumerate() {
        if idx > 0 {
            let sep = if chunk.separator_before.is_empty() {
                "\n\n"
            } else {
                chunk.separator_before.as_str()
            };
            out.push_str(sep);
        }
        out.push_str(translated.trim());
    }
    out
}

fn split_paragraphs_with_separators(input: &str) -> Vec<(String, String)> {
    let mut result = Vec::new();
    let mut cur_para = String::new();
    let mut pending_sep = String::new();
    let mut newline_run = 0usize;
    let mut chars = input.char_indices().peekable();

    while let Some((idx, ch)) = chars.next() {
        if ch == '\n' {
            newline_run += 1;
            continue;
        }
        if newline_run >= 2 {
            let para_trimmed = cur_para.trim();
            if !para_trimmed.is_empty() {
                result.push((pending_sep, para_trimmed.to_string()));
                pending_sep = "\n".repeat(newline_run);
            }
            cur_para.clear();
        } else if newline_run == 1 {
            cur_para.push('\n');
        }
        newline_run = 0;

        let next_idx = chars.peek().map(|&(i, _)| i).unwrap_or(input.len());
        cur_para.push_str(&input[idx..next_idx]);
    }

    let para_trimmed = cur_para.trim();
    if !para_trimmed.is_empty() {
        result.push((pending_sep, para_trimmed.to_string()));
    }
    result
}

fn is_sentence_end(ch: char) -> bool {
    matches!(ch, '。' | '！' | '？' | '.' | '!' | '?')
}

fn is_closing_quote(ch: char) -> bool {
    matches!(ch, '”' | '’' | '"' | '\'' | '」' | '』' | ')' | '）')
}

fn split_oversized_paragraph(para: &str, max_chars: usize) -> Vec<String> {
    let mut sentences = Vec::new();
    let mut start = 0usize;
    let indices: Vec<(usize, char)> = para.char_indices().collect();
    let mut i = 0usize;

    while i < indices.len() {
        let (byte_pos, ch) = indices[i];
        if is_sentence_end(ch) {
            let mut end_idx = i + 1;
            while end_idx < indices.len() && is_closing_quote(indices[end_idx].1) {
                end_idx += 1;
            }
            let end_byte = if end_idx < indices.len() {
                indices[end_idx].0
            } else {
                para.len()
            };
            let slice = para[start..end_byte].trim();
            if !slice.is_empty() {
                sentences.push(slice.to_string());
            }
            start = end_byte;
            i = end_idx;
            continue;
        } else if ch == '\n' {
            let slice = para[start..byte_pos].trim();
            if !slice.is_empty() {
                sentences.push(slice.to_string());
            }
            start = byte_pos + ch.len_utf8();
        }
        i += 1;
    }

    if start < para.len() {
        let tail = para[start..].trim();
        if !tail.is_empty() {
            sentences.push(tail.to_string());
        }
    }

    let mut out = Vec::new();
    for s in sentences {
        if s.chars().count() <= max_chars {
            out.push(s);
        } else {
            out.extend(hard_split_chars(&s, max_chars));
        }
    }
    out
}

fn hard_split_chars(s: &str, max_chars: usize) -> Vec<String> {
    let mut out = Vec::new();
    let mut buf = String::new();
    let mut count = 0usize;
    for ch in s.chars() {
        if count >= max_chars {
            let trimmed = buf.trim();
            if !trimmed.is_empty() {
                out.push(trimmed.to_string());
            }
            buf.clear();
            count = 0;
        }
        buf.push(ch);
        count += 1;
    }
    let trimmed = buf.trim();
    if !trimmed.is_empty() {
        out.push(trimmed.to_string());
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn merges_short_paragraphs_and_preserves_long_separators() {
        let input = "First.\n\nSecond.\n\nThird paragraph is longer.";
        let chunks = chunk_text(input, 28);
        assert_eq!(chunks.len(), 2);
        assert_eq!(chunks[0].text, "First.\n\nSecond.");
        assert_eq!(chunks[1].separator_before, "\n\n");
        assert_eq!(chunks[1].text, "Third paragraph is longer.");
    }

    #[test]
    fn splits_oversized_paragraph_by_sentences_and_rejoins() {
        let input = "Sentence one is here. Sentence two is also here! 第三句在这里。";
        let chunks = chunk_text(input, 25);
        assert!(chunks.len() >= 2);
        assert!(chunks.iter().all(|c| c.text.chars().count() <= 25));
        let joined = rejoin_chunks(
            &chunks,
            &chunks.iter().map(|c| c.text.clone()).collect::<Vec<_>>(),
        );
        assert!(joined.contains("Sentence one is here."));
        assert!(joined.contains("第三句在这里。"));
    }

    #[test]
    fn hard_splits_when_no_punctuation_present() {
        let input = "a".repeat(250);
        let chunks = chunk_text(&input, 100);
        assert_eq!(chunks.len(), 3);
        assert_eq!(chunks[0].text.len(), 100);
        assert_eq!(chunks[1].text.len(), 100);
        assert_eq!(chunks[2].text.len(), 50);
    }
}
