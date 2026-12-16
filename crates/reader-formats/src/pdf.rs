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
    ParagraphRangeAt {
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
    /// Matches a form->lemma index against this page's reconstructed character
    /// stream (the same one `selection_rects` indexes) and returns rects.
    MatchWords {
        path: PathBuf,
        page_index: u32,
        forms: Vec<(String, String)>,
        reply: mpsc::SyncSender<ReaderResult<Vec<PdfWordMatch>>>,
    },
    /// Returns the page's plain character stream so sentences can be sliced
    /// with the same offsets the selection uses.
    PageChars {
        path: PathBuf,
        page_index: u32,
        reply: mpsc::SyncSender<ReaderResult<String>>,
    },
}

/// One vocabulary hit found on a PDF page.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PdfWordMatch {
    pub start_char: u32,
    pub end_char: u32,
    pub lemma: String,
    pub rects: Vec<PdfNormalizedRect>,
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

#[derive(Debug, Clone, Copy)]
struct CachedPdfLine {
    left: f32,
    top: f32,
    right: f32,
    bottom: f32,
    col_left: f32,
    col_right: f32,
    start_idx: usize,
    end_idx: usize,
}

#[derive(Debug, Clone)]
struct PositionedPdfChar {
    raw_idx: usize,
    ch: Option<char>,
    rect: PdfNormalizedRect,
}

#[derive(Debug, Clone)]
struct PdfClusterSegment {
    left: f32,
    top: f32,
    right: f32,
    bottom: f32,
    sum_top: f32,
    sum_bottom: f32,
    weight_sum: f32,
    chars: Vec<PositionedPdfChar>,
}

impl PdfClusterSegment {
    fn new(ch: PositionedPdfChar) -> Self {
        let r = ch.rect.clone();
        let h = (r.bottom - r.top).max(1e-5);
        Self {
            left: r.left,
            top: r.top,
            right: r.right,
            bottom: r.bottom,
            sum_top: r.top * h,
            sum_bottom: r.bottom * h,
            weight_sum: h,
            chars: vec![ch],
        }
    }

    fn ref_top(&self) -> f32 {
        self.sum_top / self.weight_sum.max(1e-5)
    }

    fn ref_bottom(&self) -> f32 {
        self.sum_bottom / self.weight_sum.max(1e-5)
    }

    fn ref_cy(&self) -> f32 {
        (self.ref_top() + self.ref_bottom()) * 0.5
    }

    fn push(&mut self, ch: PositionedPdfChar) {
        let r = ch.rect.clone();
        let h = (r.bottom - r.top).max(1e-5);
        self.left = self.left.min(r.left);
        self.top = self.top.min(r.top);
        self.right = self.right.max(r.right);
        self.bottom = self.bottom.max(r.bottom);
        self.sum_top += r.top * h;
        self.sum_bottom += r.bottom * h;
        self.weight_sum += h;
        self.chars.push(ch);
    }
}

struct PdfVisualRow {
    left: f32,
    top: f32,
    right: f32,
    bottom: f32,
    sum_top: f32,
    sum_bottom: f32,
    weight_sum: f32,
    segs: Vec<PdfClusterSegment>,
}

impl PdfVisualRow {
    fn new(seg: PdfClusterSegment) -> Self {
        let w = seg.weight_sum.max(1e-5);
        let rt = seg.ref_top();
        let rb = seg.ref_bottom();
        Self {
            left: seg.left,
            top: seg.top,
            right: seg.right,
            bottom: seg.bottom,
            sum_top: rt * w,
            sum_bottom: rb * w,
            weight_sum: w,
            segs: vec![seg],
        }
    }

    fn ref_top(&self) -> f32 {
        self.sum_top / self.weight_sum.max(1e-5)
    }

    fn ref_bottom(&self) -> f32 {
        self.sum_bottom / self.weight_sum.max(1e-5)
    }

    fn ref_cy(&self) -> f32 {
        (self.ref_top() + self.ref_bottom()) * 0.5
    }

    fn push(&mut self, seg: PdfClusterSegment) {
        let w = seg.weight_sum.max(1e-5);
        let rt = seg.ref_top();
        let rb = seg.ref_bottom();
        self.left = self.left.min(seg.left);
        self.top = self.top.min(seg.top);
        self.right = self.right.max(seg.right);
        self.bottom = self.bottom.max(seg.bottom);
        self.sum_top += rt * w;
        self.sum_bottom += rb * w;
        self.weight_sum += w;
        self.segs.push(seg);
    }
}

fn is_control_or_newline_char(c: char) -> bool {
    matches!(c, '\0' | '\r' | '\n' | '\u{FFFE}' | '\u{FFFF}')
}

fn is_vertical_writing_stream(raw_chars: &[CachedPdfChar]) -> bool {
    let mut horizontal_steps = 0usize;
    let mut vertical_steps = 0usize;
    let mut prev_center: Option<(f32, f32)> = None;

    for item in raw_chars {
        if item.ch.is_some_and(is_control_or_newline_char) {
            continue;
        }
        let Some(r) = item.rect.as_ref() else {
            continue;
        };
        let cx = (r.left + r.right) * 0.5;
        let cy = (r.top + r.bottom) * 0.5;
        if let Some((px, py)) = prev_center {
            let dx = cx - px;
            let dy = cy - py;
            if dx > 0.0 && dx.abs() > dy.abs() * 1.5 {
                horizontal_steps += 1;
            } else if dy > 0.0 && dy.abs() > dx.abs() * 1.5 {
                vertical_steps += 1;
            }
        }
        prev_center = Some((cx, cy));
    }

    vertical_steps >= 10 && vertical_steps > horizontal_steps * 2
}

fn build_visual_rows(mut segs: Vec<PdfClusterSegment>) -> Vec<PdfVisualRow> {
    segs.sort_by(|a, b| {
        a.ref_cy()
            .total_cmp(&b.ref_cy())
            .then_with(|| a.left.total_cmp(&b.left))
    });

    let mut rows: Vec<PdfVisualRow> = Vec::new();
    for seg in segs {
        let s_top = seg.ref_top();
        let s_bot = seg.ref_bottom();
        let s_h = (s_bot - s_top).max(1e-5);
        let s_cy = (s_top + s_bot) * 0.5;

        let mut best_row: Option<(usize, f32)> = None;
        for (idx, row) in rows.iter().enumerate().rev() {
            let r_top = row.ref_top();
            let r_bot = row.ref_bottom();
            let r_h = (r_bot - r_top).max(1e-5);
            let min_h = s_h.min(r_h);
            let max_h = s_h.max(r_h);
            let cy_diff = (s_cy - (r_top + r_bot) * 0.5).abs();
            if cy_diff > 0.55 * max_h {
                continue;
            }
            let v_overlap = r_bot.min(s_bot) - r_top.max(s_top);
            if v_overlap >= 0.35 * min_h && best_row.is_none_or(|(_, best)| cy_diff < best) {
                best_row = Some((idx, cy_diff));
            }
        }

        if let Some((idx, _)) = best_row {
            rows[idx].push(seg);
        } else {
            rows.push(PdfVisualRow::new(seg));
        }
    }

    rows.sort_by(|a, b| {
        a.ref_cy()
            .total_cmp(&b.ref_cy())
            .then_with(|| a.left.total_cmp(&b.left))
    });
    for row in &mut rows {
        row.segs.sort_by(|a, b| a.left.total_cmp(&b.left));
    }
    rows
}

fn find_column_gutter(rows: &[PdfVisualRow], col_left: f32, col_right: f32) -> Option<(f32, f32)> {
    let col_w = col_right - col_left;
    if col_w <= 0.10 || rows.len() < 4 {
        return None;
    }

    let mut events: Vec<(f32, i32)> = Vec::new();
    for row in rows {
        for seg in &row.segs {
            events.push((seg.left, 1));
            events.push((seg.right, -1));
        }
    }
    if events.len() < 4 {
        return None;
    }
    events.sort_by(|a, b| a.0.total_cmp(&b.0).then_with(|| a.1.cmp(&b.1)));

    let min_x = col_left + col_w * 0.20;
    let max_x = col_right - col_w * 0.20;
    let mid_col = (col_left + col_right) * 0.5;

    let mut active = 0i32;
    let mut zero_start: Option<f32> = None;
    let mut best_gutter: Option<(f32, f32, f32, f32)> = None;

    for (x, delta) in events {
        let prev = active;
        active += delta;
        if prev > 0 && active == 0 {
            zero_start = Some(x);
        } else if prev == 0 && active > 0 {
            if let Some(gx_left) = zero_start.take() {
                let gx_right = x;
                let width = gx_right - gx_left;
                if width < 0.015 || gx_left < min_x || gx_right > max_x {
                    continue;
                }
                let mut left_rows = 0usize;
                let mut right_rows = 0usize;
                let mut both_side_rows = 0usize;
                let mut left_min_y = f32::INFINITY;
                let mut left_max_y = f32::NEG_INFINITY;
                let mut right_min_y = f32::INFINITY;
                let mut right_max_y = f32::NEG_INFINITY;

                for row in rows {
                    let has_left = row.segs.iter().any(|s| s.right <= gx_left + 1e-5);
                    let has_right = row.segs.iter().any(|s| s.left >= gx_right - 1e-5);
                    if has_left {
                        left_rows += 1;
                        left_min_y = left_min_y.min(row.top);
                        left_max_y = left_max_y.max(row.bottom);
                    }
                    if has_right {
                        right_rows += 1;
                        right_min_y = right_min_y.min(row.top);
                        right_max_y = right_max_y.max(row.bottom);
                    }
                    if has_left && has_right {
                        both_side_rows += 1;
                    }
                }

                let v_overlap = left_max_y.min(right_max_y) - left_min_y.max(right_min_y);
                if left_rows >= 4 && right_rows >= 4 && (v_overlap >= 0.12 || both_side_rows >= 3) {
                    let center_dist = ((gx_left + gx_right) * 0.5 - mid_col).abs();
                    let better = match best_gutter {
                        None => true,
                        Some((_, _, best_w, best_cd)) => {
                            width > best_w + 1e-4
                                || ((width - best_w).abs() <= 1e-4 && center_dist < best_cd)
                        }
                    };
                    if better {
                        best_gutter = Some((gx_left, gx_right, width, center_dist));
                    }
                }
            }
        }
    }

    best_gutter.map(|(l, r, _, _)| (l, r))
}

fn find_subzone_split_x(rows: &[PdfVisualRow], col_left: f32, col_right: f32) -> Option<f32> {
    let col_w = col_right - col_left;
    if col_w <= 0.10 || rows.len() < 5 {
        return None;
    }

    let min_x = col_left + col_w * 0.20;
    let max_x = col_right - col_w * 0.20;
    let mut row_gaps: Vec<Vec<(f32, f32)>> = Vec::with_capacity(rows.len());

    for row in rows {
        let mut gaps = Vec::new();
        for pair in row.segs.windows(2) {
            let g_left = pair[0].right;
            let g_right = pair[1].left;
            if g_right - g_left >= 0.015 {
                let mid = (g_left + g_right) * 0.5;
                if mid >= min_x && mid <= max_x {
                    gaps.push((g_left, g_right));
                }
            }
        }
        row_gaps.push(gaps);
    }

    let start_bin = (min_x * 100.0).ceil() as i32;
    let end_bin = (max_x * 100.0).floor() as i32;
    if start_bin > end_bin {
        return None;
    }

    let mut best_count = 0usize;
    let mut tied_bins: Vec<i32> = Vec::new();
    for bin in start_bin..=end_bin {
        let cx = (bin as f32) * 0.01;
        let count = row_gaps
            .iter()
            .filter(|gaps| gaps.iter().any(|&(l, r)| l <= cx && cx <= r))
            .count();
        if count > best_count {
            best_count = count;
            tied_bins.clear();
            tied_bins.push(bin);
        } else if count == best_count && count >= 4 {
            tied_bins.push(bin);
        }
    }

    if best_count < 4 || tied_bins.is_empty() {
        return None;
    }

    let mid_col = (col_left + col_right) * 0.5;
    let sum_bins: f32 = tied_bins.iter().map(|&b| (b as f32) * 0.01).sum();
    let avg_cx = sum_bins / (tied_bins.len() as f32);
    let best_cx = tied_bins
        .iter()
        .map(|&b| (b as f32) * 0.01)
        .min_by(|a, b| {
            (a - avg_cx)
                .abs()
                .total_cmp(&(b - avg_cx).abs())
                .then_with(|| (a - mid_col).abs().total_cmp(&(b - mid_col).abs()))
        })?;
    Some(best_cx)
}

fn emit_visual_rows(
    rows: Vec<PdfVisualRow>,
    col_left: f32,
    col_right: f32,
    out_chars: &mut Vec<CachedPdfChar>,
    out_lines: &mut Vec<CachedPdfLine>,
) {
    for row in rows {
        if !out_chars.is_empty() && !matches!(out_chars.last().and_then(|c| c.ch), Some('\n')) {
            out_chars.push(CachedPdfChar {
                ch: Some('\n'),
                rect: None,
            });
        }
        let start_idx = out_chars.len();
        let line_left = row.left;
        let line_top = row.top;
        let line_right = row.right;
        let line_bottom = row.bottom;

        for (seg_i, seg) in row.segs.into_iter().enumerate() {
            if seg_i > 0 {
                let last_is_ws = out_chars
                    .last()
                    .and_then(|c| c.ch)
                    .is_some_and(char::is_whitespace);
                if !last_is_ws {
                    out_chars.push(CachedPdfChar {
                        ch: Some(' '),
                        rect: None,
                    });
                }
            }
            for ch in seg.chars {
                out_chars.push(CachedPdfChar {
                    ch: ch.ch,
                    rect: Some(ch.rect),
                });
            }
        }

        let end_idx = out_chars.len();
        if end_idx > start_idx {
            out_lines.push(CachedPdfLine {
                left: line_left,
                top: line_top,
                right: line_right,
                bottom: line_bottom,
                col_left,
                col_right,
                start_idx,
                end_idx,
            });
        }
    }
}

fn order_segments_xy(
    segs: Vec<PdfClusterSegment>,
    col_left: f32,
    col_right: f32,
    depth: u8,
    out_chars: &mut Vec<CachedPdfChar>,
    out_lines: &mut Vec<CachedPdfLine>,
) {
    if segs.is_empty() {
        return;
    }
    let rows = build_visual_rows(segs);

    if depth < 4 {
        if let Some((gx_left, gx_right)) = find_column_gutter(&rows, col_left, col_right) {
            let gx_mid = (gx_left + gx_right) * 0.5;
            let mut left_segs = Vec::new();
            let mut right_segs = Vec::new();
            for row in rows {
                for seg in row.segs {
                    if seg.right <= gx_left + 1e-5 {
                        left_segs.push(seg);
                    } else {
                        right_segs.push(seg);
                    }
                }
            }
            if !left_segs.is_empty() && !right_segs.is_empty() {
                order_segments_xy(left_segs, col_left, gx_mid, depth + 1, out_chars, out_lines);
                order_segments_xy(
                    right_segs,
                    gx_mid,
                    col_right,
                    depth + 1,
                    out_chars,
                    out_lines,
                );
                return;
            }
            return;
        }

        if let Some(cx) = find_subzone_split_x(&rows, col_left, col_right) {
            let mut runs: Vec<(bool, Vec<PdfVisualRow>)> = Vec::new();
            let mut has_crossing = false;
            let mut has_non_crossing = false;

            for row in rows {
                let is_crossing = row
                    .segs
                    .iter()
                    .any(|s| s.left < cx + 0.005 && s.right > cx - 0.005);
                if is_crossing {
                    has_crossing = true;
                } else {
                    has_non_crossing = true;
                }
                if let Some((last_crossing, last_rows)) = runs.last_mut() {
                    if *last_crossing == is_crossing {
                        last_rows.push(row);
                        continue;
                    }
                }
                runs.push((is_crossing, vec![row]));
            }

            if has_crossing && has_non_crossing {
                for (is_crossing, run_rows) in runs {
                    if !is_crossing && run_rows.len() >= 4 {
                        if let Some((gx_left, gx_right)) =
                            find_column_gutter(&run_rows, col_left, col_right)
                        {
                            let gx_mid = (gx_left + gx_right) * 0.5;
                            let mut left_segs = Vec::new();
                            let mut right_segs = Vec::new();
                            for r in run_rows {
                                for s in r.segs {
                                    if s.right <= gx_left + 1e-5 {
                                        left_segs.push(s);
                                    } else {
                                        right_segs.push(s);
                                    }
                                }
                            }
                            if !left_segs.is_empty() && !right_segs.is_empty() {
                                order_segments_xy(
                                    left_segs,
                                    col_left,
                                    gx_mid,
                                    depth + 1,
                                    out_chars,
                                    out_lines,
                                );
                                order_segments_xy(
                                    right_segs,
                                    gx_mid,
                                    col_right,
                                    depth + 1,
                                    out_chars,
                                    out_lines,
                                );
                                continue;
                            }
                            continue;
                        }
                    }
                    emit_visual_rows(run_rows, col_left, col_right, out_chars, out_lines);
                }
                return;
            }

            emit_visual_rows(
                runs.into_iter().flat_map(|(_, rs)| rs).collect(),
                col_left,
                col_right,
                out_chars,
                out_lines,
            );
            return;
        }
    }

    emit_visual_rows(rows, col_left, col_right, out_chars, out_lines);
}

struct CachedPageText {
    key: (PathBuf, u64, u32),
    chars: Vec<CachedPdfChar>,
    lines: Vec<CachedPdfLine>,
}

impl CachedPageText {
    fn from_raw_chars(key: (PathBuf, u64, u32), raw_chars: Vec<CachedPdfChar>) -> Self {
        if raw_chars.is_empty() || is_vertical_writing_stream(&raw_chars) {
            return Self {
                key,
                chars: raw_chars,
                lines: Vec::new(),
            };
        }

        let mut positioned: Vec<PositionedPdfChar> = Vec::with_capacity(raw_chars.len());
        for raw_idx in 0..raw_chars.len() {
            let item = &raw_chars[raw_idx];
            if item.ch.is_some_and(is_control_or_newline_char) {
                continue;
            }
            if let Some(r) = item.rect.as_ref() {
                positioned.push(PositionedPdfChar {
                    raw_idx,
                    ch: item.ch,
                    rect: r.clone(),
                });
                continue;
            }
            if item.ch == Some(' ') && raw_idx > 0 && raw_idx + 1 < raw_chars.len() {
                if let (Some(prev), Some(next)) = (
                    raw_chars[raw_idx - 1].rect.as_ref(),
                    raw_chars[raw_idx + 1].rect.as_ref(),
                ) {
                    let prev_h = (prev.bottom - prev.top).max(1e-5);
                    let next_h = (next.bottom - next.top).max(1e-5);
                    let min_h = prev_h.min(next_h);
                    let v_overlap = prev.bottom.min(next.bottom) - prev.top.max(next.top);
                    let h_gap = next.left - prev.right;
                    if v_overlap >= 0.40 * min_h && h_gap > 0.0005 && h_gap < 0.04 {
                        positioned.push(PositionedPdfChar {
                            raw_idx,
                            ch: Some(' '),
                            rect: PdfNormalizedRect {
                                left: prev.right,
                                top: prev.top.min(next.top),
                                right: next.left,
                                bottom: prev.bottom.max(next.bottom),
                            },
                        });
                    }
                }
            }
        }

        if positioned.is_empty() {
            return Self {
                key,
                chars: raw_chars,
                lines: Vec::new(),
            };
        }

        positioned.sort_by(|a, b| {
            let a_cy = (a.rect.top + a.rect.bottom) * 0.5;
            let b_cy = (b.rect.top + b.rect.bottom) * 0.5;
            a.rect
                .left
                .total_cmp(&b.rect.left)
                .then_with(|| a_cy.total_cmp(&b_cy))
                .then_with(|| a.raw_idx.cmp(&b.raw_idx))
        });

        let mut segs: Vec<PdfClusterSegment> = Vec::new();
        for p in positioned {
            let c_h = (p.rect.bottom - p.rect.top).max(1e-5);
            let c_cy = (p.rect.top + p.rect.bottom) * 0.5;

            let mut best: Option<(usize, f32)> = None;
            for (idx, seg) in segs.iter().enumerate() {
                let s_top = seg.ref_top();
                let s_bot = seg.ref_bottom();
                let s_h = (s_bot - s_top).max(1e-5);
                let min_h = c_h.min(s_h);
                let max_h = c_h.max(s_h);
                let h_gap = p.rect.left - seg.right;
                let max_seg_gap = (max_h * 2.2).clamp(0.022, 0.055);
                if h_gap > max_seg_gap {
                    continue;
                }
                let v_overlap = s_bot.min(p.rect.bottom) - s_top.max(p.rect.top);
                let cy_diff = (c_cy - (s_top + s_bot) * 0.5).abs();
                if v_overlap >= 0.35 * min_h && cy_diff <= 0.65 * max_h {
                    let score = h_gap.max(0.0) + cy_diff * 3.0;
                    if best.is_none_or(|(_, best_score)| score < best_score) {
                        best = Some((idx, score));
                    }
                }
            }

            if let Some((idx, _)) = best {
                segs[idx].push(p);
            } else {
                segs.push(PdfClusterSegment::new(p));
            }
        }

        for seg in &mut segs {
            seg.chars.sort_by(|a, b| {
                let a_cx = (a.rect.left + a.rect.right) * 0.5;
                let b_cx = (b.rect.left + b.rect.right) * 0.5;
                if (a_cx - b_cx).abs() < 1e-4 {
                    a.raw_idx.cmp(&b.raw_idx)
                } else {
                    a_cx.total_cmp(&b_cx)
                        .then_with(|| a.raw_idx.cmp(&b.raw_idx))
                }
            });
        }

        let mut chars: Vec<CachedPdfChar> = Vec::with_capacity(raw_chars.len() + segs.len());
        let mut lines: Vec<CachedPdfLine> = Vec::new();
        order_segments_xy(segs, 0.0, 1.0, 0, &mut chars, &mut lines);

        if chars.is_empty() {
            return Self {
                key,
                chars: raw_chars,
                lines: Vec::new(),
            };
        }

        Self { key, chars, lines }
    }

    fn nearest_char_in_line(
        &self,
        line: &CachedPdfLine,
        nx: f32,
        ny: f32,
        mode: HitTestMode,
    ) -> Option<(usize, f32, f32)> {
        let s = line.start_idx.min(self.chars.len());
        let e = line.end_idx.min(self.chars.len());
        let mut best: Option<(usize, f32, f32, f32)> = None;

        for (offset, item) in self.chars[s..e].iter().enumerate() {
            let idx = s + offset;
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
            let cx = (r.left + r.right) * 0.5;
            let cy = (r.top + r.bottom) * 0.5;
            let dist2 = (nx - cx) * (nx - cx) + (ny - cy) * (ny - cy);
            let better = match best {
                None => true,
                Some((_, best_dx, best_dy, best_dist2)) => {
                    dx < best_dx - 1e-5
                        || ((dx - best_dx).abs() <= 1e-5
                            && (dy < best_dy - 1e-5
                                || ((dy - best_dy).abs() <= 1e-5 && dist2 < best_dist2)))
                }
            };
            if better {
                best = Some((idx, dx, dy, dist2));
            }
        }

        best.map(|(idx, dx, dy, _)| (idx, dx, dy))
    }

    fn hit_test_norm(&self, norm_x: f32, norm_y: f32, mode: HitTestMode) -> Option<usize> {
        let nx = norm_x.clamp(0.0, 1.0);
        let ny = norm_y.clamp(0.0, 1.0);

        let mut best_direct: Option<(usize, f32)> = None;
        for (idx, item) in self.chars.iter().enumerate() {
            if let Some(c) = item.ch {
                if is_skippable_hit_char(c, mode) {
                    continue;
                }
            }
            let Some(r) = item.rect.as_ref() else {
                continue;
            };
            if nx >= r.left && nx <= r.right && ny >= r.top && ny <= r.bottom {
                let cx = (r.left + r.right) * 0.5;
                let cy = (r.top + r.bottom) * 0.5;
                let dist2 = (nx - cx) * (nx - cx) + (ny - cy) * (ny - cy);
                if best_direct.is_none_or(|(_, best)| dist2 < best) {
                    best_direct = Some((idx, dist2));
                }
            }
        }
        if let Some((idx, _)) = best_direct {
            return Some(idx);
        }

        if !self.lines.is_empty() {
            match mode {
                HitTestMode::Strict => {
                    let mut best_line: Option<(&CachedPdfLine, f32)> = None;
                    for line in &self.lines {
                        if ny >= line.top - 0.003
                            && ny <= line.bottom + 0.003
                            && nx >= line.left - 0.006
                            && nx <= line.right + 0.006
                        {
                            let cy_diff = (ny - (line.top + line.bottom) * 0.5).abs();
                            if best_line.is_none_or(|(_, best)| cy_diff < best) {
                                best_line = Some((line, cy_diff));
                            }
                        }
                    }
                    if let Some((line, _)) = best_line {
                        if let Some((idx, dx, _)) = self.nearest_char_in_line(line, nx, ny, mode) {
                            if dx <= 0.025 {
                                return Some(idx);
                            }
                        }
                    }
                }
                HitTestMode::Word => {
                    let mut best_line: Option<(&CachedPdfLine, f32)> = None;
                    for line in &self.lines {
                        if ny >= line.top - 0.014
                            && ny <= line.bottom + 0.014
                            && nx >= line.left - 0.018
                            && nx <= line.right + 0.018
                        {
                            let dx_line = if nx < line.left {
                                line.left - nx
                            } else if nx > line.right {
                                nx - line.right
                            } else {
                                0.0
                            };
                            let dy_line = if ny < line.top {
                                line.top - ny
                            } else if ny > line.bottom {
                                ny - line.bottom
                            } else {
                                0.0
                            };
                            let score = dy_line * 2.5 + dx_line;
                            if best_line.is_none_or(|(_, best)| score < best) {
                                best_line = Some((line, score));
                            }
                        }
                    }
                    if let Some((line, _)) = best_line {
                        if let Some((idx, dx, _)) = self.nearest_char_in_line(line, nx, ny, mode) {
                            if dx <= 0.025 {
                                return Some(idx);
                            }
                        }
                    }
                }
                HitTestMode::Drag => {
                    let matching_y: Vec<&CachedPdfLine> = self
                        .lines
                        .iter()
                        .filter(|line| {
                            let pad = ((line.bottom - line.top) * 0.15).clamp(0.002, 0.006);
                            ny >= line.top - pad && ny <= line.bottom + pad
                        })
                        .collect();

                    if !matching_y.is_empty() {
                        let in_col: Vec<&CachedPdfLine> = matching_y
                            .iter()
                            .copied()
                            .filter(|line| nx >= line.col_left && nx <= line.col_right)
                            .collect();
                        let candidates = if in_col.is_empty() {
                            &matching_y
                        } else {
                            &in_col
                        };

                        let mut best_line: Option<(&CachedPdfLine, f32, f32)> = None;
                        for &line in candidates {
                            let dx_line = if nx < line.left {
                                line.left - nx
                            } else if nx > line.right {
                                nx - line.right
                            } else {
                                0.0
                            };
                            let cy_diff = (ny - (line.top + line.bottom) * 0.5).abs();
                            let better = match best_line {
                                None => true,
                                Some((_, best_dx, best_cy)) => {
                                    dx_line < best_dx - 1e-5
                                        || ((dx_line - best_dx).abs() <= 1e-5 && cy_diff < best_cy)
                                }
                            };
                            if better {
                                best_line = Some((line, dx_line, cy_diff));
                            }
                        }
                        if let Some((line, _, _)) = best_line {
                            if let Some((idx, _, _)) = self.nearest_char_in_line(line, nx, ny, mode)
                            {
                                return Some(idx);
                            }
                        }
                    }

                    let in_col: Vec<&CachedPdfLine> = self
                        .lines
                        .iter()
                        .filter(|line| nx >= line.col_left && nx <= line.col_right)
                        .collect();
                    let all_refs: Vec<&CachedPdfLine> = if in_col.is_empty() {
                        self.lines.iter().collect()
                    } else {
                        in_col
                    };
                    let mut best_line: Option<(&CachedPdfLine, f32, f32)> = None;
                    for line in all_refs {
                        let dy_line = if ny < line.top {
                            line.top - ny
                        } else if ny > line.bottom {
                            ny - line.bottom
                        } else {
                            0.0
                        };
                        let dx_line = if nx < line.left {
                            line.left - nx
                        } else if nx > line.right {
                            nx - line.right
                        } else {
                            0.0
                        };
                        let better = match best_line {
                            None => true,
                            Some((_, best_dy, best_dx)) => {
                                dy_line < best_dy - 1e-5
                                    || ((dy_line - best_dy).abs() <= 1e-5 && dx_line < best_dx)
                            }
                        };
                        if better {
                            best_line = Some((line, dy_line, dx_line));
                        }
                    }
                    if let Some((line, _, _)) = best_line {
                        if let Some((idx, _, _)) = self.nearest_char_in_line(line, nx, ny, mode) {
                            return Some(idx);
                        }
                    }
                }
            }
        }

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

            if mode == HitTestMode::Drag && dy <= 0.004 && dx <= 0.12 {
                let score = dx + dy * 4.0;
                if best_same_line.is_none_or(|(_, best)| score < best) {
                    best_same_line = Some((idx, score));
                }
            }

            let near_score = match mode {
                HitTestMode::Strict if dx <= 0.010 && dy <= 0.005 => Some(dy * 3.0 + dx),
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

        best_same_line.or(best_near).map(|(idx, _)| idx)
    }

    /// Finds every occurrence of the given forms in this page's character
    /// stream and returns drawable rects.
    ///
    /// Matching runs on `self.chars` — the exact sequence `selection_rects`
    /// indexes — so the returned char offsets are directly drawable.
    fn match_words(&self, forms: &[(String, String)]) -> Vec<PdfWordMatch> {
        use std::collections::HashMap;

        if forms.is_empty() {
            return Vec::new();
        }
        let index: HashMap<&str, &str> = forms
            .iter()
            .map(|(form, lemma)| (form.as_str(), lemma.as_str()))
            .collect();

        // Flatten to text while remembering which char index each byte belongs
        // to, so token offsets can be mapped back to char offsets.
        let mut text = String::with_capacity(self.chars.len());
        let mut index_of: Vec<usize> = Vec::with_capacity(self.chars.len());
        for (idx, c) in self.chars.iter().enumerate() {
            if let Some(ch) = c.ch {
                text.push(ch);
                for _ in 0..ch.len_utf8() {
                    index_of.push(idx);
                }
            }
        }

        let mut out = Vec::new();
        for token in reader_vocab::sentence::tokenize(&text) {
            let Some(lemma) = index.get(token.text.as_str()) else {
                continue;
            };
            let Some(&first) = index_of.get(token.start) else {
                continue;
            };
            let last = token
                .end
                .checked_sub(1)
                .and_then(|pos| index_of.get(pos))
                .copied()
                .unwrap_or(first);
            let start = first;
            let end = last + 1;
            out.push(PdfWordMatch {
                start_char: start as u32,
                end_char: end as u32,
                lemma: (*lemma).to_string(),
                rects: self.selection_rects(start, end),
            });
        }
        out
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

    fn paragraph_range_at(&self, norm_x: f32, norm_y: f32) -> Option<PdfTextSelection> {
        let hit_idx = self.hit_test_norm(norm_x, norm_y, HitTestMode::Word)?;
        let total = self.chars.len();
        if hit_idx >= total {
            return None;
        }
        // Build visual lines around `hit_idx` from chars with valid rects,
        // then expand up/down while consecutive lines share normal spacing
        // and horizontal overlap (preserving column boundaries).
        let line_bounds = |idx: usize| -> Option<(usize, usize, PdfNormalizedRect)> {
            let anchor_rect = self.chars[idx].rect.as_ref()?;
            let anchor_cy = (anchor_rect.top + anchor_rect.bottom) * 0.5;
            let anchor_h = (anchor_rect.bottom - anchor_rect.top).abs().max(0.004);
            let tol = anchor_h * 0.65;

            let mut s = idx;
            let mut box_r = anchor_rect.clone();
            while s > 0 {
                let prev = &self.chars[s - 1];
                if let Some(ref r) = prev.rect {
                    let cy = (r.top + r.bottom) * 0.5;
                    if (cy - anchor_cy).abs() > tol {
                        break;
                    }
                    box_r.left = box_r.left.min(r.left);
                    box_r.top = box_r.top.min(r.top);
                    box_r.right = box_r.right.max(r.right);
                    box_r.bottom = box_r.bottom.max(r.bottom);
                } else if matches!(prev.ch, Some('\n' | '\r')) {
                    break;
                }
                s -= 1;
            }
            let mut e = idx + 1;
            while e < total {
                let next = &self.chars[e];
                if let Some(ref r) = next.rect {
                    let cy = (r.top + r.bottom) * 0.5;
                    if (cy - anchor_cy).abs() > tol {
                        break;
                    }
                    box_r.left = box_r.left.min(r.left);
                    box_r.top = box_r.top.min(r.top);
                    box_r.right = box_r.right.max(r.right);
                    box_r.bottom = box_r.bottom.max(r.bottom);
                } else if matches!(next.ch, Some('\n' | '\r')) {
                    break;
                }
                e += 1;
            }
            Some((s, e, box_r))
        };

        let (anchor_s, anchor_e, anchor_box) = line_bounds(hit_idx)?;
        // Collect consecutive visual lines in the same column around the hit line
        // so we know the column's left/right margins and can detect indents,
        // short paragraph-ending lines, font-size changes, and vertical gaps.
        let mut lines: Vec<(usize, usize, PdfNormalizedRect)> =
            vec![(anchor_s, anchor_e, anchor_box.clone())];
        let mut anchor_line_idx = 0usize;

        // Scan upward (up to 40 lines)
        let mut cur_s = anchor_s;
        let mut cur_box = anchor_box.clone();
        for _ in 0..40 {
            if cur_s == 0 {
                break;
            }
            let mut probe = cur_s - 1;
            while probe > 0 && self.chars[probe].rect.is_none() {
                probe -= 1;
            }
            let Some((ls, le, lbox)) = line_bounds(probe) else {
                break;
            };
            let h = (cur_box.bottom - cur_box.top)
                .abs()
                .max((lbox.bottom - lbox.top).abs())
                .max(0.004);
            let v_gap = cur_box.top - lbox.bottom;
            let h_overlap = cur_box.right.min(lbox.right) > cur_box.left.max(lbox.left);
            if v_gap > h * 2.5 || v_gap < -h * 0.5 || !h_overlap {
                break;
            }
            lines.insert(0, (ls, le, lbox.clone()));
            anchor_line_idx += 1;
            cur_s = ls;
            cur_box = lbox;
        }

        // Scan downward (up to 40 lines)
        let mut cur_e = anchor_e;
        let mut cur_box = anchor_box;
        for _ in 0..40 {
            if cur_e >= total {
                break;
            }
            let mut probe = cur_e;
            while probe + 1 < total && self.chars[probe].rect.is_none() {
                probe += 1;
            }
            let Some((ls, le, lbox)) = line_bounds(probe) else {
                break;
            };
            let h = (cur_box.bottom - cur_box.top)
                .abs()
                .max((lbox.bottom - lbox.top).abs())
                .max(0.004);
            let v_gap = lbox.top - cur_box.bottom;
            let h_overlap = cur_box.right.min(lbox.right) > cur_box.left.max(lbox.left);
            if v_gap > h * 2.5 || v_gap < -h * 0.5 || !h_overlap {
                break;
            }
            lines.push((ls, le, lbox.clone()));
            cur_e = le;
            cur_box = lbox;
        }

        let col_right = lines
            .iter()
            .map(|(_, _, r)| r.right)
            .fold(f32::NEG_INFINITY, f32::max);

        let is_break_between = |upper: &PdfNormalizedRect, lower: &PdfNormalizedRect| -> bool {
            let uh = (upper.bottom - upper.top).abs().max(0.004);
            let lh = (lower.bottom - lower.top).abs().max(0.004);
            let h = uh.max(lh);
            let min_h = uh.min(lh);
            // Font-size jump (e.g. heading vs body text).
            if (uh - lh).abs() > min_h * 0.25 {
                return true;
            }
            // Paragraph spacing noticeably larger than single-line leading.
            let v_gap = lower.top - upper.bottom;
            if v_gap > h * 0.55 {
                return true;
            }
            // First-line indent on the lower line relative to the previous line.
            if lower.left > upper.left + h * 0.8 {
                return true;
            }
            // Upper line ended noticeably before the column's right margin.
            if upper.right < col_right - h * 2.5 {
                return true;
            }
            false
        };

        let mut start_line = anchor_line_idx;
        while start_line > 0 && !is_break_between(&lines[start_line - 1].2, &lines[start_line].2) {
            start_line -= 1;
        }
        let mut end_line = anchor_line_idx;
        while end_line + 1 < lines.len()
            && !is_break_between(&lines[end_line].2, &lines[end_line + 1].2)
        {
            end_line += 1;
        }

        let mut para_s = lines[start_line].0;
        let mut para_e = lines[end_line].1;

        while para_s < para_e
            && self.chars[para_s]
                .ch
                .map(|c| c.is_whitespace())
                .unwrap_or(true)
        {
            para_s += 1;
        }
        while para_e > para_s
            && self.chars[para_e - 1]
                .ch
                .map(|c| c.is_whitespace())
                .unwrap_or(true)
        {
            para_e -= 1;
        }
        if para_s >= para_e {
            return None;
        }
        let sel = self.selection_info(para_s as u32, para_e as u32);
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
        let loose = tc.loose_bounds().ok().and_then(|b| {
            transform.pdf_rect_to_norm(
                b.left().value,
                b.top().value,
                b.right().value,
                b.bottom().value,
            )
        });
        let rect = match loose {
            Some(l) if (l.bottom - l.top) <= 0.12 && (l.right - l.left) <= 0.35 => Some(l),
            _ => {
                let tight = tc.tight_bounds().ok().and_then(|b| {
                    transform.pdf_rect_to_norm(
                        b.left().value,
                        b.top().value,
                        b.right().value,
                        b.bottom().value,
                    )
                });
                match (loose, tight) {
                    (None, t) => t,
                    (Some(l), None) => Some(l),
                    (Some(l), Some(t)) => {
                        let loose_h = l.bottom - l.top;
                        let loose_w = l.right - l.left;
                        let tight_h = (t.bottom - t.top).max(1e-5);
                        let tight_w = (t.right - t.left).max(1e-5);
                        if loose_h > tight_h * 2.5 || loose_w > tight_w * 2.5 {
                            Some(t)
                        } else {
                            Some(l)
                        }
                    }
                }
            }
        };
        chars.push(CachedPdfChar { ch, rect });
    }

    if text_cache.len() >= MAX_CACHED_TEXT_PAGES {
        text_cache.pop_front();
    }
    text_cache.push_back(CachedPageText::from_raw_chars(key, chars));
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
            PdfCommand::ParagraphRangeAt {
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
                    Ok(cached.paragraph_range_at(norm_x, norm_y))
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
            PdfCommand::PageChars {
                path,
                page_index,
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
                    // Keep 1:1 index alignment with `cached.chars` so selection
                    // char offsets from `word_range_at` / `selection_info`
                    // map to the exact same positions here.
                    Ok(cached
                        .chars
                        .iter()
                        .map(|c| match c.ch {
                            Some(ch) if !matches!(ch, '\0' | '\u{FFFE}' | '\u{FFFF}') => ch,
                            _ => ' ',
                        })
                        .collect::<String>())
                })();
                let _ = reply.send(res);
            }
            PdfCommand::MatchWords {
                path,
                page_index,
                forms,
                reply,
            } => {
                let res = (|| {
                    if forms.is_empty() {
                        return Ok(Vec::new());
                    }
                    let cached = get_or_load_cached_page_text(
                        pdfium,
                        &mut cache,
                        &mut text_cache,
                        &path,
                        page_index,
                    )?;
                    Ok(cached.match_words(&forms))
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

pub fn pdf_paragraph_range_at(
    path: &Path,
    page_index: u32,
    norm_x: f32,
    norm_y: f32,
) -> ReaderResult<Option<PdfTextSelection>> {
    let p = path.to_path_buf();
    call_worker(|reply| PdfCommand::ParagraphRangeAt {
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

/// Returns one page's character stream, indexed identically to
/// [`pdf_selection_info`] offsets.
pub fn pdf_page_chars(path: &Path, page_index: u32) -> ReaderResult<String> {
    let p = path.to_path_buf();
    call_worker(|reply| PdfCommand::PageChars {
        path: p,
        page_index,
        reply,
    })
}

/// Matches vocabulary forms against one PDF page and returns drawable rects.
pub fn pdf_match_words(
    path: &Path,
    page_index: u32,
    forms: Vec<(String, String)>,
) -> ReaderResult<Vec<PdfWordMatch>> {
    if forms.is_empty() {
        return Ok(Vec::new());
    }
    let p = path.to_path_buf();
    call_worker(|reply| PdfCommand::MatchWords {
        path: p,
        page_index,
        forms,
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
        let cached = CachedPageText::from_raw_chars((PathBuf::from("dummy.pdf"), 1, 0), chars);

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

    fn push_test_line(
        out: &mut Vec<CachedPdfChar>,
        text: &str,
        start_x: f32,
        step_x: f32,
        top: f32,
        bottom: f32,
    ) {
        for (i, ch) in text.chars().enumerate() {
            let left = start_x + (i as f32) * step_x;
            let right = left + step_x * 0.9;
            out.push(CachedPdfChar {
                ch: Some(ch),
                rect: Some(PdfNormalizedRect {
                    left,
                    top,
                    right,
                    bottom,
                }),
            });
        }
    }

    #[test]
    fn reading_order_fixes_out_of_order_callout_and_math_blocks() {
        let mut raw = Vec::new();
        // Raw PDF stream order: Para2 -> Body("将q和p...") -> Callout -> Eq1 -> Eq2
        // Wait: in an actual InDesign/LaTeX stream, the callout box is emitted AFTER Body("将q和p..."),
        // right before Eq1/Eq2, even though visually Callout is ABOVE Body!
        push_test_line(&mut raw, "ParaTwoStart", 0.12, 0.02, 0.18, 0.205);
        push_test_line(&mut raw, "BodyBridge", 0.12, 0.02, 0.34, 0.365);
        push_test_line(&mut raw, "OwlBoxOne", 0.24, 0.02, 0.24, 0.265);
        push_test_line(&mut raw, "OwlBoxTwo", 0.24, 0.02, 0.28, 0.305);
        push_test_line(&mut raw, "EqOne=N(z)", 0.40, 0.02, 0.40, 0.425);
        push_test_line(&mut raw, "EqTwo=N(0)", 0.40, 0.02, 0.45, 0.475);

        let cached = CachedPageText::from_raw_chars((PathBuf::from("book.pdf"), 10, 110), raw);

        let start_word = cached.word_range_at(0.25, 0.25).unwrap();
        let dragged = cached
            .drag_selection(start_word.start_char, start_word.end_char, 0.58, 0.46)
            .unwrap();

        assert!(dragged.text.contains("OwlBoxOne"));
        assert!(dragged.text.contains("OwlBoxTwo"));
        assert!(dragged.text.contains("BodyBridge"));
        assert!(dragged.text.contains("EqOne=N(z)"));
        assert!(dragged.text.contains("EqTwo=N(0)"));
        assert!(!dragged.text.contains("ParaTwoStart"));

        let owl_pos = dragged.text.find("OwlBoxOne").unwrap();
        let body_pos = dragged.text.find("BodyBridge").unwrap();
        let eq1_pos = dragged.text.find("EqOne=N(z)").unwrap();
        let eq2_pos = dragged.text.find("EqTwo=N(0)").unwrap();
        assert!(owl_pos < body_pos && body_pos < eq1_pos && eq1_pos < eq2_pos);
    }

    #[test]
    fn drag_hit_test_stays_on_short_and_centered_lines_and_handles_gaps() {
        let mut raw = Vec::new();
        push_test_line(&mut raw, "FullWidthAboveLineHere", 0.10, 0.03, 0.30, 0.325);
        push_test_line(&mut raw, "Short", 0.10, 0.02, 0.36, 0.385);
        push_test_line(&mut raw, "q=N(0,1)", 0.42, 0.02, 0.44, 0.465);
        push_test_line(&mut raw, "FullWidthBelowLineHere", 0.10, 0.03, 0.50, 0.525);

        let cached = CachedPageText::from_raw_chars((PathBuf::from("math.pdf"), 1, 0), raw);

        // Far right past end of "Short" (dx > 0.25) must stay on 't' of "Short"
        let short_end = cached
            .hit_test_norm(0.75, 0.372, HitTestMode::Drag)
            .unwrap();
        assert_eq!(cached.chars[short_end].ch, Some('t'));

        // Far left and far right of centered equation stay on 'q' and ')'
        let eq_left = cached
            .hit_test_norm(0.10, 0.452, HitTestMode::Drag)
            .unwrap();
        assert_eq!(cached.chars[eq_left].ch, Some('q'));
        let eq_right = cached
            .hit_test_norm(0.88, 0.452, HitTestMode::Drag)
            .unwrap();
        assert_eq!(cached.chars[eq_right].ch, Some(')'));

        // Vertical gap between Short (0.385) and q=N(0,1) (0.44) never returns None
        let gap_hit = cached.hit_test_norm(0.45, 0.415, HitTestMode::Drag);
        assert!(gap_hit.is_some());

        // Far bottom margin snaps cleanly to last line
        let bottom_hit = cached.hit_test_norm(0.25, 0.90, HitTestMode::Drag).unwrap();
        assert!(cached.chars[bottom_hit].ch.is_some());
    }

    #[test]
    fn reading_order_preserves_two_column_layout_with_full_width_header_and_footer() {
        let mut raw = Vec::new();
        // Interleave left and right column lines in raw order, with full-width header and footer
        push_test_line(
            &mut raw,
            "FullWidthTitleSpanningAcrossPage",
            0.10,
            0.024,
            0.08,
            0.105,
        );
        for row in 0..5 {
            let y0 = 0.16 + (row as f32) * 0.05;
            let y1 = y0 + 0.022;
            let ltxt = if row == 2 {
                "LShort".to_string()
            } else {
                format!("LeftColRow{row}")
            };
            push_test_line(&mut raw, &ltxt, 0.10, 0.033, y0, y1);
            push_test_line(&mut raw, &format!("RightColRow{row}"), 0.54, 0.026, y0, y1);
        }
        push_test_line(
            &mut raw,
            "FullWidthFooterSpanningAcrossPage",
            0.10,
            0.024,
            0.80,
            0.825,
        );

        let cached = CachedPageText::from_raw_chars((PathBuf::from("two_col.pdf"), 1, 0), raw);
        let full = cached.selection_info(0, cached.chars.len() as u32).text;

        let title_pos = full.find("FullWidthTitle").unwrap();
        let l0 = full.find("LeftColRow0").unwrap();
        let l4 = full.find("LeftColRow4").unwrap();
        let r0 = full.find("RightColRow0").unwrap();
        let r4 = full.find("RightColRow4").unwrap();
        let foot_pos = full.find("FullWidthFooter").unwrap();
        assert!(title_pos < l0 && l0 < l4 && l4 < r0 && r0 < r4 && r4 < foot_pos);

        // Dragging past end of short left-column row 2 (x=0.45, inside left column < 0.50) stays in left column
        let lshort_end = cached
            .hit_test_norm(0.45, 0.271, HitTestMode::Drag)
            .unwrap();
        assert_eq!(cached.chars[lshort_end].ch, Some('t'));
    }

    #[test]
    fn reading_order_keeps_subscripts_superscripts_inline_and_preserves_vertical_text() {
        // Inline subscript/superscript: q_\phi and \sigma^2
        let math_raw = vec![
            CachedPdfChar {
                ch: Some('q'),
                rect: Some(PdfNormalizedRect {
                    left: 0.20,
                    top: 0.30,
                    right: 0.22,
                    bottom: 0.32,
                }),
            },
            CachedPdfChar {
                ch: Some('φ'),
                rect: Some(PdfNormalizedRect {
                    left: 0.221,
                    top: 0.312,
                    right: 0.233,
                    bottom: 0.326,
                }),
            },
            CachedPdfChar {
                ch: Some('+'),
                rect: Some(PdfNormalizedRect {
                    left: 0.24,
                    top: 0.302,
                    right: 0.255,
                    bottom: 0.317,
                }),
            },
            CachedPdfChar {
                ch: Some('σ'),
                rect: Some(PdfNormalizedRect {
                    left: 0.26,
                    top: 0.30,
                    right: 0.28,
                    bottom: 0.32,
                }),
            },
            CachedPdfChar {
                ch: Some('2'),
                rect: Some(PdfNormalizedRect {
                    left: 0.281,
                    top: 0.295,
                    right: 0.292,
                    bottom: 0.308,
                }),
            },
        ];

        let math_cached =
            CachedPageText::from_raw_chars((PathBuf::from("inline_math.pdf"), 1, 0), math_raw);
        let math_text = math_cached
            .selection_info(0, math_cached.chars.len() as u32)
            .text;
        assert_eq!(math_text, "qφ+σ2");

        // Vertical CJK column preserves stream order
        let mut vert_raw = Vec::new();
        let vert_chars = "天地玄黄宇宙洪荒日月盈昃辰宿列张";
        for (i, ch) in vert_chars.chars().enumerate() {
            let y0 = 0.10 + (i as f32) * 0.04;
            vert_raw.push(CachedPdfChar {
                ch: Some(ch),
                rect: Some(PdfNormalizedRect {
                    left: 0.80,
                    top: y0,
                    right: 0.83,
                    bottom: y0 + 0.03,
                }),
            });
        }
        let vert_cached =
            CachedPageText::from_raw_chars((PathBuf::from("vert.pdf"), 1, 0), vert_raw);
        assert!(vert_cached.lines.is_empty());
        assert_eq!(
            vert_cached
                .selection_info(0, vert_cached.chars.len() as u32)
                .text,
            vert_chars
        );
    }

    #[test]
    fn strict_hit_test_covers_interword_space_but_rejects_margins() {
        let mut raw = Vec::new();
        push_test_line(&mut raw, "Hello", 0.20, 0.02, 0.20, 0.225);
        // Synthesized space without rect between 'o' (right=0.298) and 'W' (left=0.315)
        raw.push(CachedPdfChar {
            ch: Some(' '),
            rect: None,
        });
        push_test_line(&mut raw, "World", 0.315, 0.02, 0.20, 0.225);

        let cached = CachedPageText::from_raw_chars((PathBuf::from("strict.pdf"), 1, 0), raw);
        // Hovering over the inter-word space at x=0.306 should hit
        assert!(cached
            .hit_test_norm(0.306, 0.212, HitTestMode::Strict)
            .is_some());
        // Hovering in empty margins should return None
        assert_eq!(cached.hit_test_norm(0.05, 0.212, HitTestMode::Strict), None);
        assert_eq!(cached.hit_test_norm(0.95, 0.212, HitTestMode::Strict), None);
        assert_eq!(cached.hit_test_norm(0.25, 0.60, HitTestMode::Strict), None);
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

    #[test]
    fn paragraph_range_at_respects_indents_and_ignores_left_protruding_headers() {
        let mut raw = Vec::new();
        // Left-protruding header/table label at x = 0.05
        push_test_line(&mut raw, "Table 1", 0.05, 0.015, 0.08, 0.105);
        raw.push(CachedPdfChar {
            ch: Some('\n'),
            rect: None,
        });
        // Body paragraph 1 (two wrapped lines at x = 0.15)
        push_test_line(&mut raw, "First line of para one", 0.15, 0.012, 0.14, 0.160);
        raw.push(CachedPdfChar {
            ch: Some('\n'),
            rect: None,
        });
        push_test_line(
            &mut raw,
            "Second line of para one",
            0.15,
            0.012,
            0.165,
            0.185,
        );
        raw.push(CachedPdfChar {
            ch: Some('\n'),
            rect: None,
        });
        // Indented paragraph 2 starting at x = 0.19
        push_test_line(&mut raw, "Indented para two", 0.19, 0.012, 0.190, 0.210);

        let cached = CachedPageText::from_raw_chars((PathBuf::from("para.pdf"), 1, 0), raw);
        let sel = cached
            .paragraph_range_at(0.20, 0.15)
            .expect("should select paragraph 1");
        assert!(sel.text.contains("First line of para one"));
        assert!(sel.text.contains("Second line of para one"));
        assert!(!sel.text.contains("Table 1"));
        assert!(!sel.text.contains("Indented para two"));
    }
}
