pub mod epub;
pub mod pdf;
pub mod txt;
pub mod xhtml;

pub use xhtml::{decode_xhtml_bytes, normalize_xhtml_for_html5, normalize_xhtml_str_for_html5};

use image::codecs::jpeg::JpegEncoder;
use image::{DynamicImage, ExtendedColorType, ImageEncoder};
use reader_model::{BookFormat, ChineseConversionMode, ReaderError, ReaderResult};
use std::path::Path;
use zhconv::{zhconv, Variant};

pub fn detect_format(path: &Path) -> ReaderResult<BookFormat> {
    let ext = path
        .extension()
        .and_then(|s| s.to_str())
        .ok_or_else(|| ReaderError::InvalidFormat("file has no extension".to_string()))?;
    BookFormat::from_extension(ext)
        .ok_or_else(|| ReaderError::InvalidFormat(format!("unsupported extension: .{ext}")))
}

pub fn convert_chinese_text(text: &str, mode: ChineseConversionMode) -> String {
    match mode {
        ChineseConversionMode::None => text.to_string(),
        ChineseConversionMode::T2S => zhconv(text, Variant::ZhHans),
        ChineseConversionMode::S2T => zhconv(text, Variant::ZhHant),
    }
}

pub fn convert_xhtml_chinese(xhtml: &str, mode: ChineseConversionMode) -> String {
    if mode == ChineseConversionMode::None || xhtml.is_empty() {
        return xhtml.to_string();
    }

    let bytes = xhtml.as_bytes();
    let len = bytes.len();
    let mut out = String::with_capacity(len + 64);
    let mut i = 0usize;
    let mut skip_raw_end: Option<&[u8]> = None;

    while i < len {
        if let Some(end_tag) = skip_raw_end {
            if let Some(pos) = find_ascii_case_insensitive(&bytes[i..], end_tag) {
                let abs_end = i + pos + end_tag.len();
                out.push_str(&xhtml[i..abs_end]);
                i = abs_end;
                skip_raw_end = None;
            } else {
                out.push_str(&xhtml[i..]);
                break;
            }
            continue;
        }

        if bytes[i] == b'<' {
            if bytes[i..].starts_with(b"<!--") {
                let end = bytes[i + 4..]
                    .windows(3)
                    .position(|w| w == b"-->")
                    .map(|p| i + 4 + p + 3)
                    .unwrap_or(len);
                out.push_str(&xhtml[i..end]);
                i = end;
                continue;
            }
            let tag_end = find_tag_close(bytes, i + 1);
            let tag_slice = &xhtml[i..tag_end];
            out.push_str(tag_slice);

            let lower_prefix = tag_slice.trim_start().as_bytes();
            let is_self_closing = tag_slice.trim_end().ends_with("/>");
            if !is_self_closing {
                if starts_with_tag(lower_prefix, b"<script") {
                    skip_raw_end = Some(b"</script>");
                } else if starts_with_tag(lower_prefix, b"<style") {
                    skip_raw_end = Some(b"</style>");
                }
            }
            i = tag_end;
        } else {
            let next_lt = bytes[i..]
                .iter()
                .position(|&b| b == b'<')
                .map(|p| i + p)
                .unwrap_or(len);
            out.push_str(&convert_chinese_text(&xhtml[i..next_lt], mode));
            i = next_lt;
        }
    }

    out
}

fn find_tag_close(bytes: &[u8], mut idx: usize) -> usize {
    let mut quote: Option<u8> = None;
    while idx < bytes.len() {
        let b = bytes[idx];
        match quote {
            Some(q) if b == q => quote = None,
            Some(_) => {}
            None if b == b'"' || b == b'\'' => quote = Some(b),
            None if b == b'>' => return idx + 1,
            _ => {}
        }
        idx += 1;
    }
    bytes.len()
}

fn starts_with_tag(slice: &[u8], prefix: &[u8]) -> bool {
    if slice.len() < prefix.len() {
        return false;
    }
    if !slice[..prefix.len()].eq_ignore_ascii_case(prefix) {
        return false;
    }
    slice
        .get(prefix.len())
        .is_some_and(|b| b.is_ascii_whitespace() || *b == b'>' || *b == b'/')
}

fn find_ascii_case_insensitive(haystack: &[u8], needle: &[u8]) -> Option<usize> {
    if needle.is_empty() || haystack.len() < needle.len() {
        return None;
    }
    haystack
        .windows(needle.len())
        .position(|w| w.eq_ignore_ascii_case(needle))
}

pub(crate) fn encode_cover_jpeg(img: DynamicImage) -> ReaderResult<Vec<u8>> {
    let resized = if img.width() > 512 || img.height() > 512 {
        img.resize(512, 512, image::imageops::FilterType::Triangle)
    } else {
        img
    };
    let rgb = resized.to_rgb8();
    let mut out = Vec::new();
    let encoder = JpegEncoder::new_with_quality(&mut out, 82);
    encoder
        .write_image(
            rgb.as_raw(),
            rgb.width(),
            rgb.height(),
            ExtendedColorType::Rgb8,
        )
        .map_err(|e| ReaderError::InvalidFormat(format!("cover JPEG encode failed: {e}")))?;
    Ok(out)
}

/// Decode an arbitrary cover image (PNG/JPEG/WebP/etc.) and normalize it to a
/// <= 512x512 JPEG byte buffer.
pub fn normalize_cover_jpeg_bytes(bytes: &[u8]) -> ReaderResult<Vec<u8>> {
    let img = image::load_from_memory(bytes)
        .map_err(|e| ReaderError::InvalidFormat(format!("invalid cover image: {e}")))?;
    encode_cover_jpeg(img)
}

pub(crate) fn xml_escape(input: &str) -> String {
    let mut out = String::with_capacity(input.len() + 16);
    for ch in input.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            c if c == '\t' || c == '\n' || c == '\r' || !c.is_control() => out.push(c),
            _ => {}
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn detects_supported_formats_only() {
        assert_eq!(
            detect_format(Path::new("book.txt")).unwrap(),
            BookFormat::Txt
        );
        assert_eq!(
            detect_format(Path::new("book.EPUB")).unwrap(),
            BookFormat::Epub
        );
        assert_eq!(
            detect_format(Path::new("book.pdf")).unwrap(),
            BookFormat::Pdf
        );
        assert!(detect_format(Path::new("book.mobi")).is_err());
    }

    #[test]
    fn converts_xhtml_text_preserving_tags_and_urls() {
        let html = r#"<article><style>.书{color:red}</style><a href="chapter_简体.xhtml" title="保留属性">简体中文阅读体验</a></article>"#;
        let s2t = convert_xhtml_chinese(html, ChineseConversionMode::S2T);
        assert!(s2t.contains(r#"<style>.书{color:red}</style>"#));
        assert!(s2t.contains(r#"href="chapter_简体.xhtml""#));
        assert!(s2t.contains(r#"title="保留属性""#));
        assert!(s2t.contains("簡體中文閱讀體驗"));

        let back = convert_xhtml_chinese(&s2t, ChineseConversionMode::T2S);
        assert!(back.contains("简体中文阅读体验"));
        assert_eq!(
            convert_xhtml_chinese(html, ChineseConversionMode::None),
            html
        );
    }
}
