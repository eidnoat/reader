use crate::xml_escape;
use chardetng::EncodingDetector;
use encoding_rs::{Encoding, UTF_16BE, UTF_16LE, UTF_8};
use reader_model::{ReaderError, ReaderResult, TxtChapterSpan};
use regex::Regex;
use std::fs::File;
use std::io::{BufRead, BufReader, Read, Seek, SeekFrom};
use std::path::Path;
use std::sync::OnceLock;

const SAMPLE_BYTES: usize = 64 * 1024;
const HEADER_SCAN_BYTES: u64 = 4096;
const NO_HEADING_CHUNK_BYTES: u64 = 32 * 1024;
const MAX_HEADING_CHARS: usize = 80;
const PREAMBLE_THRESHOLD_BYTES: u64 = 100;

static DEFAULT_VOLUME_RE: OnceLock<Regex> = OnceLock::new();
static DEFAULT_CHAPTER_RE: OnceLock<Regex> = OnceLock::new();
static FILENAME_BOOK_RE: OnceLock<Regex> = OnceLock::new();
static FILENAME_AUTHOR_RE: OnceLock<Regex> = OnceLock::new();

#[derive(Debug, Clone, PartialEq)]
pub struct TxtIndexResult {
    pub encoding: String,
    pub title: String,
    pub author: String,
    pub description: Option<String>,
    pub chapters: Vec<TxtChapterSpan>,
}

fn volume_regex() -> &'static Regex {
    DEFAULT_VOLUME_RE.get_or_init(|| {
        Regex::new(
            r"^\s*第[0-9０-９一二三四五六七八九十百千万零两〇]+[卷部篇册集](?:[\s　:：\-—].*)?$",
        )
        .expect("valid default volume regex")
    })
}

fn chapter_regex() -> &'static Regex {
    DEFAULT_CHAPTER_RE.get_or_init(|| {
        Regex::new(
            r"(?i)^\s*(?:第[0-9０-９一二三四五六七八九十百千万零两〇]+[章节回话节幕](?:[\s　:：\-—].*)?|(?:Chapter|Part|Section|Book|Act|Prologue|Epilogue)(?:\b.*|$)|(?:序章?|楔子|引子|前言|尾声|后记|番外)(?:[\s　:：\-—].*|$))$",
        )
        .expect("valid default chapter regex")
    })
}

fn bom_info(sample: &[u8]) -> Option<(&'static Encoding, usize)> {
    if sample.starts_with(&[0xEF, 0xBB, 0xBF]) {
        Some((UTF_8, 3))
    } else if sample.starts_with(&[0xFF, 0xFE]) {
        Some((UTF_16LE, 2))
    } else if sample.starts_with(&[0xFE, 0xFF]) {
        Some((UTF_16BE, 2))
    } else {
        None
    }
}

fn trim_partial_utf8(bytes: &[u8]) -> &[u8] {
    let mut end = bytes.len();
    for back in 0..4.min(bytes.len()) {
        let idx = bytes.len() - 1 - back;
        let b = bytes[idx];
        if b < 0x80 {
            break;
        }
        if (b & 0xC0) == 0xC0 {
            let expected_len = if b >= 0xF0 {
                4
            } else if b >= 0xE0 {
                3
            } else {
                2
            };
            if back + 1 < expected_len {
                end = idx;
            }
            break;
        }
    }
    &bytes[..end]
}

pub fn detect_txt_encoding(sample: &[u8]) -> &'static Encoding {
    if let Some((enc, _)) = bom_info(sample) {
        return enc;
    }
    let valid_utf8_prefix = trim_partial_utf8(sample);
    if !valid_utf8_prefix.is_empty() && std::str::from_utf8(valid_utf8_prefix).is_ok() {
        return UTF_8;
    }

    let mut detector = EncodingDetector::new();
    detector.feed(sample, true);
    let guessed = detector.guess(None, true);
    if guessed == UTF_8 {
        encoding_rs::GB18030
    } else {
        guessed
    }
}

fn infer_meta_from_filename(original_filename: &str) -> (String, String) {
    let stem = Path::new(original_filename)
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or(original_filename)
        .trim();

    let book_re = FILENAME_BOOK_RE
        .get_or_init(|| Regex::new(r"《([^》]+)》").expect("valid filename book regex"));
    let author_re = FILENAME_AUTHOR_RE.get_or_init(|| {
        Regex::new(r"(?i)(?:作者|author)\s*[:：_\-\s]\s*([^\s《》\-_()（）]+)")
            .expect("valid filename author regex")
    });

    let mut title = stem.to_string();
    let mut author = String::new();

    if let Some(cap) = author_re.captures(stem) {
        author = cap[1].trim().to_string();
    }
    if let Some(cap) = book_re.captures(stem) {
        title = cap[1].trim().to_string();
    } else if let Some((left, right)) = stem.split_once(" - ") {
        let l = left.trim();
        let r = right.trim();
        if !l.is_empty() && !r.is_empty() {
            title = l.to_string();
            if author.is_empty() {
                author = r.to_string();
            }
        }
    }

    if title.is_empty() {
        title = "未命名文本".to_string();
    }
    if author.is_empty() {
        author = "佚名".to_string();
    }
    (title, author)
}

fn try_extract_header_meta(
    trimmed: &str,
    title: &mut String,
    author: &mut String,
    author_from_header: &mut bool,
    description: &mut Option<String>,
) {
    for prefix in [
        "书名：",
        "书名:",
        "書名：",
        "書名:",
        "Title:",
        "title:",
        "Title：",
    ] {
        if let Some(val) = trimmed.strip_prefix(prefix) {
            let v = val.trim().trim_matches(|c| c == '《' || c == '》');
            if !v.is_empty() && v.chars().count() <= 80 {
                *title = v.to_string();
            }
            return;
        }
    }
    for prefix in ["作者：", "作者:", "Author:", "author:", "Author："] {
        if let Some(val) = trimmed.strip_prefix(prefix) {
            let v = val.trim();
            if !v.is_empty() && v.chars().count() <= 48 && !*author_from_header {
                *author = v.to_string();
                *author_from_header = true;
            }
            return;
        }
    }
    for prefix in [
        "简介：",
        "简介:",
        "簡介：",
        "簡介:",
        "内容简介：",
        "内容简介:",
        "內容簡介：",
        "Description:",
    ] {
        if let Some(val) = trimmed.strip_prefix(prefix) {
            let v = val.trim();
            if !v.is_empty() && description.is_none() {
                *description = Some(v.to_string());
            }
            return;
        }
    }
}

fn stream_txt_lines<F>(
    mut file: File,
    encoding: &'static Encoding,
    start_offset: u64,
    mut on_line: F,
) -> ReaderResult<()>
where
    F: FnMut(u64, u64, &str),
{
    file.seek(SeekFrom::Start(start_offset))?;

    if encoding == UTF_16LE || encoding == UTF_16BE {
        let is_le = encoding == UTF_16LE;
        let mut line_start = start_offset;
        let mut line_buf: Vec<u8> = Vec::with_capacity(512);
        let mut carry: Option<u8> = None;
        let mut chunk = vec![0u8; 64 * 1024];
        let mut chunk_offset = start_offset;

        loop {
            let n = file.read(&mut chunk)?;
            if n == 0 {
                if let Some(b) = carry.take() {
                    line_buf.push(b);
                    chunk_offset += 1;
                }
                if !line_buf.is_empty() {
                    let (decoded, _) = encoding.decode_without_bom_handling(&line_buf);
                    on_line(line_start, chunk_offset, decoded.as_ref());
                }
                break;
            }

            let mut data: Vec<u8> = Vec::with_capacity(n + 1);
            if let Some(b) = carry.take() {
                data.push(b);
            }
            data.extend_from_slice(&chunk[..n]);
            if data.len() % 2 == 1 {
                carry = data.pop();
            }

            for &pair in data.as_chunks::<2>().0 {
                line_buf.extend_from_slice(&pair);
                chunk_offset += 2;
                let is_lf = if is_le {
                    pair == [0x0A, 0x00]
                } else {
                    pair == [0x00, 0x0A]
                };
                if is_lf {
                    let (decoded, _) = encoding.decode_without_bom_handling(&line_buf);
                    on_line(line_start, chunk_offset, decoded.as_ref());
                    line_buf.clear();
                    line_start = chunk_offset;
                }
            }
        }
        return Ok(());
    }

    let mut reader = BufReader::with_capacity(64 * 1024, file);
    let mut offset = start_offset;
    let mut raw_line = Vec::with_capacity(512);

    loop {
        raw_line.clear();
        let n = reader.read_until(b'\n', &mut raw_line)?;
        if n == 0 {
            break;
        }
        let line_end = offset + n as u64;
        let (decoded, _) = encoding.decode_without_bom_handling(&raw_line);
        on_line(offset, line_end, decoded.as_ref());
        offset = line_end;
    }
    Ok(())
}

pub fn is_valid_encoding_label(label: &str) -> bool {
    Encoding::for_label(label.trim().as_bytes()).is_some()
}

pub fn index_txt_file(
    path: &Path,
    original_filename: &str,
    custom_regex: Option<&str>,
) -> ReaderResult<TxtIndexResult> {
    index_txt_file_with_encoding(path, original_filename, custom_regex, None)
}

pub fn index_txt_file_with_encoding(
    path: &Path,
    original_filename: &str,
    custom_regex: Option<&str>,
    encoding_override: Option<&str>,
) -> ReaderResult<TxtIndexResult> {
    let mut file = File::open(path)?;
    let file_len = file.metadata()?.len();

    let mut sample = vec![0u8; SAMPLE_BYTES.min(file_len as usize)];
    if !sample.is_empty() {
        file.read_exact(&mut sample)?;
    }
    let encoding = encoding_override
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .and_then(|label| Encoding::for_label(label.as_bytes()))
        .unwrap_or_else(|| detect_txt_encoding(&sample));
    let bom_len = bom_info(&sample)
        .filter(|(enc, _)| *enc == encoding)
        .map(|(_, len)| len as u64)
        .unwrap_or(0);

    let custom_re = match custom_regex.map(str::trim).filter(|s| !s.is_empty()) {
        Some(pattern) => Some(
            Regex::new(pattern)
                .map_err(|e| ReaderError::InvalidFormat(format!("invalid chapter regex: {e}")))?,
        ),
        None => None,
    };

    let (mut title, mut author) = infer_meta_from_filename(original_filename);
    let mut author_from_header = false;
    let mut description: Option<String> = None;

    if file_len <= bom_len {
        return Ok(TxtIndexResult {
            encoding: encoding.name().to_string(),
            title,
            author,
            description,
            chapters: vec![TxtChapterSpan {
                chapter_index: 0,
                title: "正文".to_string(),
                start_byte: 0,
                end_byte: file_len,
                is_volume: false,
            }],
        });
    }

    let mut headings: Vec<(u64, String, bool)> = Vec::new();
    let mut fallback_chunks: Vec<TxtChapterSpan> = Vec::new();
    let mut chunk_start = bom_len;

    stream_txt_lines(file, encoding, bom_len, |line_start, line_end, raw| {
        let trimmed = raw
            .trim_end_matches(['\r', '\n'])
            .trim_start_matches('\u{feff}')
            .trim();

        if line_start < bom_len + HEADER_SCAN_BYTES && !trimmed.is_empty() {
            try_extract_header_meta(
                trimmed,
                &mut title,
                &mut author,
                &mut author_from_header,
                &mut description,
            );
        }

        if !trimmed.is_empty() && trimmed.chars().count() <= MAX_HEADING_CHARS {
            let matched = if let Some(ref re) = custom_re {
                re.is_match(trimmed).then_some(false)
            } else if volume_regex().is_match(trimmed) {
                Some(true)
            } else if chapter_regex().is_match(trimmed) {
                Some(false)
            } else {
                None
            };
            if let Some(is_volume) = matched {
                headings.push((line_start, trimmed.to_string(), is_volume));
            }
        }

        if line_end.saturating_sub(chunk_start) >= NO_HEADING_CHUNK_BYTES {
            let idx = fallback_chunks.len() as u32;
            fallback_chunks.push(TxtChapterSpan {
                chapter_index: idx,
                title: format!("第 {} 节", idx + 1),
                start_byte: chunk_start,
                end_byte: line_end,
                is_volume: false,
            });
            chunk_start = line_end;
        }
    })?;

    let chapters = if headings.is_empty() {
        if chunk_start < file_len || fallback_chunks.is_empty() {
            let idx = fallback_chunks.len() as u32;
            fallback_chunks.push(TxtChapterSpan {
                chapter_index: idx,
                title: if idx == 0 {
                    "正文".to_string()
                } else {
                    format!("第 {} 节", idx + 1)
                },
                start_byte: chunk_start,
                end_byte: file_len,
                is_volume: false,
            });
        }
        fallback_chunks
    } else {
        let mut out = Vec::with_capacity(headings.len() + 1);
        if headings[0].0.saturating_sub(bom_len) > PREAMBLE_THRESHOLD_BYTES {
            out.push(TxtChapterSpan {
                chapter_index: 0,
                title: "开始".to_string(),
                start_byte: bom_len,
                end_byte: headings[0].0,
                is_volume: false,
            });
        }
        for (i, (start, ch_title, is_volume)) in headings.iter().enumerate() {
            let start_byte = if i == 0 && out.is_empty() {
                bom_len
            } else {
                *start
            };
            let end_byte = headings.get(i + 1).map(|h| h.0).unwrap_or(file_len);
            let idx = out.len() as u32;
            out.push(TxtChapterSpan {
                chapter_index: idx,
                title: ch_title.clone(),
                start_byte,
                end_byte,
                is_volume: *is_volume,
            });
        }
        out
    };

    Ok(TxtIndexResult {
        encoding: encoding.name().to_string(),
        title,
        author,
        description,
        chapters,
    })
}

pub fn decode_txt_slice(raw: &[u8], encoding_name: &str) -> String {
    let encoding = Encoding::for_label(encoding_name.as_bytes()).unwrap_or(UTF_8);
    let (decoded, _) = encoding.decode_without_bom_handling(raw);
    decoded
        .trim_start_matches('\u{feff}')
        .replace("\r\n", "\n")
        .replace('\r', "\n")
}

pub fn read_txt_chapter_plain(
    path: &Path,
    encoding_name: &str,
    span: &TxtChapterSpan,
) -> ReaderResult<String> {
    let mut file = File::open(path)?;
    file.seek(SeekFrom::Start(span.start_byte))?;
    let byte_len = span.end_byte.saturating_sub(span.start_byte) as usize;
    let mut raw = vec![0u8; byte_len];
    if byte_len > 0 {
        file.read_exact(&mut raw)?;
    }
    Ok(decode_txt_slice(&raw, encoding_name))
}

pub fn render_txt_chapter_xhtml(title: &str, plain: &str) -> String {
    let clean_title = title.trim();
    let mut body = String::with_capacity(plain.len() + 256);
    body.push_str("<article class=\"txt-chapter\">\n");
    body.push_str("  <h1 class=\"chapter-title\">");
    body.push_str(&xml_escape(clean_title));
    body.push_str("</h1>\n");

    let mut skipped_title = false;
    for raw_line in plain.lines() {
        let line = raw_line.trim();
        if line.is_empty() {
            continue;
        }
        if !skipped_title && line == clean_title {
            skipped_title = true;
            continue;
        }
        skipped_title = true;
        body.push_str("  <p>");
        body.push_str(&xml_escape(line));
        body.push_str("</p>\n");
    }

    body.push_str("</article>\n");
    body
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    fn temp_path(name: &str) -> std::path::PathBuf {
        std::env::temp_dir().join(format!("reader-txt-test-{}-{name}", std::process::id()))
    }

    #[test]
    fn indexes_utf8_chinese_volumes_and_chapters_with_preamble() {
        let path = temp_path("cn_novel.txt");
        let preamble =
            "书名：星海漫游指南\n作者：林远\n".to_string() + &"序言背景介绍内容。".repeat(20);
        let content = format!(
            "{preamble}\n第一卷 启程\n卷引言内容。\n第一章 初遇\n夜色降临，飞船缓缓升空。\n第二章 远航\n星门开启，跃迁倒计时。\nChapter 3 Arrival\nOrbit established.\n"
        );
        std::fs::write(&path, content.as_bytes()).unwrap();

        let indexed = index_txt_file(&path, "星海漫游指南.txt", None).unwrap();
        assert_eq!(indexed.encoding, "UTF-8");
        assert_eq!(indexed.title, "星海漫游指南");
        assert_eq!(indexed.author, "林远");
        assert_eq!(indexed.chapters.len(), 5);
        assert_eq!(indexed.chapters[0].title, "开始");
        assert!(indexed.chapters[1].is_volume);
        assert_eq!(indexed.chapters[1].title, "第一卷 启程");
        assert!(!indexed.chapters[2].is_volume);
        assert_eq!(indexed.chapters[4].title, "Chapter 3 Arrival");

        let ch2 = read_txt_chapter_plain(&path, &indexed.encoding, &indexed.chapters[2]).unwrap();
        assert!(ch2.contains("飞船缓缓升空"));
        let xhtml = render_txt_chapter_xhtml(&indexed.chapters[2].title, &ch2);
        assert!(xhtml.contains("<h1 class=\"chapter-title\">第一章 初遇</h1>"));
        assert_eq!(xhtml.matches("第一章 初遇").count(), 1);
        assert!(xhtml.contains("<p>夜色降临，飞船缓缓升空。</p>"));

        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn detects_gbk_encoding_and_supports_custom_regex() {
        let path = temp_path("gbk_book.txt");
        let text = "【001】山风\n清晨的山谷很安静。\n【002】暮色\n晚霞染红了天边。\n";
        let (encoded, _, _) = encoding_rs::GB18030.encode(text);
        std::fs::write(&path, encoded.as_ref()).unwrap();

        let indexed =
            index_txt_file(&path, "《山谷笔记》作者：苏叶.txt", Some(r"^【\d+】.*$")).unwrap();
        assert!(indexed.encoding == "GBK" || indexed.encoding == "gb18030");
        assert_eq!(indexed.title, "山谷笔记");
        assert_eq!(indexed.author, "苏叶");
        assert_eq!(indexed.chapters.len(), 2);
        assert_eq!(indexed.chapters[0].title, "【001】山风");

        let ch1 = read_txt_chapter_plain(&path, &indexed.encoding, &indexed.chapters[1]).unwrap();
        assert!(ch1.contains("晚霞染红了天边"));

        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn falls_back_to_chunking_when_no_headings_exist() {
        let path = temp_path("no_headings.txt");
        let line = "这是一段没有任何章节标题的普通长文本内容。\n";
        let mut f = File::create(&path).unwrap();
        for _ in 0..1600 {
            f.write_all(line.as_bytes()).unwrap();
        }
        drop(f);

        let indexed = index_txt_file(&path, "plain_notes.txt", None).unwrap();
        assert!(indexed.chapters.len() >= 2);
        assert_eq!(indexed.chapters[0].title, "第 1 节");
        assert_eq!(
            indexed.chapters.last().unwrap().end_byte,
            std::fs::metadata(&path).unwrap().len()
        );

        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn handles_utf16le_bom_files() {
        let path = temp_path("utf16.txt");
        let text = "第一章 黎明\n日光穿透薄雾。\n第二章 正午\n微风拂过湖面。\n";
        let mut bytes = vec![0xFFu8, 0xFEu8];
        for unit in text.encode_utf16() {
            bytes.extend_from_slice(&unit.to_le_bytes());
        }
        std::fs::write(&path, &bytes).unwrap();

        let indexed = index_txt_file(&path, "utf16.txt", None).unwrap();
        assert_eq!(indexed.encoding, "UTF-16LE");
        assert_eq!(indexed.chapters.len(), 2);
        let ch1 = read_txt_chapter_plain(&path, &indexed.encoding, &indexed.chapters[1]).unwrap();
        assert!(ch1.contains("微风拂过湖面"));

        let _ = std::fs::remove_file(&path);
    }
}
