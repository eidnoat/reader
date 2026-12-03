use crate::encode_cover_jpeg;
use image::{DynamicImage, RgbaImage};
use pdfium_render::prelude::*;
use reader_model::{ReaderError, ReaderResult, TocItem};
use serde::{Deserialize, Serialize};
use std::collections::VecDeque;
use std::fs::File;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::{mpsc, Condvar, Mutex, OnceLock};

const MAX_CACHED_DOCS: usize = 2;

static PDFIUM_SEARCH_DIR: OnceLock<Mutex<Option<PathBuf>>> = OnceLock::new();
static PDF_WORKER: OnceLock<Result<PdfWorkerHandle, String>> = OnceLock::new();

#[derive(Debug, Clone)]
pub struct PdfMetadata {
    pub title: Option<String>,
    pub author: Option<String>,
    pub description: Option<String>,
    pub page_count: u32,
    pub toc: Vec<TocItem>,
    pub cover_jpeg: Option<Vec<u8>>,
}

#[derive(Debug, Clone)]
pub struct PdfRenderedPage {
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PdfTextSegment {
    pub text: String,
    pub left: f32,
    pub top: f32,
    pub right: f32,
    pub bottom: f32,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PdfPageTextData {
    pub full_text: String,
    pub segments: Vec<PdfTextSegment>,
}

enum PdfCommand {
    Inspect {
        path: PathBuf,
        include_cover: bool,
        reply: mpsc::SyncSender<ReaderResult<PdfMetadata>>,
    },
    RenderPage {
        path: PathBuf,
        page_index: u32,
        target_width_px: u32,
        reply: mpsc::SyncSender<ReaderResult<PdfRenderedPage>>,
    },
    ExtractPageText {
        path: PathBuf,
        page_index: u32,
        include_segments: bool,
        reply: mpsc::SyncSender<ReaderResult<PdfPageTextData>>,
    },
    PageSize {
        path: PathBuf,
        page_index: u32,
        reply: mpsc::SyncSender<ReaderResult<(f32, f32)>>,
    },
}

#[derive(Default)]
struct PdfQueues {
    high: VecDeque<PdfCommand>,
    low: VecDeque<PdfCommand>,
}

struct PdfWorkerHandle {
    queue: std::sync::Arc<(Mutex<PdfQueues>, Condvar)>,
}

impl PdfCommand {
    fn is_high_priority(&self) -> bool {
        !matches!(
            self,
            PdfCommand::ExtractPageText {
                include_segments: false,
                ..
            }
        )
    }
}

pub fn set_pdfium_search_dir(dir: PathBuf) {
    let lock = PDFIUM_SEARCH_DIR.get_or_init(|| Mutex::new(None));
    if let Ok(mut guard) = lock.lock() {
        *guard = Some(dir);
    }
}

pub fn is_valid_pdf_header(path: &Path) -> ReaderResult<bool> {
    let mut file = File::open(path)?;
    let mut buf = [0u8; 1024];
    let n = file.read(&mut buf)?;
    Ok(buf[..n].windows(5).any(|w| w == b"%PDF-"))
}

fn bind_pdfium() -> Result<&'static Pdfium, String> {
    let search_dir = PDFIUM_SEARCH_DIR
        .get()
        .and_then(|m| m.lock().ok())
        .and_then(|g| g.clone());

    if let Some(dir) = search_dir {
        let candidates = [
            Pdfium::pdfium_platform_library_name_at_path(&dir),
            dir.join("pdfium.framework").join("pdfium"),
            dir.join("libpdfium.dylib"),
        ];
        for candidate in &candidates {
            if let Ok(bindings) = Pdfium::bind_to_library(candidate) {
                return Ok(Box::leak(Box::new(Pdfium::new(bindings))));
            }
        }
    }
    for lib_name in ["libpdfium.so", "libpdfium.dylib", "pdfium.framework/pdfium"] {
        if let Ok(bindings) = Pdfium::bind_to_library(lib_name) {
            return Ok(Box::leak(Box::new(Pdfium::new(bindings))));
        }
    }
    let bindings = Pdfium::bind_to_system_library()
        .map_err(|e| format!("PDFium shared library unavailable: {e}"))?;
    Ok(Box::leak(Box::new(Pdfium::new(bindings))))
}

fn worker() -> ReaderResult<&'static PdfWorkerHandle> {
    let res = PDF_WORKER.get_or_init(|| {
        let (init_tx, init_rx) = mpsc::sync_channel::<Result<(), String>>(1);
        let queue = std::sync::Arc::new((Mutex::new(PdfQueues::default()), Condvar::new()));
        let worker_queue = std::sync::Arc::clone(&queue);

        std::thread::Builder::new()
            .name("pdfium-worker".to_string())
            .spawn(move || {
                let pdfium = match bind_pdfium() {
                    Ok(p) => {
                        let _ = init_tx.send(Ok(()));
                        p
                    }
                    Err(e) => {
                        let _ = init_tx.send(Err(e));
                        return;
                    }
                };
                run_worker_loop(pdfium, worker_queue);
            })
            .map_err(|e| format!("failed to spawn PDFium worker thread: {e}"))?;

        match init_rx.recv() {
            Ok(Ok(())) => Ok(PdfWorkerHandle { queue }),
            Ok(Err(e)) => Err(e),
            Err(e) => Err(format!("PDFium worker init channel closed: {e}")),
        }
    });

    res.as_ref()
        .map_err(|msg| ReaderError::InvalidFormat(msg.clone()))
}

struct CachedDoc {
    key: (PathBuf, u64),
    doc: PdfDocument<'static>,
}

fn open_cached_doc<'a>(
    pdfium: &'static Pdfium,
    cache: &'a mut VecDeque<CachedDoc>,
    path: &Path,
) -> ReaderResult<&'a PdfDocument<'static>> {
    let file_len = std::fs::metadata(path)?.len();
    let key = (path.to_path_buf(), file_len);
    if let Some(pos) = cache.iter().position(|c| c.key == key) {
        if let Some(hit) = cache.remove(pos) {
            cache.push_back(hit);
        }
        return Ok(&cache.back().expect("just pushed").doc);
    }

    let doc = pdfium
        .load_pdf_from_file(path, None)
        .map_err(|e| ReaderError::InvalidFormat(format!("failed to open PDF: {e}")))?;
    if cache.len() >= MAX_CACHED_DOCS {
        cache.pop_front();
    }
    cache.push_back(CachedDoc { key, doc });
    Ok(&cache.back().expect("just pushed").doc)
}

fn walk_bookmarks<'a>(first: Option<PdfBookmark<'a>>, level: u8, out: &mut Vec<TocItem>) {
    let mut cur = first;
    while let Some(bm) = cur {
        if out.len() >= 2000 {
            break;
        }
        let title = bm.title().unwrap_or_default().trim().to_string();
        let page = bm
            .destination()
            .and_then(|d| d.page_index().ok())
            .and_then(|p| u32::try_from(p).ok());
        if !title.is_empty() {
            let idx = out.len() as u32;
            out.push(TocItem {
                index: idx,
                title,
                href: page.map(|p| format!("page:{p}")).unwrap_or_default(),
                level: level.min(4),
                page,
            });
        }
        if level < 4 {
            walk_bookmarks(bm.first_child(), level + 1, out);
        }
        cur = bm.next_sibling();
    }
}

fn render_doc_page(
    doc: &PdfDocument<'static>,
    page_index: u32,
    target_width_px: u32,
) -> ReaderResult<PdfRenderedPage> {
    let total = u32::try_from(doc.pages().len()).unwrap_or(0);
    if page_index >= total {
        return Err(ReaderError::NotFound(format!(
            "PDF page {page_index} out of bounds (total {total})"
        )));
    }
    let idx = PdfPageIndex::try_from(page_index)
        .map_err(|_| ReaderError::NotFound("PDF page index overflow".to_string()))?;
    let page = doc
        .pages()
        .get(idx)
        .map_err(|e| ReaderError::InvalidFormat(format!("PDF page load error: {e}")))?;

    let clamped_w = i32::try_from(target_width_px.clamp(64, 4096)).unwrap_or(1080);
    let config = PdfRenderConfig::new()
        .set_target_width(clamped_w)
        .set_format(PdfBitmapFormat::BGRA)
        .clear_before_rendering(true)
        .set_clear_color(PdfColor::WHITE)
        .render_annotations(true)
        .render_form_data(true);

    let bitmap = page
        .render_with_config(&config)
        .map_err(|e| ReaderError::InvalidFormat(format!("PDF render error: {e}")))?;

    let width = u32::try_from(bitmap.width()).unwrap_or(0);
    let height = u32::try_from(bitmap.height()).unwrap_or(0);
    let rgba = bitmap.as_rgba_bytes();
    Ok(PdfRenderedPage {
        width,
        height,
        rgba,
    })
}

fn next_pdf_command(queue: &(Mutex<PdfQueues>, Condvar)) -> Option<PdfCommand> {
    let (lock, cv) = queue;
    let mut guard = lock.lock().ok()?;
    loop {
        if let Some(cmd) = guard.high.pop_front() {
            return Some(cmd);
        }
        if let Some(cmd) = guard.low.pop_front() {
            return Some(cmd);
        }
        guard = cv.wait(guard).ok()?;
    }
}

fn run_worker_loop(pdfium: &'static Pdfium, queue: std::sync::Arc<(Mutex<PdfQueues>, Condvar)>) {
    let mut cache: VecDeque<CachedDoc> = VecDeque::with_capacity(MAX_CACHED_DOCS);

    while let Some(cmd) = next_pdf_command(&queue) {
        match cmd {
            PdfCommand::Inspect {
                path,
                include_cover,
                reply,
            } => {
                let res = (|| {
                    let doc = open_cached_doc(pdfium, &mut cache, &path)?;
                    let meta = doc.metadata();
                    let title = meta
                        .get(PdfDocumentMetadataTagType::Title)
                        .map(|t| t.value().trim().to_string())
                        .filter(|s| !s.is_empty());
                    let author = meta
                        .get(PdfDocumentMetadataTagType::Author)
                        .map(|t| t.value().trim().to_string())
                        .filter(|s| !s.is_empty());
                    let description = meta
                        .get(PdfDocumentMetadataTagType::Subject)
                        .map(|t| t.value().trim().to_string())
                        .filter(|s| !s.is_empty());
                    let page_count = u32::try_from(doc.pages().len()).unwrap_or(0);

                    let mut toc = Vec::new();
                    walk_bookmarks(doc.bookmarks().root(), 0, &mut toc);

                    let cover_jpeg = if include_cover && page_count > 0 {
                        render_doc_page(doc, 0, 512).ok().and_then(|p| {
                            RgbaImage::from_raw(p.width, p.height, p.rgba).and_then(|rgba_img| {
                                encode_cover_jpeg(DynamicImage::ImageRgba8(rgba_img)).ok()
                            })
                        })
                    } else {
                        None
                    };

                    Ok(PdfMetadata {
                        title,
                        author,
                        description,
                        page_count,
                        toc,
                        cover_jpeg,
                    })
                })();
                let _ = reply.send(res);
            }
            PdfCommand::RenderPage {
                path,
                page_index,
                target_width_px,
                reply,
            } => {
                let res = (|| {
                    let doc = open_cached_doc(pdfium, &mut cache, &path)?;
                    render_doc_page(doc, page_index, target_width_px)
                })();
                let _ = reply.send(res);
            }
            PdfCommand::ExtractPageText {
                path,
                page_index,
                include_segments,
                reply,
            } => {
                let res = (|| {
                    let doc = open_cached_doc(pdfium, &mut cache, &path)?;
                    let total = u32::try_from(doc.pages().len()).unwrap_or(0);
                    if page_index >= total {
                        return Err(ReaderError::NotFound(format!(
                            "PDF page {page_index} out of bounds"
                        )));
                    }
                    let idx = PdfPageIndex::try_from(page_index)
                        .map_err(|_| ReaderError::NotFound("PDF page overflow".to_string()))?;
                    let page = doc
                        .pages()
                        .get(idx)
                        .map_err(|e| ReaderError::InvalidFormat(e.to_string()))?;
                    let w = page.width().value.max(1.0);
                    let h = page.height().value.max(1.0);
                    let text_obj = page
                        .text()
                        .map_err(|e| ReaderError::InvalidFormat(e.to_string()))?;
                    let full_text = text_obj.all();
                    let segments = if include_segments {
                        text_obj
                            .segments()
                            .iter()
                            .filter_map(|seg| {
                                let s = seg.text();
                                if s.trim().is_empty() {
                                    return None;
                                }
                                let b = seg.bounds();
                                Some(PdfTextSegment {
                                    text: s,
                                    left: (b.left().value / w).clamp(0.0, 1.0),
                                    top: (1.0 - (b.top().value / h)).clamp(0.0, 1.0),
                                    right: (b.right().value / w).clamp(0.0, 1.0),
                                    bottom: (1.0 - (b.bottom().value / h)).clamp(0.0, 1.0),
                                })
                            })
                            .collect()
                    } else {
                        Vec::new()
                    };
                    Ok(PdfPageTextData {
                        full_text,
                        segments,
                    })
                })();
                let _ = reply.send(res);
            }
            PdfCommand::PageSize {
                path,
                page_index,
                reply,
            } => {
                let res = (|| {
                    let doc = open_cached_doc(pdfium, &mut cache, &path)?;
                    let idx = PdfPageIndex::try_from(page_index)
                        .map_err(|_| ReaderError::NotFound("PDF page overflow".to_string()))?;
                    let page = doc
                        .pages()
                        .get(idx)
                        .map_err(|e| ReaderError::InvalidFormat(e.to_string()))?;
                    Ok((page.width().value, page.height().value))
                })();
                let _ = reply.send(res);
            }
        }
    }
}

fn call_worker<T>(
    build_cmd: impl FnOnce(mpsc::SyncSender<ReaderResult<T>>) -> PdfCommand,
) -> ReaderResult<T> {
    let handle = worker()?;
    let (tx, rx) = mpsc::sync_channel(1);
    let cmd = build_cmd(tx);
    let high = cmd.is_high_priority();
    {
        let (lock, cv) = &*handle.queue;
        let mut guard = lock
            .lock()
            .map_err(|_| ReaderError::Internal("PDF worker queue lock poisoned".to_string()))?;
        if high {
            guard.high.push_back(cmd);
        } else {
            guard.low.push_back(cmd);
        }
        cv.notify_one();
    }
    rx.recv()
        .map_err(|e| ReaderError::Internal(format!("PDF worker recv failed: {e}")))?
}

pub fn inspect_pdf(path: &Path) -> ReaderResult<PdfMetadata> {
    let p = path.to_path_buf();
    call_worker(|reply| PdfCommand::Inspect {
        path: p,
        include_cover: true,
        reply,
    })
}

pub fn inspect_pdf_without_cover(path: &Path) -> ReaderResult<PdfMetadata> {
    let p = path.to_path_buf();
    call_worker(|reply| PdfCommand::Inspect {
        path: p,
        include_cover: false,
        reply,
    })
}

pub fn render_pdf_page(
    path: &Path,
    page_index: u32,
    target_width_px: u32,
) -> ReaderResult<PdfRenderedPage> {
    let p = path.to_path_buf();
    call_worker(|reply| PdfCommand::RenderPage {
        path: p,
        page_index,
        target_width_px,
        reply,
    })
}

pub fn extract_pdf_page_text(path: &Path, page_index: u32) -> ReaderResult<PdfPageTextData> {
    let p = path.to_path_buf();
    call_worker(|reply| PdfCommand::ExtractPageText {
        path: p,
        page_index,
        include_segments: true,
        reply,
    })
}

pub fn extract_pdf_page_plain_text(path: &Path, page_index: u32) -> ReaderResult<String> {
    let p = path.to_path_buf();
    call_worker(|reply| PdfCommand::ExtractPageText {
        path: p,
        page_index,
        include_segments: false,
        reply,
    })
    .map(|d| d.full_text)
}

pub fn pdf_page_size(path: &Path, page_index: u32) -> ReaderResult<(f32, f32)> {
    let p = path.to_path_buf();
    call_worker(|reply| PdfCommand::PageSize {
        path: p,
        page_index,
        reply,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validates_pdf_magic_header() {
        let path = std::env::temp_dir().join(format!("reader-pdf-hdr-{}.pdf", std::process::id()));
        std::fs::write(&path, b"%PDF-1.7\n1 0 obj\n<<>>\nendobj\n").unwrap();
        assert!(is_valid_pdf_header(&path).unwrap());

        std::fs::write(&path, b"NOT A PDF").unwrap();
        assert!(!is_valid_pdf_header(&path).unwrap());
        let _ = std::fs::remove_file(&path);
    }
}
