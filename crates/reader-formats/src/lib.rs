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
