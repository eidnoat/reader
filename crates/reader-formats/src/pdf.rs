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
use std::time::Duration;

const MAX_CACHED_DOCS: usize = 2;
const MAX_CACHED_TEXT_PAGES: usize = 4;
const IDLE_EVICT_TIMEOUT: Duration = Duration::from_secs(45);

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
    DragSelection {
        path: PathBuf,
        page_index: u32,
        anchor_start: u32,
        anchor_end: u32,
        norm_x: f32,
        norm_y: f32,
        reply: mpsc::SyncSender<ReaderResult<Option<PdfTextSelection>>>,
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
            .or_else(|| {
                bm.action().and_then(|action| {
                    action
                        .as_local_destination_action()
                        .and_then(|local| local.destination().ok())
                        .and_then(|d| d.page_index().ok())
                })
            })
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
        .set_maximum_height(6144)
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

#[derive(Debug, Clone, Copy)]
struct PdfPageTransform {
    ox: f32,
    oy: f32,
    ux: f32,
    uy: f32,
    vx: f32,
    vy: f32,
    det: f32,
}

impl PdfPageTransform {
    fn from_three_points(p00: (f32, f32), p10: (f32, f32), p01: (f32, f32)) -> Option<Self> {
        let ux = p10.0 - p00.0;
        let uy = p10.1 - p00.1;
        let vx = p01.0 - p00.0;
        let vy = p01.1 - p00.1;
        let det = ux * vy - uy * vx;
        if !det.is_finite() || det.abs() <= 1e-3 {
            return None;
        }
        Some(Self {
            ox: p00.0,
            oy: p00.1,
            ux,
            uy,
            vx,
            vy,
            det,
        })
    }

    fn from_box_and_rotation(
        left: f32,
        bottom: f32,
        right: f32,
        top: f32,
        rotation_degrees: f32,
    ) -> Option<Self> {
        let rot = ((rotation_degrees.round() as i32) % 360 + 360) % 360;
        let (p00, p10, p01) = match rot {
            90 => ((left, bottom), (left, top), (right, bottom)),
            180 => ((right, bottom), (left, bottom), (right, top)),
            270 => ((right, top), (right, bottom), (left, top)),
            _ => ((left, top), (right, top), (left, bottom)),
        };
        Self::from_three_points(p00, p10, p01)
    }

    fn from_page(page: &PdfPage<'_>) -> Self {
        const V: Pixels = 10_000;
        let cfg = PdfRenderConfig::new().set_fixed_size(V, V);
        if let (Ok((x00, y00)), Ok((x10, y10)), Ok((x01, y01))) = (
            page.pixels_to_points(0, 0, &cfg),
            page.pixels_to_points(V, 0, &cfg),
            page.pixels_to_points(0, V, &cfg),
        ) {
            if let Some(t) = Self::from_three_points(
                (x00.value, y00.value),
                (x10.value, y10.value),
                (x01.value, y01.value),
            ) {
                return t;
            }
        }

        let rot = page.rotation().map(|r| r.as_degrees()).unwrap_or(0.0);
        if let Ok(boundary) = page
            .boundaries()
            .crop()
            .or_else(|_| page.boundaries().media())
        {
            let b = boundary.bounds;
            if let Some(t) = Self::from_box_and_rotation(
                b.left().value,
                b.bottom().value,
                b.right().value,
                b.top().value,
                rot,
            ) {
                return t;
            }
        }

        let w = page.width().value.max(1.0);
        let h = page.height().value.max(1.0);
        Self::from_box_and_rotation(0.0, 0.0, w, h, 0.0).expect("non-zero page size")
    }

    fn pdf_point_to_norm(&self, px: f32, py: f32) -> (f32, f32) {
        let dx = px - self.ox;
        let dy = py - self.oy;
        let nx = (dx * self.vy - dy * self.vx) / self.det;
        let ny = (-dx * self.uy + dy * self.ux) / self.det;
        (nx, ny)
    }

    fn pdf_rect_to_norm(
        &self,
        left: f32,
        top: f32,
        right: f32,
        bottom: f32,
    ) -> Option<PdfNormalizedRect> {
        let corners = [
            self.pdf_point_to_norm(left, bottom),
            self.pdf_point_to_norm(left, top),
            self.pdf_point_to_norm(right, bottom),
            self.pdf_point_to_norm(right, top),
        ];
        let mut min_x = f32::INFINITY;
        let mut max_x = f32::NEG_INFINITY;
        let mut min_y = f32::INFINITY;
        let mut max_y = f32::NEG_INFINITY;
        for (x, y) in corners {
            if !x.is_finite() || !y.is_finite() {
                return None;
            }
            min_x = min_x.min(x);
            max_x = max_x.max(x);
            min_y = min_y.min(y);
            max_y = max_y.max(y);
        }
        let l = min_x.clamp(0.0, 1.0);
        let r = max_x.clamp(0.0, 1.0);
        let t = min_y.clamp(0.0, 1.0);
        let b = max_y.clamp(0.0, 1.0);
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
}

#[cfg(test)]
impl PdfPageTransform {
    fn norm_to_pdf_point(&self, norm_x: f32, norm_y: f32) -> (f32, f32) {
        let nx = norm_x.clamp(0.0, 1.0);
        let ny = norm_y.clamp(0.0, 1.0);
        (
            self.ox + nx * self.ux + ny * self.vx,
            self.oy + nx * self.uy + ny * self.vy,
        )
    }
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
            let min_h = prev_h.min(cur_h);
            let max_h = prev_h.max(cur_h);
            let v_overlap = prev.bottom.min(r.bottom) - prev.top.max(r.top);
            let h_gap = prev.left.max(r.left) - prev.right.min(r.right);
            let max_gap = (max_h * 1.8).clamp(0.015, 0.055);
            if v_overlap >= 0.50 * min_h && max_h <= min_h * 2.5 && h_gap <= max_gap {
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

#[derive(Debug, Clone)]
struct CachedPdfChar {
    ch: Option<char>,
    rect: Option<PdfNormalizedRect>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum HitTestMode {
    Strict,
    Word,
    Drag,
}

fn is_skippable_hit_char(c: char, mode: HitTestMode) -> bool {
    if matches!(c, '\0' | '\r' | '\n' | '\u{FFFE}' | '\u{FFFF}') {
        return true;
    }
    mode == HitTestMode::Word && c.is_whitespace()
}

fn resolve_drag_selection_range(anchor_start: u32, anchor_end: u32, hit_char: u32) -> (u32, u32) {
    let a_start = anchor_start.min(anchor_end);
    let a_end = anchor_start.max(anchor_end);
    if hit_char < a_start {
        (hit_char, a_end.max(hit_char.saturating_add(1)))
    } else if hit_char >= a_end {
        (a_start, hit_char.saturating_add(1))
    } else {
        (a_start, a_end)
    }
}

struct CachedPageText {
    key: (PathBuf, u64, u32),
    chars: Vec<CachedPdfChar>,
}

impl CachedPageText {
    fn hit_test_norm(&self, norm_x: f32, norm_y: f32, mode: HitTestMode) -> Option<usize> {
        let nx = norm_x.clamp(0.0, 1.0);
        let ny = norm_y.clamp(0.0, 1.0);

        let mut best_direct: Option<(usize, f32)> = None;
        let mut best_same_line: Option<(usize, f32)> = None;
        let mut best_near: Option<(usize, f32)> = None;

        for (idx, item) in self.chars.iter().enumerate() {
            if let Some(c) = item.ch {
                if is_skippable_hit_char(c, mode) {
                    continue;
                }
            }
            let Some(r) = item.rect.as_ref() else {
                continue;
            };

            let dx = if nx < r.left {
                r.left - nx
            } else if nx > r.right {
                nx - r.right
            } else {
                0.0
            };
            let dy = if ny < r.top {
                r.top - ny
            } else if ny > r.bottom {
                ny - r.bottom
            } else {
                0.0
            };

            if dx == 0.0 && dy == 0.0 {
                let cx = (r.left + r.right) * 0.5;
                let cy = (r.top + r.bottom) * 0.5;
                let dist2 = (nx - cx) * (nx - cx) + (ny - cy) * (ny - cy);
                if best_direct.is_none_or(|(_, best)| dist2 < best) {
                    best_direct = Some((idx, dist2));
                }
                continue;
            }

            if mode == HitTestMode::Drag && dy <= 0.004 && dx <= 0.12 {
                let score = dx + dy * 4.0;
                if best_same_line.is_none_or(|(_, best)| score < best) {
                    best_same_line = Some((idx, score));
                }
            }

            let near_score = match mode {
                HitTestMode::Strict if dx <= 0.008 && dy <= 0.004 => Some(dy * 3.0 + dx),
                HitTestMode::Word if dx <= 0.018 && dy <= 0.014 => Some(dy * 2.5 + dx),
                HitTestMode::Drag if dx <= 0.055 && dy <= 0.035 => Some(dy * 3.0 + dx),
                _ => None,
            };
            if let Some(score) = near_score {
                if best_near.is_none_or(|(_, best)| score < best) {
                    best_near = Some((idx, score));
                }
            }
        }

        best_direct
            .or(best_same_line)
            .or(best_near)
            .map(|(idx, _)| idx)
    }

    fn selection_rects(&self, start: usize, end: usize) -> Vec<PdfNormalizedRect> {
        let s = start.min(self.chars.len());
        let e = end.min(self.chars.len());
        if s >= e {
            return Vec::new();
        }
        let rects: Vec<PdfNormalizedRect> = self.chars[s..e]
            .iter()
            .filter_map(|c| c.rect.clone())
            .collect();
        merge_line_rects(rects)
    }

    fn selection_info(&self, start_char: u32, end_char: u32) -> PdfTextSelection {
        let total = self.chars.len();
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
        let collected: Vec<char> = self.chars[s..e].iter().filter_map(|c| c.ch).collect();
        let text = clean_pdf_selection_text(&collected);
        let rects = self.selection_rects(s, e);
        PdfTextSelection {
            start_char: s as u32,
            end_char: e as u32,
            text,
            rects,
        }
    }

    fn word_range_at(&self, norm_x: f32, norm_y: f32) -> Option<PdfTextSelection> {
        let hit_idx = self.hit_test_norm(norm_x, norm_y, HitTestMode::Word)?;
        let total = self.chars.len();
        if hit_idx >= total {
            return None;
        }
        let win_start = hit_idx.saturating_sub(64);
        let win_end = (hit_idx + 65).min(total);
        let window: Vec<Option<char>> = self.chars[win_start..win_end]
            .iter()
            .map(|c| c.ch)
            .collect();
        let (rel_s, rel_e) = expand_initial_char_range(&window, hit_idx - win_start);
        let s = (win_start + rel_s as usize) as u32;
        let e = (win_start + rel_e as usize) as u32;
        let sel = self.selection_info(s, e);
        if sel.rects.is_empty() {
            None
        } else {
            Some(sel)
        }
    }

    fn drag_selection(
        &self,
        anchor_start: u32,
        anchor_end: u32,
        norm_x: f32,
        norm_y: f32,
    ) -> Option<PdfTextSelection> {
        let hit = self.hit_test_norm(norm_x, norm_y, HitTestMode::Drag)? as u32;
        let (s, e) = resolve_drag_selection_range(anchor_start, anchor_end, hit);
        let sel = self.selection_info(s, e);
        if sel.rects.is_empty() {
            None
        } else {
            Some(sel)
        }
    }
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

fn get_or_load_cached_page_text<'a>(
    pdfium: &'static Pdfium,
    doc_cache: &mut VecDeque<CachedDoc>,
    text_cache: &'a mut VecDeque<CachedPageText>,
    path: &Path,
    page_index: u32,
) -> ReaderResult<&'a CachedPageText> {
    let file_len = std::fs::metadata(path)?.len();
    let key = (path.to_path_buf(), file_len, page_index);
    if let Some(pos) = text_cache.iter().position(|c| c.key == key) {
        if let Some(hit) = text_cache.remove(pos) {
            text_cache.push_back(hit);
        }
        return Ok(text_cache.back().expect("just pushed"));
    }

    let doc = open_cached_doc(pdfium, doc_cache, path)?;
    let (page, _, _) = load_page_for_text(doc, page_index)?;
    let transform = PdfPageTransform::from_page(&page);
    let text_obj = page
        .text()
        .map_err(|e| ReaderError::InvalidFormat(e.to_string()))?;
    let total = usize::try_from(text_obj.len().max(0)).unwrap_or(0);
    let chars_coll = text_obj.chars();
    let mut chars = Vec::with_capacity(total);
    for idx in 0..total {
        let Ok(tc) = chars_coll.get(idx) else {
            chars.push(CachedPdfChar {
                ch: None,
                rect: None,
            });
            continue;
        };
        let ch = tc.unicode_char();
        let rect = tc
            .loose_bounds()
            .or_else(|_| tc.tight_bounds())
            .ok()
            .and_then(|b| {
                transform.pdf_rect_to_norm(
                    b.left().value,
                    b.top().value,
                    b.right().value,
                    b.bottom().value,
                )
            });
        chars.push(CachedPdfChar { ch, rect });
    }

    if text_cache.len() >= MAX_CACHED_TEXT_PAGES {
        text_cache.pop_front();
    }
    text_cache.push_back(CachedPageText { key, chars });
    Ok(text_cache.back().expect("just pushed"))
}

enum NextPdfEvent {
    Command(PdfCommand),
    IdleTimeout,
    Disconnected,
}

fn next_pdf_command(queue: &(Mutex<PdfQueues>, Condvar), has_cached_state: bool) -> NextPdfEvent {
    let (lock, cv) = queue;
    let Ok(mut guard) = lock.lock() else {
        return NextPdfEvent::Disconnected;
    };
    loop {
        if let Some(cmd) = guard.high.pop_front() {
            return NextPdfEvent::Command(cmd);
        }
        if let Some(cmd) = guard.low.pop_front() {
            return NextPdfEvent::Command(cmd);
        }
        if has_cached_state {
            let Ok((next_guard, wait_res)) = cv.wait_timeout(guard, IDLE_EVICT_TIMEOUT) else {
                return NextPdfEvent::Disconnected;
            };
            guard = next_guard;
            if wait_res.timed_out() && guard.high.is_empty() && guard.low.is_empty() {
                return NextPdfEvent::IdleTimeout;
            }
        } else {
            let Ok(next_guard) = cv.wait(guard) else {
                return NextPdfEvent::Disconnected;
            };
            guard = next_guard;
        }
    }
}

fn run_worker_loop(pdfium: &'static Pdfium, queue: std::sync::Arc<(Mutex<PdfQueues>, Condvar)>) {
    let mut cache: VecDeque<CachedDoc> = VecDeque::with_capacity(MAX_CACHED_DOCS);
    let mut text_cache: VecDeque<CachedPageText> = VecDeque::with_capacity(MAX_CACHED_TEXT_PAGES);

    loop {
        let has_cached_state = !cache.is_empty() || !text_cache.is_empty();
        let cmd = match next_pdf_command(&queue, has_cached_state) {
            NextPdfEvent::Command(cmd) => cmd,
            NextPdfEvent::IdleTimeout => {
                // Evict cached PDFium documents and page-text caches when idle (e.g. reader closed
                // or switched back to EPUB) so PDFium native pages do not linger in RAM.
                text_cache.clear();
                cache.clear();
                continue;
            }
            NextPdfEvent::Disconnected => break,
        };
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
                    let (page, _, _) = load_page_for_text(doc, page_index)?;
                    let transform = PdfPageTransform::from_page(&page);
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
                                let rect = transform.pdf_rect_to_norm(
                                    b.left().value,
                                    b.top().value,
                                    b.right().value,
                                    b.bottom().value,
                                )?;
                                Some(PdfTextSegment {
                                    text: s,
                                    left: rect.left,
                                    top: rect.top,
                                    right: rect.right,
                                    bottom: rect.bottom,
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
                    let cached = get_or_load_cached_page_text(
                        pdfium,
                        &mut cache,
                        &mut text_cache,
                        &path,
                        page_index,
                    )?;
                    Ok(cached
                        .hit_test_norm(norm_x, norm_y, HitTestMode::Strict)
                        .map(|idx| idx as u32))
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
                    let cached = get_or_load_cached_page_text(
                        pdfium,
                        &mut cache,
                        &mut text_cache,
                        &path,
                        page_index,
                    )?;
                    Ok(cached.word_range_at(norm_x, norm_y))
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
                    let cached = get_or_load_cached_page_text(
                        pdfium,
                        &mut cache,
                        &mut text_cache,
                        &path,
                        page_index,
                    )?;
                    Ok(cached.selection_info(start_char, end_char))
                })();
                let _ = reply.send(res);
            }
            PdfCommand::DragSelection {
                path,
                page_index,
                anchor_start,
                anchor_end,
                norm_x,
                norm_y,
                reply,
            } => {
                let res = (|| {
                    let cached = get_or_load_cached_page_text(
                        pdfium,
                        &mut cache,
                        &mut text_cache,
                        &path,
                        page_index,
                    )?;
                    Ok(cached.drag_selection(anchor_start, anchor_end, norm_x, norm_y))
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
                    let cached = get_or_load_cached_page_text(
                        pdfium,
                        &mut cache,
                        &mut text_cache,
                        &path,
                        page_index,
                    )?;
                    let total = cached.chars.len();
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
                            let rects = cached.selection_rects(s, e);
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

pub fn pdf_drag_selection(
    path: &Path,
    page_index: u32,
    anchor_start: u32,
    anchor_end: u32,
    norm_x: f32,
    norm_y: f32,
) -> ReaderResult<Option<PdfTextSelection>> {
    let p = path.to_path_buf();
    call_worker(|reply| PdfCommand::DragSelection {
        path: p,
        page_index,
        anchor_start,
        anchor_end,
        norm_x,
        norm_y,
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
        let tf = PdfPageTransform::from_box_and_rotation(0.0, 0.0, 600.0, 800.0, 0.0).unwrap();
        let (px, py) = tf.norm_to_pdf_point(0.25, 0.2);
        assert!((px - 150.0).abs() < 1e-4);
        assert!((py - 640.0).abs() < 1e-4);

        let rect = tf.pdf_rect_to_norm(150.0, 640.0, 300.0, 600.0).unwrap();
        assert!((rect.left - 0.25).abs() < 1e-4);
        assert!((rect.top - 0.20).abs() < 1e-4);
        assert!((rect.right - 0.50).abs() < 1e-4);
        assert!((rect.bottom - 0.25).abs() < 1e-4);

        assert!(tf.pdf_rect_to_norm(100.0, 500.0, 100.0, 480.0).is_none());
    }

    #[test]
    fn page_transform_handles_crop_box_origin_and_rotations() {
        // Cropped LaTeX/scan page with non-zero CropBox origin (50, 60)..(562, 732)
        let cropped =
            PdfPageTransform::from_box_and_rotation(50.0, 60.0, 562.0, 732.0, 0.0).unwrap();
        let (cx, cy) = cropped.norm_to_pdf_point(0.5, 0.25);
        assert!((cx - 306.0).abs() < 1e-4);
        assert!((cy - 564.0).abs() < 1e-4);
        let (rx, ry) = cropped.pdf_point_to_norm(cx, cy);
        assert!((rx - 0.5).abs() < 1e-4);
        assert!((ry - 0.25).abs() < 1e-4);

        // 90, 180, 270 degree page rotations preserve exact point & rect round-trip.
        for rot in [90.0_f32, 180.0, 270.0] {
            let tf =
                PdfPageTransform::from_box_and_rotation(50.0, 60.0, 450.0, 660.0, rot).unwrap();
            let (px, py) = tf.norm_to_pdf_point(0.2, 0.35);
            let (nx, ny) = tf.pdf_point_to_norm(px, py);
            assert!((nx - 0.2).abs() < 1e-4, "rot={rot} nx={nx}");
            assert!((ny - 0.35).abs() < 1e-4, "rot={rot} ny={ny}");

            let r = tf.pdf_rect_to_norm(130.0, 300.0, 210.0, 240.0).unwrap();
            assert!(r.right > r.left && r.bottom > r.top);
        }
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

        // Justified spaces inside the same column merge, but wide two-column gutters do not.
        let two_col = vec![
            PdfNormalizedRect {
                left: 0.10,
                top: 0.40,
                right: 0.28,
                bottom: 0.425,
            },
            PdfNormalizedRect {
                left: 0.31,
                top: 0.40,
                right: 0.44,
                bottom: 0.425,
            },
            PdfNormalizedRect {
                left: 0.52,
                top: 0.40,
                right: 0.85,
                bottom: 0.425,
            },
        ];
        let merged_cols = merge_line_rects(two_col);
        assert_eq!(merged_cols.len(), 2);
        assert!((merged_cols[0].right - 0.44).abs() < 1e-5);
        assert!((merged_cols[1].left - 0.52).abs() < 1e-5);
    }

    #[test]
    fn resolve_drag_selection_range_handles_word_and_handles() {
        // Extending initial word [10, 15) forward & backward
        assert_eq!(resolve_drag_selection_range(10, 15, 22), (10, 23));
        assert_eq!(resolve_drag_selection_range(10, 15, 4), (4, 15));
        assert_eq!(resolve_drag_selection_range(10, 15, 12), (10, 15));

        // Handle drag anchored at a single boundary char (20, 20)
        assert_eq!(resolve_drag_selection_range(20, 20, 14), (14, 20));
        assert_eq!(resolve_drag_selection_range(20, 20, 25), (20, 26));
        assert_eq!(resolve_drag_selection_range(20, 20, 20), (20, 21));
    }

    #[test]
    fn cached_page_text_hit_test_modes_and_drag_selection() {
        fn make_char(ch: char, left: f32, top: f32, right: f32, bottom: f32) -> CachedPdfChar {
            CachedPdfChar {
                ch: Some(ch),
                rect: Some(PdfNormalizedRect {
                    left,
                    top,
                    right,
                    bottom,
                }),
            }
        }

        let chars = vec![
            make_char('H', 0.10, 0.10, 0.12, 0.13),
            make_char('i', 0.12, 0.10, 0.13, 0.13),
            make_char(' ', 0.13, 0.10, 0.15, 0.13),
            make_char('w', 0.15, 0.10, 0.17, 0.13),
            make_char('o', 0.17, 0.10, 0.19, 0.13),
            make_char('\n', 0.19, 0.10, 0.195, 0.13),
            make_char('N', 0.10, 0.145, 0.12, 0.175),
            make_char('e', 0.12, 0.145, 0.14, 0.175),
        ];
        let cached = CachedPageText {
            key: (PathBuf::from("dummy.pdf"), 1, 0),
            chars,
        };

        // Strict rejects empty far margin, accepts direct hit
        assert_eq!(cached.hit_test_norm(0.85, 0.85, HitTestMode::Strict), None);
        assert_eq!(
            cached.hit_test_norm(0.11, 0.115, HitTestMode::Strict),
            Some(0)
        );

        // Word skips whitespace center (0.14) and hits adjacent non-space char
        let word_hit = cached
            .hit_test_norm(0.14, 0.115, HitTestMode::Word)
            .unwrap();
        assert!(
            word_hit == 1 || word_hit == 3,
            "unexpected word_hit={word_hit}"
        );

        // Drag past end of line 1 (x=0.25, y=0.115) snaps to 'o' (4) on same line, not line 2
        assert_eq!(
            cached.hit_test_norm(0.25, 0.115, HitTestMode::Drag),
            Some(4)
        );

        let word = cached.word_range_at(0.11, 0.115).unwrap();
        assert_eq!(word.start_char, 0);
        assert_eq!(word.end_char, 2);
        assert_eq!(word.text, "Hi");

        let dragged = cached
            .drag_selection(word.start_char, word.end_char, 0.18, 0.115)
            .unwrap();
        assert_eq!(dragged.start_char, 0);
        assert_eq!(dragged.end_char, 5);
        assert_eq!(dragged.text, "Hi wo");
        assert_eq!(dragged.rects.len(), 1);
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
