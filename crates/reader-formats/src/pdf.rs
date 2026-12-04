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
pub struct PdfTextSelection {
    pub start_char: u32,
    pub end_char: u32,
    pub text: String,
    pub rects: Vec<PdfNormalizedRect>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PdfHighlightRangeRects {
    pub start_char: u32,
    pub end_char: u32,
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
        include_segments: bool,
        reply: mpsc::SyncSender<ReaderResult<PdfPageTextData>>,
    },
    PageSize {
        path: PathBuf,
        page_index: u32,
        reply: mpsc::SyncSender<ReaderResult<(f32, f32)>>,
    },
    HitTestChar {
        path: PathBuf,
        page_index: u32,
        norm_x: f32,
        norm_y: f32,
        reply: mpsc::SyncSender<ReaderResult<Option<u32>>>,
    },
    WordRangeAt {
        path: PathBuf,
        page_index: u32,
        norm_x: f32,
        norm_y: f32,
        reply: mpsc::SyncSender<ReaderResult<Option<PdfTextSelection>>>,
    },
    SelectionInfo {
        path: PathBuf,
        page_index: u32,
        start_char: u32,
        end_char: u32,
        reply: mpsc::SyncSender<ReaderResult<PdfTextSelection>>,
    },
    HighlightRects {
        path: PathBuf,
        page_index: u32,
        ranges: Vec<(u32, u32)>,
        reply: mpsc::SyncSender<ReaderResult<Vec<PdfHighlightRangeRects>>>,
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

fn norm_to_pdf_point(norm_x: f32, norm_y: f32, page_w: f32, page_h: f32) -> (f32, f32) {
    let x = norm_x.clamp(0.0, 1.0) * page_w.max(1.0);
    let y = (1.0 - norm_y.clamp(0.0, 1.0)) * page_h.max(1.0);
    (x, y)
}

fn pdf_rect_to_norm(
    left: f32,
    top: f32,
    right: f32,
    bottom: f32,
    page_w: f32,
    page_h: f32,
) -> Option<PdfNormalizedRect> {
    let w = page_w.max(1.0);
    let h = page_h.max(1.0);
    let nl = (left / w).clamp(0.0, 1.0);
    let nr = (right / w).clamp(0.0, 1.0);
    let nt = (1.0 - (top / h)).clamp(0.0, 1.0);
    let nb = (1.0 - (bottom / h)).clamp(0.0, 1.0);
    let l = nl.min(nr);
    let r = nl.max(nr);
    let t = nt.min(nb);
    let b = nt.max(nb);
    if r <= l + 1e-5 || b <= t + 1e-5 {
        return None;
    }
    Some(PdfNormalizedRect {
        left: l,
        top: t,
        right: r,
        bottom: b,
    })
}

fn merge_line_rects(rects: Vec<PdfNormalizedRect>) -> Vec<PdfNormalizedRect> {
    let mut out: Vec<PdfNormalizedRect> = Vec::with_capacity(rects.len());
    for r in rects {
        if r.right <= r.left + 1e-5 || r.bottom <= r.top + 1e-5 {
            continue;
        }
        if let Some(prev) = out.last_mut() {
            let prev_h = (prev.bottom - prev.top).max(1e-5);
            let cur_h = (r.bottom - r.top).max(1e-5);
            let v_overlap = prev.bottom.min(r.bottom) - prev.top.max(r.top);
            let h_gap = prev.left.max(r.left) - prev.right.min(r.right);
            if v_overlap >= 0.65 * prev_h.min(cur_h) && h_gap <= 0.015 {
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

fn clean_pdf_selection_text(chars: &[char]) -> String {
    let mut out = String::with_capacity(chars.len());
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        if c == '\0' || c == '\u{FFFE}' || c == '\u{FFFF}' {
            i += 1;
            continue;
        }
        if c == '\r' {
            out.push('\n');
            if chars.get(i + 1) == Some(&'\n') {
                i += 2;
                continue;
            }
        } else {
            out.push(c);
        }
        i += 1;
    }
    out
}

fn is_cjk_char(c: char) -> bool {
    matches!(
        c as u32,
        0x3040..=0x30FF
            | 0x3400..=0x4DBF
            | 0x4E00..=0x9FFF
            | 0xAC00..=0xD7AF
            | 0xF900..=0xFAFF
    )
}

fn is_latin_word_core(c: char) -> bool {
    c.is_ascii_alphanumeric() || c == '_' || (c.is_alphabetic() && !is_cjk_char(c))
}

fn is_latin_word_connector(c: char) -> bool {
    c == '\'' || c == '-' || c == '\u{2019}'
}

fn expand_initial_char_range(chars: &[Option<char>], hit_idx: usize) -> (u32, u32) {
    if hit_idx >= chars.len() {
        return (hit_idx as u32, hit_idx as u32);
    }
    let Some(hit) = chars[hit_idx] else {
        return (hit_idx as u32, (hit_idx + 1) as u32);
    };

    if is_latin_word_core(hit) {
        let min_s = hit_idx.saturating_sub(48);
        let max_e = (hit_idx + 48).min(chars.len().saturating_sub(1));
        let mut s = hit_idx;
        let mut e = hit_idx;

        while s > min_s {
            if chars[s - 1].is_some_and(is_latin_word_core) {
                s -= 1;
            } else if s >= min_s + 2
                && chars[s - 1].is_some_and(is_latin_word_connector)
                && chars[s - 2].is_some_and(is_latin_word_core)
            {
                s -= 2;
            } else {
                break;
            }
        }

        while e < max_e {
            if chars[e + 1].is_some_and(is_latin_word_core) {
                e += 1;
            } else if e + 2 <= max_e
                && chars[e + 1].is_some_and(is_latin_word_connector)
                && chars[e + 2].is_some_and(is_latin_word_core)
            {
                e += 2;
            } else {
                break;
            }
        }

        return (s as u32, (e + 1) as u32);
    }

    if is_cjk_char(hit) {
        if hit_idx + 1 < chars.len() && chars[hit_idx + 1].is_some_and(is_cjk_char) {
            return (hit_idx as u32, (hit_idx + 2) as u32);
        }
        return (hit_idx as u32, (hit_idx + 1) as u32);
    }

    (hit_idx as u32, (hit_idx + 1) as u32)
}

fn load_page_for_text<'a>(
    doc: &'a PdfDocument<'static>,
    page_index: u32,
) -> ReaderResult<(PdfPage<'a>, f32, f32)> {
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
    Ok((page, w, h))
}

fn extract_range_rects(
    text_obj: &PdfPageText<'_>,
    start: usize,
    end: usize,
    w: f32,
    h: f32,
) -> Vec<PdfNormalizedRect> {
    if start >= end {
        return Vec::new();
    }
    let seg_rects: Vec<PdfNormalizedRect> = text_obj
        .segments_subset(start, end - start)
        .iter()
        .filter_map(|seg| {
            let b = seg.bounds();
            pdf_rect_to_norm(
                b.left().value,
                b.top().value,
                b.right().value,
                b.bottom().value,
                w,
                h,
            )
        })
        .collect();
    let merged = merge_line_rects(seg_rects);
    if !merged.is_empty() {
        return merged;
    }

    let chars = text_obj.chars();
    let char_rects: Vec<PdfNormalizedRect> = (start..end)
        .filter_map(|idx| {
            let ch = chars.get(idx).ok()?;
            let b = ch.loose_bounds().or_else(|_| ch.tight_bounds()).ok()?;
            pdf_rect_to_norm(
                b.left().value,
                b.top().value,
                b.right().value,
                b.bottom().value,
                w,
                h,
            )
        })
        .collect();
    merge_line_rects(char_rects)
}

fn extract_range_selection(
    text_obj: &PdfPageText<'_>,
    start_char: u32,
    end_char: u32,
    w: f32,
    h: f32,
) -> PdfTextSelection {
    let total = usize::try_from(text_obj.len().max(0)).unwrap_or(0);
    let (raw_s, raw_e) = if start_char <= end_char {
        (start_char as usize, end_char as usize)
    } else {
        (end_char as usize, start_char as usize)
    };
    let s = raw_s.min(total);
    let e = raw_e.min(total);
    if s >= e {
        return PdfTextSelection {
            start_char: s as u32,
            end_char: e as u32,
            text: String::new(),
            rects: Vec::new(),
        };
    }

    let chars_coll = text_obj.chars();
    let collected: Vec<char> = (s..e)
        .filter_map(|idx| chars_coll.get(idx).ok().and_then(|c| c.unicode_char()))
        .collect();
    let text = clean_pdf_selection_text(&collected);
    let rects = extract_range_rects(text_obj, s, e, w, h);

    PdfTextSelection {
        start_char: s as u32,
        end_char: e as u32,
        text,
        rects,
    }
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
                    let (page, w, h) = load_page_for_text(doc, page_index)?;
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
                    let (_, w, h) = load_page_for_text(doc, page_index)?;
                    Ok((w, h))
                })();
                let _ = reply.send(res);
            }
            PdfCommand::HitTestChar {
                path,
                page_index,
                norm_x,
                norm_y,
                reply,
            } => {
                let res = (|| {
                    let doc = open_cached_doc(pdfium, &mut cache, &path)?;
                    let (page, w, h) = load_page_for_text(doc, page_index)?;
                    let text_obj = page
                        .text()
                        .map_err(|e| ReaderError::InvalidFormat(e.to_string()))?;
                    let (px, py) = norm_to_pdf_point(norm_x, norm_y, w, h);
                    let chars = text_obj.chars();
                    let hit = chars
                        .get_char_near_point(
                            PdfPoints::new(px),
                            PdfPoints::new(12.0),
                            PdfPoints::new(py),
                            PdfPoints::new(10.0),
                        )
                        .or_else(|| {
                            chars.get_char_near_point(
                                PdfPoints::new(px),
                                PdfPoints::new(32.0),
                                PdfPoints::new(py),
                                PdfPoints::new(22.0),
                            )
                        });
                    Ok(hit.map(|c| c.index() as u32))
                })();
                let _ = reply.send(res);
            }
            PdfCommand::WordRangeAt {
                path,
                page_index,
                norm_x,
                norm_y,
                reply,
            } => {
                let res = (|| {
                    let doc = open_cached_doc(pdfium, &mut cache, &path)?;
                    let (page, w, h) = load_page_for_text(doc, page_index)?;
                    let text_obj = page
                        .text()
                        .map_err(|e| ReaderError::InvalidFormat(e.to_string()))?;
                    let (px, py) = norm_to_pdf_point(norm_x, norm_y, w, h);
                    let chars = text_obj.chars();
                    let hit = chars
                        .get_char_near_point(
                            PdfPoints::new(px),
                            PdfPoints::new(10.0),
                            PdfPoints::new(py),
                            PdfPoints::new(10.0),
                        )
                        .or_else(|| {
                            chars.get_char_near_point(
                                PdfPoints::new(px),
                                PdfPoints::new(16.0),
                                PdfPoints::new(py),
                                PdfPoints::new(14.0),
                            )
                        });
                    let Some(hit_char) = hit else {
                        return Ok(None);
                    };
                    let hit_idx = hit_char.index();
                    let total = usize::try_from(text_obj.len().max(0)).unwrap_or(0);
                    if hit_idx >= total {
                        return Ok(None);
                    }
                    let win_start = hit_idx.saturating_sub(64);
                    let win_end = (hit_idx + 65).min(total);
                    let window: Vec<Option<char>> = (win_start..win_end)
                        .map(|i| chars.get(i).ok().and_then(|c| c.unicode_char()))
                        .collect();
                    let (rel_s, rel_e) = expand_initial_char_range(&window, hit_idx - win_start);
                    let s = (win_start + rel_s as usize) as u32;
                    let e = (win_start + rel_e as usize) as u32;
                    let sel = extract_range_selection(&text_obj, s, e, w, h);
                    if sel.rects.is_empty() {
                        Ok(None)
                    } else {
                        Ok(Some(sel))
                    }
                })();
                let _ = reply.send(res);
            }
            PdfCommand::SelectionInfo {
                path,
                page_index,
                start_char,
                end_char,
                reply,
            } => {
                let res = (|| {
                    let doc = open_cached_doc(pdfium, &mut cache, &path)?;
                    let (page, w, h) = load_page_for_text(doc, page_index)?;
                    let text_obj = page
                        .text()
                        .map_err(|e| ReaderError::InvalidFormat(e.to_string()))?;
                    Ok(extract_range_selection(
                        &text_obj, start_char, end_char, w, h,
                    ))
                })();
                let _ = reply.send(res);
            }
            PdfCommand::HighlightRects {
                path,
                page_index,
                ranges,
                reply,
            } => {
                let res = (|| {
                    if ranges.is_empty() {
                        return Ok(Vec::new());
                    }
                    let doc = open_cached_doc(pdfium, &mut cache, &path)?;
                    let (page, w, h) = load_page_for_text(doc, page_index)?;
                    let text_obj = page
                        .text()
                        .map_err(|e| ReaderError::InvalidFormat(e.to_string()))?;
                    let total = usize::try_from(text_obj.len().max(0)).unwrap_or(0);
                    let out = ranges
                        .into_iter()
                        .map(|(start_char, end_char)| {
                            let (raw_s, raw_e) = if start_char <= end_char {
                                (start_char as usize, end_char as usize)
                            } else {
                                (end_char as usize, start_char as usize)
                            };
                            let s = raw_s.min(total);
                            let e = raw_e.min(total);
                            let rects = extract_range_rects(&text_obj, s, e, w, h);
                            PdfHighlightRangeRects {
                                start_char: s as u32,
                                end_char: e as u32,
                                rects,
                            }
                        })
                        .collect();
                    Ok(out)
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

pub fn pdf_hit_test_char(
    path: &Path,
    page_index: u32,
    norm_x: f32,
    norm_y: f32,
) -> ReaderResult<Option<u32>> {
    let p = path.to_path_buf();
    call_worker(|reply| PdfCommand::HitTestChar {
        path: p,
        page_index,
        norm_x,
        norm_y,
        reply,
    })
}

pub fn pdf_word_range_at(
    path: &Path,
    page_index: u32,
    norm_x: f32,
    norm_y: f32,
) -> ReaderResult<Option<PdfTextSelection>> {
    let p = path.to_path_buf();
    call_worker(|reply| PdfCommand::WordRangeAt {
        path: p,
        page_index,
        norm_x,
        norm_y,
        reply,
    })
}

pub fn pdf_selection_info(
    path: &Path,
    page_index: u32,
    start_char: u32,
    end_char: u32,
) -> ReaderResult<PdfTextSelection> {
    let p = path.to_path_buf();
    call_worker(|reply| PdfCommand::SelectionInfo {
        path: p,
        page_index,
        start_char,
        end_char,
        reply,
    })
}

pub fn pdf_highlight_rects(
    path: &Path,
    page_index: u32,
    ranges: Vec<(u32, u32)>,
) -> ReaderResult<Vec<PdfHighlightRangeRects>> {
    if ranges.is_empty() {
        return Ok(Vec::new());
    }
    let p = path.to_path_buf();
    call_worker(|reply| PdfCommand::HighlightRects {
        path: p,
        page_index,
        ranges,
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

    #[test]
    fn norm_and_rect_conversions_roundtrip_and_reject_degenerate_rects() {
        let (px, py) = norm_to_pdf_point(0.25, 0.2, 600.0, 800.0);
        assert!((px - 150.0).abs() < 1e-4);
        assert!((py - 640.0).abs() < 1e-4);

        let rect = pdf_rect_to_norm(150.0, 640.0, 300.0, 600.0, 600.0, 800.0).unwrap();
        assert!((rect.left - 0.25).abs() < 1e-4);
        assert!((rect.top - 0.20).abs() < 1e-4);
        assert!((rect.right - 0.50).abs() < 1e-4);
        assert!((rect.bottom - 0.25).abs() < 1e-4);

        assert!(pdf_rect_to_norm(100.0, 500.0, 100.0, 480.0, 600.0, 800.0).is_none());
    }

    #[test]
    fn merge_line_rects_combines_same_line_and_splits_different_lines() {
        let input = vec![
            PdfNormalizedRect {
                left: 0.10,
                top: 0.20,
                right: 0.25,
                bottom: 0.23,
            },
            PdfNormalizedRect {
                left: 0.26,
                top: 0.201,
                right: 0.45,
                bottom: 0.231,
            },
            PdfNormalizedRect {
                left: 0.10,
                top: 0.26,
                right: 0.40,
                bottom: 0.29,
            },
        ];
        let merged = merge_line_rects(input);
        assert_eq!(merged.len(), 2);
        assert!((merged[0].left - 0.10).abs() < 1e-5);
        assert!((merged[0].right - 0.45).abs() < 1e-5);
        assert!((merged[1].top - 0.26).abs() < 1e-5);
    }

    #[test]
    fn clean_text_and_expand_initial_char_range_handle_latin_and_cjk() {
        assert_eq!(
            clean_pdf_selection_text(&['a', '\0', '\r', '\n', 'b', '\u{FFFE}', '\r', 'c']),
            "a\nb\nc"
        );

        let latin: Vec<Option<char>> = "Hello don't-stop.".chars().map(Some).collect();
        assert_eq!(expand_initial_char_range(&latin, 1), (0, 5)); // "Hello"
        assert_eq!(expand_initial_char_range(&latin, 7), (6, 16)); // "don't-stop"
        assert_eq!(expand_initial_char_range(&latin, 16), (16, 17)); // "."

        let cjk: Vec<Option<char>> = "自私的基因".chars().map(Some).collect();
        assert_eq!(expand_initial_char_range(&cjk, 0), (0, 2));
        assert_eq!(expand_initial_char_range(&cjk, 4), (4, 5));
    }
}
