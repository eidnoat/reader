pub mod epub;
pub mod pdf;
pub mod txt;

use image::codecs::jpeg::JpegEncoder;
use image::{DynamicImage, ExtendedColorType, ImageEncoder};
use reader_model::{BookFormat, ReaderError, ReaderResult};
use std::path::Path;

pub fn detect_format(path: &Path) -> ReaderResult<BookFormat> {
    let ext = path
        .extension()
        .and_then(|s| s.to_str())
        .ok_or_else(|| ReaderError::InvalidFormat("file has no extension".to_string()))?;
    BookFormat::from_extension(ext)
        .ok_or_else(|| ReaderError::InvalidFormat(format!("unsupported extension: .{ext}")))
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
}
