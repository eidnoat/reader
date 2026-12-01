use crate::encode_cover_jpeg;
use image::{DynamicImage, RgbaImage};
use pdfium_render::prelude::*;
use reader_model::{ReaderError, ReaderResult, TocItem};
use serde::{Deserialize, Serialize};
use std::collections::VecDeque;
use std::fs::File;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::{mpsc, Mutex, OnceLock};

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

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PdfNormalizedRect {
    pub left: f32,
    pub top: f32,
    pub right: f32,
    pub bottom: f32,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PdfTextHit {
    pub char_index: u32,
    pub word_start: u32,
    pub word_end: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PdfTextSelection {
    pub start_char: u32,
    pub end_char: u32,
    pub text: String,
    pub rects: Vec<PdfNormalizedRect>,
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
        reply: mpsc::SyncSender<ReaderResult<PdfPageTextData>>,
    },
    HitTestText {
        path: PathBuf,
        page_index: u32,
        norm_x: f32,
        norm_y: f32,
        snap_to_nearest: bool,
        reply: mpsc::SyncSender<ReaderResult<Option<PdfTextHit>>>,
    },
    SelectTextRange {
        path: PathBuf,
        page_index: u32,
        start_char: u32,
        end_char: u32,
        reply: mpsc::SyncSender<ReaderResult<PdfTextSelection>>,
    },
    PageSize {
        path: PathBuf,
        page_index: u32,
        reply: mpsc::SyncSender<ReaderResult<(f32, f32)>>,
    },
}

struct PdfWorkerHandle {
    tx: mpsc::Sender<PdfCommand>,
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
        let (cmd_tx, cmd_rx) = mpsc::channel::<PdfCommand>();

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
                run_worker_loop(pdfium, cmd_rx);
            })
            .map_err(|e| format!("failed to spawn PDFium worker thread: {e}"))?;

        match init_rx.recv() {
            Ok(Ok(())) => Ok(PdfWorkerHandle { tx: cmd_tx }),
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

fn run_worker_loop(pdfium: &'static Pdfium, rx: mpsc::Receiver<PdfCommand>) {
    let mut cache: VecDeque<CachedDoc> = VecDeque::with_capacity(MAX_CACHED_DOCS);

    while let Ok(cmd) = rx.recv() {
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
                    let segments = text_obj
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
                        .collect();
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
            PdfCommand::HitTestText {
                path,
                page_index,
                norm_x,
                norm_y,
                snap_to_nearest,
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
                    let total_chars = text_obj.len();
                    if total_chars <= 0 {
                        return Ok(None);
                    }
                    let chars = text_obj.chars();
                    let pdf_x = norm_x.clamp(0.0, 1.0) * w;
                    let pdf_y = (1.0 - norm_y.clamp(0.0, 1.0)) * h;

                    let mut hit_idx = chars
                        .get_char_near_point(
                            PdfPoints::new(pdf_x),
                            PdfPoints::new(6.0),
                            PdfPoints::new(pdf_y),
                            PdfPoints::new(6.0),
                        )
                        .map(|c| c.index());

                    if hit_idx.is_none() && snap_to_nearest {
                        let mut best_idx: Option<usize> = None;
                        let mut best_score = f32::INFINITY;
                        for ch in chars.iter() {
                            let Some(uc) = ch.unicode_char() else {
                                continue;
                            };
                            if uc.is_control() || uc.is_whitespace() {
                                continue;
                            }
                            let Ok(b) = ch.loose_bounds().or_else(|_| ch.tight_bounds()) else {
                                continue;
                            };
                            let left = b.left().value;
                            let right = b.right().value;
                            let bottom = b.bottom().value;
                            let top = b.top().value;
                            let dx = if pdf_x < left {
                                left - pdf_x
                            } else if pdf_x > right {
                                pdf_x - right
                            } else {
                                0.0
                            };
                            let dy = if pdf_y < bottom {
                                bottom - pdf_y
                            } else if pdf_y > top {
                                pdf_y - top
                            } else {
                                0.0
                            };
                            // Weight vertical distance higher so dragging into side margins
                            // snaps cleanly to the start/end of the current line.
                            let score = dx + dy * 4.0;
                            if score < best_score {
                                best_score = score;
                                best_idx = Some(ch.index());
                            }
                        }
                        hit_idx = best_idx;
                    }

                    let Some(char_idx) = hit_idx else {
                        return Ok(None);
                    };
                    let total_usize = total_chars as usize;
                    if char_idx >= total_usize {
                        return Ok(None);
                    }
                    let (word_start, word_end) =
                        compute_word_bounds_in_page(&chars, total_usize, char_idx);
                    Ok(Some(PdfTextHit {
                        char_index: char_idx as u32,
                        word_start: word_start as u32,
                        word_end: word_end as u32,
                    }))
                })();
                let _ = reply.send(res);
            }
            PdfCommand::SelectTextRange {
                path,
                page_index,
                start_char,
                end_char,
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
                    let total_chars = text_obj.len();
                    if total_chars <= 0 {
                        return Ok(PdfTextSelection {
                            start_char: 0,
                            end_char: 0,
                            text: String::new(),
                            rects: Vec::new(),
                        });
                    }
                    let max_idx = (total_chars as u32).saturating_sub(1);
                    let lo = start_char.min(end_char).min(max_idx);
                    let hi = start_char.max(end_char).min(max_idx);
                    let count = hi - lo + 1;

                    let raw_rects: Vec<PdfNormalizedRect> = text_obj
                        .segments_subset(lo as usize, count as usize)
                        .iter()
                        .filter_map(|seg| {
                            let b = seg.bounds();
                            let left = (b.left().value / w).clamp(0.0, 1.0);
                            let top = (1.0 - (b.top().value / h)).clamp(0.0, 1.0);
                            let right = (b.right().value / w).clamp(0.0, 1.0);
                            let bottom = (1.0 - (b.bottom().value / h)).clamp(0.0, 1.0);
                            if right > left && bottom > top {
                                Some(PdfNormalizedRect {
                                    left,
                                    top,
                                    right,
                                    bottom,
                                })
                            } else {
                                None
                            }
                        })
                        .collect();
                    let rects = merge_line_rects(raw_rects);

                    let chars = text_obj.chars();
                    let mut raw_chars = Vec::with_capacity(count as usize);
                    for i in (lo as usize)..=(hi as usize) {
                        if let Ok(ch) = chars.get(i) {
                            if let Some(uc) = ch.unicode_char() {
                                raw_chars.push(uc);
                            }
                        }
                    }
                    let text = stitch_selected_chars(&raw_chars);

                    Ok(PdfTextSelection {
                        start_char: lo,
                        end_char: hi,
                        text,
                        rects,
                    })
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
    handle
        .tx
        .send(build_cmd(tx))
        .map_err(|e| ReaderError::Internal(format!("PDF worker send failed: {e}")))?;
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
        reply,
    })
}

pub fn pdf_page_size(path: &Path, page_index: u32) -> ReaderResult<(f32, f32)> {
    let p = path.to_path_buf();
    call_worker(|reply| PdfCommand::PageSize {
        path: p,
        page_index,
        reply,
    })
}

pub fn hit_test_pdf_text(
    path: &Path,
    page_index: u32,
    norm_x: f32,
    norm_y: f32,
    snap_to_nearest: bool,
) -> ReaderResult<Option<PdfTextHit>> {
    let p = path.to_path_buf();
    call_worker(|reply| PdfCommand::HitTestText {
        path: p,
        page_index,
        norm_x,
        norm_y,
        snap_to_nearest,
        reply,
    })
}

pub fn select_pdf_text_range(
    path: &Path,
    page_index: u32,
    start_char: u32,
    end_char: u32,
) -> ReaderResult<PdfTextSelection> {
    let p = path.to_path_buf();
    call_worker(|reply| PdfCommand::SelectTextRange {
        path: p,
        page_index,
        start_char,
        end_char,
        reply,
    })
}

fn is_cjk_char(c: char) -> bool {
    matches!(
        c as u32,
        0x3400..=0x4DBF
            | 0x4E00..=0x9FFF
            | 0xF900..=0xFAFF
            | 0x20000..=0x2A6DF
            | 0x3040..=0x309F
            | 0x30A0..=0x30FF
            | 0xAC00..=0xD7AF
    )
}

fn is_word_char(c: char) -> bool {
    !is_cjk_char(c) && (c.is_alphanumeric() || c == '_')
}

fn is_internal_word_connector(c: char) -> bool {
    matches!(c, '\'' | '’' | '-')
}

fn compute_word_bounds_in_page(
    chars: &PdfPageTextChars<'_>,
    total_chars: usize,
    idx: usize,
) -> (usize, usize) {
    let char_at = |i: usize| -> Option<char> {
        if i >= total_chars {
            return None;
        }
        chars.get(i).ok().and_then(|c| c.unicode_char())
    };
    let Some(center) = char_at(idx) else {
        return (idx, idx);
    };
    if !is_word_char(center) {
        return (idx, idx);
    }

    let mut start = idx;
    while start > 0 {
        let Some(prev) = char_at(start - 1) else {
            break;
        };
        let keep_connector = is_internal_word_connector(prev)
            && start >= 2
            && char_at(start - 2).is_some_and(is_word_char);
        if is_word_char(prev) || keep_connector {
            start -= 1;
        } else {
            break;
        }
    }

    let mut end = idx;
    while end + 1 < total_chars {
        let Some(next) = char_at(end + 1) else {
            break;
        };
        let keep_connector = is_internal_word_connector(next)
            && end + 2 < total_chars
            && char_at(end + 2).is_some_and(is_word_char);
        if is_word_char(next) || keep_connector {
            end += 1;
        } else {
            break;
        }
    }

    (start, end)
}

fn merge_line_rects(rects: Vec<PdfNormalizedRect>) -> Vec<PdfNormalizedRect> {
    let mut out: Vec<PdfNormalizedRect> = Vec::with_capacity(rects.len());
    for r in rects {
        if let Some(prev) = out.last_mut() {
            let min_h = (prev.bottom - prev.top).min(r.bottom - r.top).max(1e-5);
            let overlap_y = (prev.bottom.min(r.bottom) - prev.top.max(r.top)).max(0.0);
            let same_line = overlap_y / min_h >= 0.65
                || ((prev.top - r.top).abs() <= 0.004 && (prev.bottom - r.bottom).abs() <= 0.004);
            let close_x = r.left <= prev.right + 0.006 && r.right >= prev.left - 0.006;
            if same_line && close_x {
                prev.left = prev.left.min(r.left);
                prev.top = prev.top.min(r.top);
                prev.right = prev.right.max(r.right);
                prev.bottom = prev.bottom.max(r.bottom);
                continue;
            }
        }
        out.push(r);
    }
    out
}

fn stitch_selected_chars(raw_chars: &[char]) -> String {
    let mut normalized: Vec<char> = Vec::with_capacity(raw_chars.len());
    let mut i = 0;
    while i < raw_chars.len() {
        let c = raw_chars[i];
        if c == '\0' {
            i += 1;
            continue;
        }
        if c == '\r' {
            normalized.push('\n');
            if i + 1 < raw_chars.len() && raw_chars[i + 1] == '\n' {
                i += 2;
            } else {
                i += 1;
            }
            continue;
        }
        normalized.push(c);
        i += 1;
    }

    let mut out = String::with_capacity(normalized.len());
    let mut idx = 0;
    while idx < normalized.len() {
        let c = normalized[idx];
        // Drop soft hyphen unconditionally.
        if c == '\u{00AD}' {
            if idx + 1 < normalized.len() && normalized[idx + 1] == '\n' {
                idx += 2;
            } else {
                idx += 1;
            }
            continue;
        }
        // Join line-break hyphenation when an ASCII word breaks across a line: "algo-\nrithm".
        if c == '-'
            && idx > 0
            && idx + 2 < normalized.len()
            && normalized[idx + 1] == '\n'
            && normalized[idx - 1].is_ascii_alphabetic()
            && normalized[idx + 2].is_ascii_lowercase()
        {
            idx += 2;
            continue;
        }
        out.push(c);
        idx += 1;
    }
    out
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

    #[test]
    fn stitches_hyphenated_line_breaks_and_crlf() {
        let chars: Vec<char> = "an algo-\r\nrithm and well-\r\nKnown\r\n中文"
            .chars()
            .collect();
        let stitched = stitch_selected_chars(&chars);
        assert_eq!(stitched, "an algorithm and well-\nKnown\n中文");
    }

    #[test]
    fn merges_adjacent_same_line_rects() {
        let merged = merge_line_rects(vec![
            PdfNormalizedRect {
                left: 0.1,
                top: 0.2,
                right: 0.3,
                bottom: 0.22,
            },
            PdfNormalizedRect {
                left: 0.302,
                top: 0.201,
                right: 0.5,
                bottom: 0.221,
            },
            PdfNormalizedRect {
                left: 0.1,
                top: 0.24,
                right: 0.4,
                bottom: 0.26,
            },
        ]);
        assert_eq!(merged.len(), 2);
        assert!((merged[0].left - 0.1).abs() < 1e-6);
        assert!((merged[0].right - 0.5).abs() < 1e-6);
        assert!((merged[1].top - 0.24).abs() < 1e-6);
    }
}
