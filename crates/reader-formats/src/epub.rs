use crate::encode_cover_jpeg;
use percent_encoding::percent_decode_str;
use quick_xml::events::{BytesStart, Event};
use quick_xml::Reader;
use reader_model::{ReaderError, ReaderResult, TocItem};
use std::collections::{HashMap, VecDeque};
use std::fs::File;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::SystemTime;
use zip::ZipArchive;

const MAX_CACHED_EPUBS: usize = 2;

type EpubCacheKey = (PathBuf, u64, Option<SystemTime>);

struct EpubEntryIndex {
    exact: HashMap<String, usize>,
    ci: HashMap<String, usize>,
}

impl EpubEntryIndex {
    fn build(archive: &ZipArchive<File>) -> Self {
        let count = archive.len();
        let mut exact = HashMap::with_capacity(count);
        let mut ci = HashMap::with_capacity(count);

        for i in 0..count {
            let Some(raw_ref) = archive.name_for_index(i) else {
                continue;
            };
            let raw = raw_ref.to_string();
            let name_norm = raw.replace('\\', "/");
            let name_dec = percent_decode_str(&name_norm)
                .decode_utf8_lossy()
                .into_owned();
            let name_clean = normalize_zip_path("", &name_norm);
            let clean_dec = percent_decode_str(&name_clean)
                .decode_utf8_lossy()
                .into_owned();

            let candidates = [raw, name_norm, name_dec, name_clean, clean_dec];
            let mut seen_exact: Vec<&str> = Vec::with_capacity(5);
            let mut seen_ci: Vec<String> = Vec::with_capacity(5);
            for cand in &candidates {
                if !seen_exact.contains(&cand.as_str()) {
                    seen_exact.push(cand.as_str());
                    exact.entry(cand.clone()).or_insert(i);
                }
                let lower = cand.to_ascii_lowercase();
                if !seen_ci.contains(&lower) {
                    seen_ci.push(lower.clone());
                    ci.entry(lower).or_insert(i);
                }
            }
        }

        Self { exact, ci }
    }

    fn resolve(&self, target: &str) -> Option<usize> {
        let clean = normalize_zip_path("", target);
        let decoded = percent_decode_str(&clean).decode_utf8_lossy().into_owned();
        if let Some(&idx) = self.exact.get(&clean).or_else(|| self.exact.get(&decoded)) {
            return Some(idx);
        }
        let clean_ci = clean.to_ascii_lowercase();
        let decoded_ci = decoded.to_ascii_lowercase();
        self.ci
            .get(&clean_ci)
            .or_else(|| self.ci.get(&decoded_ci))
            .copied()
    }

    fn entry_size(&self, archive: &mut ZipArchive<File>, target: &str) -> u64 {
        self.resolve(target)
            .and_then(|idx| archive.by_index_raw(idx).ok())
            .map(|entry| entry.size().max(1))
            .unwrap_or(1)
    }

    fn read_bytes(&self, archive: &mut ZipArchive<File>, target: &str) -> ReaderResult<Vec<u8>> {
        let idx = self
            .resolve(target)
            .ok_or_else(|| ReaderError::NotFound(format!("EPUB entry not found: {target}")))?;
        let mut entry = archive
            .by_index(idx)
            .map_err(|e| ReaderError::InvalidFormat(format!("EPUB zip error ({target}): {e}")))?;
        let mut bytes = Vec::with_capacity(entry.size() as usize);
        entry.read_to_end(&mut bytes)?;
        Ok(bytes)
    }

    fn read_text(&self, archive: &mut ZipArchive<File>, target: &str) -> ReaderResult<String> {
        let bytes = self.read_bytes(archive, target)?;
        Ok(crate::xhtml::decode_xhtml_bytes(&bytes))
    }
}

struct CachedEpub {
    key: EpubCacheKey,
    archive: ZipArchive<File>,
    index: EpubEntryIndex,
    opf: Option<ParsedOpf>,
    spine: Option<Vec<EpubSpineItem>>,
    toc: Option<Vec<TocItem>>,
    weights: Option<Vec<u64>>,
}

impl CachedEpub {
    fn open(path: &Path, key: EpubCacheKey) -> ReaderResult<Self> {
        let file = File::open(path)?;
        let archive = ZipArchive::new(file)
            .map_err(|e| ReaderError::InvalidFormat(format!("invalid EPUB archive: {e}")))?;
        let index = EpubEntryIndex::build(&archive);
        Ok(Self {
            key,
            archive,
            index,
            opf: None,
            spine: None,
            toc: None,
            weights: None,
        })
    }

    fn ensure_opf(&mut self) -> ReaderResult<&ParsedOpf> {
        if self.opf.is_none() {
            let container_xml = self
                .index
                .read_text(&mut self.archive, "META-INF/container.xml")?;
            let opf_path = parse_container_rootfile(&container_xml)?;
            let opf_dir = dir_of(&opf_path).to_string();
            let opf_xml = self.index.read_text(&mut self.archive, &opf_path)?;
            let opf = parse_opf(&opf_xml, &opf_dir)?;
            self.opf = Some(opf);
        }
        Ok(self.opf.as_ref().expect("opf initialized"))
    }

    fn ensure_spine(&mut self) -> ReaderResult<&[EpubSpineItem]> {
        if self.spine.is_none() {
            let spine = build_spine(self.ensure_opf()?);
            if spine.is_empty() {
                return Err(ReaderError::InvalidFormat(
                    "EPUB has no readable spine items".to_string(),
                ));
            }
            self.spine = Some(spine);
        }
        Ok(self.spine.as_deref().expect("spine initialized"))
    }

    fn ensure_toc(&mut self) -> ReaderResult<&[TocItem]> {
        if self.toc.is_none() {
            self.ensure_spine()?;
            let nav_hrefs: Vec<String> = {
                let opf = self.opf.as_ref().expect("opf initialized");
                opf.manifest_order
                    .iter()
                    .filter_map(|id| opf.manifest.get(id))
                    .filter(|item| item.properties.split_whitespace().any(|p| p == "nav"))
                    .map(|item| item.href.clone())
                    .collect()
            };

            let mut toc: Vec<TocItem> = Vec::new();
            for href in nav_hrefs {
                if let Ok(nav_xml) = self.index.read_text(&mut self.archive, &href) {
                    toc = parse_nav_toc(&nav_xml, dir_of(&href));
                    if !toc.is_empty() {
                        break;
                    }
                }
            }
            if toc.is_empty() {
                let ncx_href: Option<String> = {
                    let opf = self.opf.as_ref().expect("opf initialized");
                    opf.spine_toc_id
                        .as_deref()
                        .and_then(|id| opf.manifest.get(id))
                        .map(|e| e.href.clone())
                        .or_else(|| {
                            opf.manifest_order.iter().find_map(|id| {
                                let e = opf.manifest.get(id)?;
                                (e.media_type == "application/x-dtbncx+xml").then(|| e.href.clone())
                            })
                        })
                };
                if let Some(href) = ncx_href {
                    if let Ok(ncx_xml) = self.index.read_text(&mut self.archive, &href) {
                        toc = parse_ncx_toc(&ncx_xml, dir_of(&href));
                    }
                }
            }
            if toc.is_empty() {
                let spine = self.spine.as_deref().expect("spine initialized");
                toc = spine
                    .iter()
                    .map(|s| TocItem {
                        index: s.index,
                        title: format!("第 {} 章", s.index + 1),
                        href: s.href.clone(),
                        level: 0,
                        page: None,
                    })
                    .collect();
            }
            self.toc = Some(toc);
        }
        Ok(self.toc.as_deref().expect("toc initialized"))
    }

    fn ensure_weights(&mut self) -> ReaderResult<&[u64]> {
        if self.weights.is_none() {
            let hrefs: Vec<String> = self
                .ensure_spine()?
                .iter()
                .map(|item| item.href.clone())
                .collect();
            let weights: Vec<u64> = hrefs
                .iter()
                .map(|href| self.index.entry_size(&mut self.archive, href))
                .collect();
            self.weights = Some(weights);
        }
        Ok(self.weights.as_deref().expect("weights initialized"))
    }
}

static EPUB_CACHE: OnceLock<Mutex<VecDeque<CachedEpub>>> = OnceLock::new();

fn with_cached_epub<T>(
    path: &Path,
    f: impl FnOnce(&mut CachedEpub) -> ReaderResult<T>,
) -> ReaderResult<T> {
    let meta = std::fs::metadata(path)?;
    let key: EpubCacheKey = (path.to_path_buf(), meta.len(), meta.modified().ok());
    let cache_mutex =
        EPUB_CACHE.get_or_init(|| Mutex::new(VecDeque::with_capacity(MAX_CACHED_EPUBS)));
    let mut cache = cache_mutex
        .lock()
        .map_err(|_| ReaderError::Internal("EPUB cache mutex poisoned".to_string()))?;

    if let Some(pos) = cache.iter().position(|c| c.key == key) {
        if let Some(hit) = cache.remove(pos) {
            cache.push_back(hit);
        }
        let entry = cache.back_mut().expect("just pushed");
        return f(entry);
    }

    // Evict any stale version of the same path before opening a fresh handle.
    cache.retain(|c| c.key.0 != key.0);
    let opened = CachedEpub::open(path, key)?;
    if cache.len() >= MAX_CACHED_EPUBS {
        cache.pop_front();
    }
    cache.push_back(opened);
    let entry = cache.back_mut().expect("just pushed");
    f(entry)
}

pub fn evict_epub_cache(path: &Path) {
    if let Some(cache_mutex) = EPUB_CACHE.get() {
        if let Ok(mut cache) = cache_mutex.lock() {
            cache.retain(|c| c.key.0 != path);
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EpubSpineItem {
    pub index: u32,
    pub idref: String,
    pub href: String,
    pub media_type: String,
}

#[derive(Debug, Clone)]
pub struct EpubMetadata {
    pub title: String,
    pub author: String,
    pub language: Option<String>,
    pub description: Option<String>,
    pub cover_bytes_jpeg: Option<Vec<u8>>,
    pub spine: Vec<EpubSpineItem>,
    pub toc: Vec<TocItem>,
}

#[derive(Debug, Clone)]
struct ManifestEntry {
    href: String,
    media_type: String,
    properties: String,
}

pub fn normalize_zip_path(base_dir: &str, rel_href: &str) -> String {
    let raw = rel_href.split('#').next().unwrap_or(rel_href);
    let raw = raw.split('?').next().unwrap_or(raw).replace('\\', "/");
    let combined = if base_dir.is_empty() || raw.starts_with('/') {
        raw.trim_start_matches('/').to_string()
    } else {
        format!("{}/{}", base_dir.trim_end_matches('/'), raw)
    };
    let mut parts: Vec<&str> = Vec::new();
    for seg in combined.split('/') {
        match seg {
            "" | "." => {}
            ".." => {
                parts.pop();
            }
            s => parts.push(s),
        }
    }
    parts.join("/")
}

fn dir_of(path: &str) -> &str {
    path.rsplit_once('/').map(|(d, _)| d).unwrap_or("")
}

fn attr_val(e: &BytesStart<'_>, wanted_local: &str) -> Option<String> {
    for attr in e.html_attributes().flatten() {
        let local_name = attr.key.local_name();
        let key = std::str::from_utf8(local_name.as_ref()).ok()?;
        if key.eq_ignore_ascii_case(wanted_local) {
            return attr.unescape_value().ok().map(|c| c.into_owned());
        }
    }
    None
}

fn attr_val_any_prefix(e: &BytesStart<'_>, wanted_local: &str) -> Option<String> {
    for attr in e.html_attributes().flatten() {
        let local_name = attr.key.local_name();
        let local = std::str::from_utf8(local_name.as_ref()).unwrap_or("");
        let full = std::str::from_utf8(attr.key.as_ref()).unwrap_or("");
        if local.eq_ignore_ascii_case(wanted_local) || full.eq_ignore_ascii_case(wanted_local) {
            return attr.unescape_value().ok().map(|c| c.into_owned());
        }
    }
    None
}

fn parse_container_rootfile(xml: &str) -> ReaderResult<String> {
    let mut reader = Reader::from_str(xml);
    reader.config_mut().trim_text(true);
    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) | Ok(Event::Empty(e)) => {
                if e.local_name().as_ref().eq_ignore_ascii_case(b"rootfile") {
                    if let Some(path) = attr_val(&e, "full-path") {
                        return Ok(normalize_zip_path("", &path));
                    }
                }
            }
            Ok(Event::Eof) => break,
            Err(e) => {
                return Err(ReaderError::InvalidFormat(format!(
                    "EPUB container.xml parse error: {e}"
                )));
            }
            _ => {}
        }
    }
    Err(ReaderError::InvalidFormat(
        "EPUB container.xml missing rootfile".to_string(),
    ))
}

struct ParsedOpf {
    title: Option<String>,
    creators: Vec<String>,
    language: Option<String>,
    description: Option<String>,
    meta_cover_id: Option<String>,
    manifest: HashMap<String, ManifestEntry>,
    manifest_mime_by_path: HashMap<String, String>,
    manifest_order: Vec<String>,
    spine_ids: Vec<String>,
    spine_toc_id: Option<String>,
}

fn record_manifest_mime(map: &mut HashMap<String, String>, href: &str, media_type: &str) {
    let clean_mime = media_type
        .split(';')
        .next()
        .unwrap_or("")
        .trim()
        .to_ascii_lowercase();
    if clean_mime.is_empty() || clean_mime == "application/octet-stream" {
        return;
    }
    let href_ci = href.to_ascii_lowercase();
    let decoded_ci = percent_decode_str(href)
        .decode_utf8_lossy()
        .to_ascii_lowercase();
    map.entry(href_ci).or_insert_with(|| clean_mime.clone());
    map.entry(decoded_ci).or_insert(clean_mime);
}

fn parse_opf(xml: &str, opf_dir: &str) -> ReaderResult<ParsedOpf> {
    let mut reader = Reader::from_str(xml);
    reader.config_mut().trim_text(false);

    let mut out = ParsedOpf {
        title: None,
        creators: Vec::new(),
        language: None,
        description: None,
        meta_cover_id: None,
        manifest: HashMap::new(),
        manifest_mime_by_path: HashMap::new(),
        manifest_order: Vec::new(),
        spine_ids: Vec::new(),
        spine_toc_id: None,
    };

    let mut active_tag: Option<String> = None;
    let mut active_text = String::new();
    let mut meta_cover_property = false;

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => {
                let local = String::from_utf8_lossy(e.local_name().as_ref()).to_ascii_lowercase();
                match local.as_str() {
                    "title" | "creator" | "language" | "description" => {
                        active_tag = Some(local);
                        active_text.clear();
                    }
                    "meta" => {
                        let name = attr_val(&e, "name").unwrap_or_default();
                        if name.eq_ignore_ascii_case("cover") {
                            if let Some(content) = attr_val(&e, "content") {
                                if !content.trim().is_empty() {
                                    out.meta_cover_id = Some(content.trim().to_string());
                                }
                            }
                        } else if attr_val(&e, "property")
                            .as_deref()
                            .is_some_and(|p| p.eq_ignore_ascii_case("cover-image"))
                        {
                            meta_cover_property = true;
                            active_tag = Some("meta".to_string());
                            active_text.clear();
                        }
                    }
                    "spine" => {
                        if let Some(toc_id) = attr_val(&e, "toc") {
                            out.spine_toc_id = Some(toc_id);
                        }
                    }
                    "item" => {
                        if let (Some(id), Some(href)) = (attr_val(&e, "id"), attr_val(&e, "href")) {
                            let norm_href = normalize_zip_path(opf_dir, &href);
                            let media_type = attr_val(&e, "media-type").unwrap_or_default();
                            record_manifest_mime(
                                &mut out.manifest_mime_by_path,
                                &norm_href,
                                &media_type,
                            );
                            let entry = ManifestEntry {
                                href: norm_href,
                                media_type,
                                properties: attr_val(&e, "properties").unwrap_or_default(),
                            };
                            out.manifest_order.push(id.clone());
                            out.manifest.insert(id, entry);
                        }
                    }
                    "itemref" => {
                        if let Some(idref) = attr_val(&e, "idref") {
                            out.spine_ids.push(idref);
                        }
                    }
                    _ => {}
                }
            }
            Ok(Event::Empty(e)) => {
                let local = String::from_utf8_lossy(e.local_name().as_ref()).to_ascii_lowercase();
                match local.as_str() {
                    "meta" => {
                        let name = attr_val(&e, "name").unwrap_or_default();
                        if name.eq_ignore_ascii_case("cover") {
                            if let Some(content) = attr_val(&e, "content") {
                                if !content.trim().is_empty() {
                                    out.meta_cover_id = Some(content.trim().to_string());
                                }
                            }
                        }
                    }
                    "item" => {
                        if let (Some(id), Some(href)) = (attr_val(&e, "id"), attr_val(&e, "href")) {
                            let norm_href = normalize_zip_path(opf_dir, &href);
                            let media_type = attr_val(&e, "media-type").unwrap_or_default();
                            record_manifest_mime(
                                &mut out.manifest_mime_by_path,
                                &norm_href,
                                &media_type,
                            );
                            let entry = ManifestEntry {
                                href: norm_href,
                                media_type,
                                properties: attr_val(&e, "properties").unwrap_or_default(),
                            };
                            out.manifest_order.push(id.clone());
                            out.manifest.insert(id, entry);
                        }
                    }
                    "itemref" => {
                        if let Some(idref) = attr_val(&e, "idref") {
                            out.spine_ids.push(idref);
                        }
                    }
                    _ => {}
                }
            }
            Ok(Event::Text(e)) => {
                if active_tag.is_some() {
                    if let Ok(t) = e.unescape() {
                        active_text.push_str(t.as_ref());
                    }
                }
            }
            Ok(Event::CData(e)) => {
                if active_tag.is_some() {
                    active_text.push_str(&String::from_utf8_lossy(e.as_ref()));
                }
            }
            Ok(Event::End(e)) => {
                let local = String::from_utf8_lossy(e.local_name().as_ref()).to_ascii_lowercase();
                if active_tag.as_deref() == Some(local.as_str()) {
                    let val = active_text.trim().to_string();
                    if !val.is_empty() {
                        match local.as_str() {
                            "title" if out.title.is_none() => out.title = Some(val),
                            "creator" => out.creators.push(val),
                            "language" if out.language.is_none() => out.language = Some(val),
                            "description" if out.description.is_none() => {
                                out.description = clean_description_text(&val);
                            }
                            "meta" if meta_cover_property => {
                                out.meta_cover_id = Some(val);
                            }
                            _ => {}
                        }
                    }
                    active_tag = None;
                    active_text.clear();
                    meta_cover_property = false;
                }
            }
            Ok(Event::Eof) => break,
            Err(e) => {
                return Err(ReaderError::InvalidFormat(format!(
                    "EPUB OPF parse error: {e}"
                )));
            }
            _ => {}
        }
    }

    Ok(out)
}

fn clean_description_text(raw: &str) -> Option<String> {
    let mut normalized = raw.replace("\r\n", "\n").replace('\r', "\n");
    for pat in [
        "<br/>", "<br />", "<br>", "<BR/>", "<BR />", "<BR>", "</p>", "</P>", "</div>", "</DIV>",
        "</li>", "</LI>",
    ] {
        normalized = normalized.replace(pat, "\n");
    }
    let mut plain = String::with_capacity(normalized.len());
    let mut in_tag = false;
    for ch in normalized.chars() {
        match ch {
            '<' => in_tag = true,
            '>' => in_tag = false,
            _ if !in_tag => plain.push(ch),
            _ => {}
        }
    }
    let unescaped = plain
        .replace("&nbsp;", " ")
        .replace("&amp;", "&")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&apos;", "'")
        .replace("&#39;", "'");
    let mut lines: Vec<&str> = Vec::new();
    let mut prev_blank = false;
    for line in unescaped.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            if !lines.is_empty() && !prev_blank {
                lines.push("");
                prev_blank = true;
            }
        } else {
            lines.push(trimmed);
            prev_blank = false;
        }
    }
    while lines.last().is_some_and(|l| l.is_empty()) {
        lines.pop();
    }
    let out = lines.join("\n").trim().to_string();
    if out.is_empty() {
        None
    } else {
        Some(out)
    }
}

fn resolve_toc_href(doc_dir: &str, raw_href: &str) -> String {
    let trimmed = raw_href.trim();
    if let Some((path_part, frag)) = trimmed.split_once('#') {
        let clean = normalize_zip_path(doc_dir, path_part);
        format!("{clean}#{frag}")
    } else {
        normalize_zip_path(doc_dir, trimmed)
    }
}

fn parse_nav_toc(xml: &str, nav_dir: &str) -> Vec<TocItem> {
    let mut reader = Reader::from_str(xml);
    reader.config_mut().trim_text(false);

    let mut candidates: Vec<(bool, Vec<TocItem>)> = Vec::new();
    let mut in_nav = false;
    let mut is_toc_nav = false;
    let mut nav_depth = 0usize;
    let mut ol_depth = 0usize;
    let mut in_anchor = false;
    let mut anchor_href = String::new();
    let mut anchor_text = String::new();
    let mut current_items: Vec<TocItem> = Vec::new();

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => {
                let local = String::from_utf8_lossy(e.local_name().as_ref()).to_ascii_lowercase();
                if local == "nav" {
                    if !in_nav {
                        in_nav = true;
                        nav_depth = 1;
                        ol_depth = 0;
                        current_items.clear();
                        let epub_type = attr_val_any_prefix(&e, "type").unwrap_or_default();
                        let role = attr_val(&e, "role").unwrap_or_default();
                        is_toc_nav = epub_type.split_whitespace().any(|t| t == "toc")
                            || role.eq_ignore_ascii_case("doc-toc");
                    } else {
                        nav_depth += 1;
                    }
                } else if in_nav {
                    if local == "ol" {
                        ol_depth += 1;
                    } else if local == "a" && ol_depth > 0 {
                        in_anchor = true;
                        anchor_href = attr_val(&e, "href").unwrap_or_default();
                        anchor_text.clear();
                    }
                }
            }
            Ok(Event::Text(e)) if in_anchor => {
                if let Ok(t) = e.unescape() {
                    anchor_text.push_str(t.as_ref());
                }
            }
            Ok(Event::End(e)) => {
                let local = String::from_utf8_lossy(e.local_name().as_ref()).to_ascii_lowercase();
                if in_anchor && local == "a" {
                    let title = collapse_ws(&anchor_text);
                    let href = resolve_toc_href(nav_dir, &anchor_href);
                    if !title.is_empty() && !href.is_empty() {
                        let idx = current_items.len() as u32;
                        let level = ol_depth.saturating_sub(1).min(4) as u8;
                        current_items.push(TocItem {
                            index: idx,
                            title,
                            href,
                            level,
                            page: None,
                        });
                    }
                    in_anchor = false;
                } else if in_nav && local == "ol" {
                    ol_depth = ol_depth.saturating_sub(1);
                } else if in_nav && local == "nav" {
                    nav_depth = nav_depth.saturating_sub(1);
                    if nav_depth == 0 {
                        in_nav = false;
                        if !current_items.is_empty() {
                            candidates.push((is_toc_nav, std::mem::take(&mut current_items)));
                        }
                    }
                }
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }

    if let Some((_, items)) = candidates.iter().find(|(toc, _)| *toc) {
        return items.clone();
    }
    candidates
        .into_iter()
        .next()
        .map(|(_, items)| items)
        .unwrap_or_default()
}

fn parse_ncx_toc(xml: &str, ncx_dir: &str) -> Vec<TocItem> {
    let mut reader = Reader::from_str(xml);
    reader.config_mut().trim_text(false);

    struct PendingPoint {
        level: u8,
        title: String,
        href: String,
        emitted: bool,
    }

    let mut stack: Vec<PendingPoint> = Vec::new();
    let mut out: Vec<TocItem> = Vec::new();
    let mut in_text = false;
    let mut buf_text = String::new();

    let flush_top = |stack: &mut Vec<PendingPoint>, out: &mut Vec<TocItem>| {
        if let Some(top) = stack.last_mut() {
            if !top.emitted && !top.title.is_empty() && !top.href.is_empty() {
                let idx = out.len() as u32;
                out.push(TocItem {
                    index: idx,
                    title: top.title.clone(),
                    href: top.href.clone(),
                    level: top.level,
                    page: None,
                });
                top.emitted = true;
            }
        }
    };

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => {
                let local = String::from_utf8_lossy(e.local_name().as_ref()).to_ascii_lowercase();
                if local == "navpoint" {
                    flush_top(&mut stack, &mut out);
                    let level = stack.len().min(4) as u8;
                    stack.push(PendingPoint {
                        level,
                        title: String::new(),
                        href: String::new(),
                        emitted: false,
                    });
                } else if local == "text" && !stack.is_empty() {
                    in_text = true;
                    buf_text.clear();
                } else if local == "content" && !stack.is_empty() {
                    if let Some(src) = attr_val(&e, "src") {
                        if let Some(top) = stack.last_mut() {
                            top.href = resolve_toc_href(ncx_dir, &src);
                        }
                    }
                }
            }
            Ok(Event::Empty(e)) => {
                let local = String::from_utf8_lossy(e.local_name().as_ref()).to_ascii_lowercase();
                if local == "content" && !stack.is_empty() {
                    if let Some(src) = attr_val(&e, "src") {
                        if let Some(top) = stack.last_mut() {
                            top.href = resolve_toc_href(ncx_dir, &src);
                        }
                    }
                }
            }
            Ok(Event::Text(e)) if in_text => {
                if let Ok(t) = e.unescape() {
                    buf_text.push_str(t.as_ref());
                }
            }
            Ok(Event::End(e)) => {
                let local = String::from_utf8_lossy(e.local_name().as_ref()).to_ascii_lowercase();
                if local == "text" && in_text {
                    if let Some(top) = stack.last_mut() {
                        if top.title.is_empty() {
                            top.title = collapse_ws(&buf_text);
                        }
                    }
                    in_text = false;
                } else if local == "navpoint" {
                    flush_top(&mut stack, &mut out);
                    stack.pop();
                }
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }

    out
}

fn find_cover_href(opf: &ParsedOpf) -> Option<String> {
    for id in &opf.manifest_order {
        if let Some(item) = opf.manifest.get(id) {
            if item
                .properties
                .split_whitespace()
                .any(|p| p == "cover-image")
            {
                return Some(item.href.clone());
            }
        }
    }
    if let Some(ref cover_id) = opf.meta_cover_id {
        if let Some(item) = opf.manifest.get(cover_id) {
            if item.media_type.starts_with("image/") {
                return Some(item.href.clone());
            }
        }
    }
    for id in &opf.manifest_order {
        if let Some(item) = opf.manifest.get(id) {
            if item.media_type.starts_with("image/")
                && (id.to_ascii_lowercase().contains("cover")
                    || item.href.to_ascii_lowercase().contains("cover"))
            {
                return Some(item.href.clone());
            }
        }
    }
    None
}

fn build_spine(opf: &ParsedOpf) -> Vec<EpubSpineItem> {
    opf.spine_ids
        .iter()
        .filter_map(|idref| opf.manifest.get(idref).map(|entry| (idref, entry)))
        .enumerate()
        .map(|(i, (idref, entry))| EpubSpineItem {
            index: i as u32,
            idref: idref.clone(),
            href: entry.href.clone(),
            media_type: entry.media_type.clone(),
        })
        .collect()
}

pub fn read_epub_toc(path: &Path) -> ReaderResult<Vec<TocItem>> {
    with_cached_epub(path, |cached| Ok(cached.ensure_toc()?.to_vec()))
}

pub fn read_epub_spine(path: &Path) -> ReaderResult<Vec<EpubSpineItem>> {
    with_cached_epub(path, |cached| Ok(cached.ensure_spine()?.to_vec()))
}

pub fn inspect_epub(path: &Path, fallback_filename: &str) -> ReaderResult<EpubMetadata> {
    with_cached_epub(path, |cached| {
        let spine = cached.ensure_spine()?.to_vec();
        let toc = cached.ensure_toc()?.to_vec();
        let (title, author, language, description, cover_href) = {
            let opf = cached.ensure_opf()?;
            let fallback_title = Path::new(fallback_filename)
                .file_stem()
                .and_then(|s| s.to_str())
                .unwrap_or("未命名 EPUB")
                .to_string();
            let title = opf.title.clone().unwrap_or(fallback_title);
            let author = if opf.creators.is_empty() {
                "佚名".to_string()
            } else {
                opf.creators.join(", ")
            };
            (
                title,
                author,
                opf.language.clone(),
                opf.description.clone(),
                find_cover_href(opf),
            )
        };

        let cover_bytes_jpeg = cover_href
            .and_then(|href| cached.index.read_bytes(&mut cached.archive, &href).ok())
            .and_then(|raw| image::load_from_memory(&raw).ok())
            .and_then(|img| encode_cover_jpeg(img).ok());

        Ok(EpubMetadata {
            title,
            author,
            language,
            description,
            cover_bytes_jpeg,
            spine,
            toc,
        })
    })
}

pub fn infer_mime_type(href: &str) -> &'static str {
    let clean = href.split('#').next().unwrap_or(href);
    let clean = clean.split('?').next().unwrap_or(clean);
    let ext = Path::new(clean)
        .extension()
        .and_then(|s| s.to_str())
        .map(str::to_ascii_lowercase);
    match ext.as_deref() {
        Some("xhtml") | Some("xhtm") => "application/xhtml+xml",
        Some("html") | Some("htm") => "text/html",
        Some("css") => "text/css",
        Some("js") | Some("mjs") => "application/javascript",
        Some("svg") => "image/svg+xml",
        Some("png") => "image/png",
        Some("jpg") | Some("jpeg") => "image/jpeg",
        Some("webp") => "image/webp",
        Some("gif") => "image/gif",
        Some("woff2") => "font/woff2",
        Some("woff") => "font/woff",
        Some("ttf") => "font/ttf",
        Some("otf") => "font/otf",
        Some("ncx") => "application/x-dtbncx+xml",
        _ => "application/octet-stream",
    }
}

pub fn read_epub_resource(path: &Path, href: &str) -> ReaderResult<(Vec<u8>, String)> {
    let clean = normalize_zip_path("", href);
    let (bytes, manifest_mime) = with_cached_epub(path, |cached| {
        let bytes = cached.index.read_bytes(&mut cached.archive, &clean)?;
        let mime = cached.ensure_opf().ok().and_then(|opf| {
            let clean_ci = clean.to_ascii_lowercase();
            let decoded_ci = percent_decode_str(&clean)
                .decode_utf8_lossy()
                .to_ascii_lowercase();
            opf.manifest_mime_by_path
                .get(&clean_ci)
                .or_else(|| opf.manifest_mime_by_path.get(&decoded_ci))
                .cloned()
        });
        Ok((bytes, mime))
    })?;
    let mime = manifest_mime.unwrap_or_else(|| infer_mime_type(&clean).to_string());
    Ok((bytes, mime))
}

pub fn extract_epub_spine_plain_text(path: &Path, spine_index: u32) -> ReaderResult<String> {
    let xhtml = with_cached_epub(path, |cached| {
        let href = {
            let spine = cached.ensure_spine()?;
            spine
                .get(spine_index as usize)
                .ok_or_else(|| {
                    ReaderError::NotFound(format!("spine index {spine_index} out of range"))
                })?
                .href
                .clone()
        };
        cached.index.read_text(&mut cached.archive, &href)
    })?;
    Ok(xhtml_to_plain_text(&xhtml))
}

pub fn visit_epub_spine_texts<F>(
    path: &Path,
    skip_indices: &std::collections::BTreeSet<u32>,
    mut on_section: F,
) -> ReaderResult<()>
where
    F: FnMut(u32, String) -> bool,
{
    // Open a dedicated local archive + entry index so user callbacks never run
    // while holding the global EPUB cache mutex.
    let file = File::open(path)?;
    let mut archive = ZipArchive::new(file)
        .map_err(|e| ReaderError::InvalidFormat(format!("invalid EPUB archive: {e}")))?;
    let index = EpubEntryIndex::build(&archive);
    let container_xml = index.read_text(&mut archive, "META-INF/container.xml")?;
    let opf_path = parse_container_rootfile(&container_xml)?;
    let opf_dir = dir_of(&opf_path).to_string();
    let opf_xml = index.read_text(&mut archive, &opf_path)?;
    let opf = parse_opf(&opf_xml, &opf_dir)?;
    let spine = build_spine(&opf);
    for item in &spine {
        if skip_indices.contains(&item.index) {
            continue;
        }
        if let Ok(xhtml) = index.read_text(&mut archive, &item.href) {
            if !on_section(item.index, xhtml_to_plain_text(&xhtml)) {
                break;
            }
        }
    }
    Ok(())
}

pub fn epub_spine_section_weights(path: &Path) -> ReaderResult<Vec<u64>> {
    with_cached_epub(path, |cached| Ok(cached.ensure_weights()?.to_vec()))
}

pub fn xhtml_to_plain_text(xhtml: &str) -> String {
    let mut reader = Reader::from_str(xhtml);
    reader.config_mut().trim_text(false);
    let mut skip_depth = 0usize;
    let mut raw = String::new();

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => {
                let local = String::from_utf8_lossy(e.local_name().as_ref()).to_ascii_lowercase();
                if matches!(local.as_str(), "script" | "style" | "head") {
                    skip_depth += 1;
                } else if skip_depth == 0 && is_block_boundary_tag(&local) {
                    raw.push('\n');
                }
            }
            Ok(Event::Empty(e)) => {
                let local = String::from_utf8_lossy(e.local_name().as_ref()).to_ascii_lowercase();
                if skip_depth == 0 && matches!(local.as_str(), "br" | "hr") {
                    raw.push('\n');
                }
            }
            Ok(Event::End(e)) => {
                let local = String::from_utf8_lossy(e.local_name().as_ref()).to_ascii_lowercase();
                if matches!(local.as_str(), "script" | "style" | "head") {
                    skip_depth = skip_depth.saturating_sub(1);
                } else if skip_depth == 0 && is_block_boundary_tag(&local) {
                    raw.push('\n');
                }
            }
            Ok(Event::Text(e)) if skip_depth == 0 => {
                if let Ok(t) = e.unescape() {
                    raw.push_str(t.as_ref());
                }
            }
            Ok(Event::CData(e)) if skip_depth == 0 => {
                raw.push_str(&String::from_utf8_lossy(e.as_ref()));
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }

    collapse_ws_preserve_newlines(&raw)
}

fn is_block_boundary_tag(local: &str) -> bool {
    matches!(
        local,
        "p" | "div"
            | "h1"
            | "h2"
            | "h3"
            | "h4"
            | "h5"
            | "h6"
            | "li"
            | "br"
            | "blockquote"
            | "tr"
            | "section"
            | "article"
            | "aside"
            | "dt"
            | "dd"
            | "figcaption"
    )
}

fn collapse_ws_preserve_newlines(input: &str) -> String {
    input
        .lines()
        .map(collapse_ws)
        .filter(|line| !line.is_empty())
        .collect::<Vec<_>>()
        .join("\n")
}

fn collapse_ws(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut prev_ws = false;
    for ch in input.chars() {
        if ch.is_whitespace() {
            if !prev_ws && !out.is_empty() {
                out.push(' ');
            }
            prev_ws = true;
        } else {
            out.push(ch);
            prev_ws = false;
        }
    }
    if out.ends_with(' ') {
        out.pop();
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::{DynamicImage, ImageFormat, RgbaImage};
    use std::io::Write;
    use zip::write::SimpleFileOptions;
    use zip::{CompressionMethod, ZipWriter};

    fn create_sample_epub(path: &Path) {
        let f = File::create(path).unwrap();
        let mut zip = ZipWriter::new(f);
        let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
        let deflated = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);

        zip.start_file("mimetype", stored).unwrap();
        zip.write_all(b"application/epub+zip").unwrap();

        zip.start_file("META-INF/container.xml", deflated).unwrap();
        zip.write_all(
            br#"<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>"#,
        )
        .unwrap();

        zip.start_file("OEBPS/content.opf", deflated).unwrap();
        zip.write_all(
            br#"<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Test EPUB Novel</dc:title>
    <dc:creator>Author One</dc:creator>
    <dc:creator>Author Two</dc:creator>
    <dc:language>zh-CN</dc:language>
    <dc:description>Sample description</dc:description>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="cover" href="images/cover.png" media-type="image/png" properties="cover-image"/>
    <item id="ch1" href="Text/chapter%201.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
  </spine>
</package>"#,
        )
        .unwrap();

        zip.start_file("OEBPS/nav.xhtml", deflated).unwrap();
        zip.write_all(
            br#"<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<body>
  <nav epub:type="toc">
    <ol>
      <li><a href="Text/chapter%201.xhtml">Chapter One</a>
        <ol><li><a href="Text/chapter%201.xhtml#sec1">Section 1.1</a></li></ol>
      </li>
    </ol>
  </nav>
</body>
</html>"#,
        )
        .unwrap();

        let img = RgbaImage::from_pixel(800, 600, image::Rgba([255, 127, 0, 255]));
        let mut png_bytes = Vec::new();
        DynamicImage::ImageRgba8(img)
            .write_to(&mut std::io::Cursor::new(&mut png_bytes), ImageFormat::Png)
            .unwrap();
        zip.start_file("OEBPS/images/cover.png", deflated).unwrap();
        zip.write_all(&png_bytes).unwrap();

        zip.start_file("OEBPS/Text/chapter 1.xhtml", deflated)
            .unwrap();
        zip.write_all(
            br#"<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>Ignored Head</title><style>p{color:red}</style></head>
<body>
  <h1 id="sec1">Chapter One</h1>
  <p>Hello EPUB world!</p>
</body>
</html>"#,
        )
        .unwrap();

        zip.finish().unwrap();
    }

    #[test]
    fn parses_epub_metadata_toc_cover_and_percent_decoded_resources() {
        let path =
            std::env::temp_dir().join(format!("reader-epub-test-{}.epub", std::process::id()));
        create_sample_epub(&path);

        let meta = inspect_epub(&path, "fallback.epub").unwrap();
        assert_eq!(meta.title, "Test EPUB Novel");
        assert_eq!(meta.author, "Author One, Author Two");
        assert_eq!(meta.language.as_deref(), Some("zh-CN"));
        assert_eq!(meta.spine.len(), 1);
        assert_eq!(meta.spine[0].href, "OEBPS/Text/chapter%201.xhtml");
        assert_eq!(meta.toc.len(), 2);
        assert_eq!(meta.toc[0].level, 0);
        assert_eq!(meta.toc[1].level, 1);
        assert_eq!(meta.toc[1].href, "OEBPS/Text/chapter%201.xhtml#sec1");

        let cover = meta.cover_bytes_jpeg.expect("cover should be extracted");
        let cover_img = image::load_from_memory(&cover).unwrap();
        assert!(cover_img.width() <= 512 && cover_img.height() <= 512);

        let (bytes, mime) = read_epub_resource(&path, &meta.spine[0].href).unwrap();
        assert_eq!(mime, "application/xhtml+xml");
        assert!(String::from_utf8_lossy(&bytes).contains("Hello EPUB world!"));

        let plain = extract_epub_spine_plain_text(&path, 0).unwrap();
        assert_eq!(plain, "Chapter One\nHello EPUB world!");

        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn computes_epub_spine_section_weights() {
        let path =
            std::env::temp_dir().join(format!("reader-epub-weights-{}.epub", std::process::id()));
        create_sample_epub(&path);

        let weights = epub_spine_section_weights(&path).unwrap();
        assert_eq!(weights.len(), 1);
        assert!(weights[0] > 100);

        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn xhtml_plain_text_preserves_paragraph_breaks_and_keeps_inline_text_intact() {
        let html = r##"<html><body>
            <h1>第十三章 标题</h1>
            <p>第一段话<a href="#fn1"><img src="icon.png"/></a>继续内容。</p>
            <p>第二段话<br/>换行文本。</p>
        </body></html>"##;
        let plain = xhtml_to_plain_text(html);
        assert_eq!(
            plain,
            "第十三章 标题\n第一段话继续内容。\n第二段话\n换行文本。"
        );
    }

    #[test]
    fn epub_cache_serves_toc_spine_weights_and_evicts_cleanly() {
        let path =
            std::env::temp_dir().join(format!("reader-epub-cache-{}.epub", std::process::id()));
        create_sample_epub(&path);

        let toc = read_epub_toc(&path).unwrap();
        let spine = read_epub_spine(&path).unwrap();
        let weights = epub_spine_section_weights(&path).unwrap();
        assert_eq!(toc.len(), 2);
        assert_eq!(spine.len(), 1);
        assert_eq!(weights.len(), 1);
        assert!(weights[0] > 100);

        // Case-insensitive + percent-encoded lookup via cached index.
        let (bytes, mime) = read_epub_resource(&path, "oebps/text/chapter%201.xhtml").unwrap();
        assert_eq!(mime, "application/xhtml+xml");
        assert!(String::from_utf8_lossy(&bytes).contains("Hello EPUB world!"));

        evict_epub_cache(&path);
        let _ = std::fs::remove_file(&path);
        assert!(read_epub_toc(&path).is_err());
    }

    #[test]
    fn reads_manifest_mime_for_xml_chapters_and_decodes_gbk_chapters() {
        let path =
            std::env::temp_dir().join(format!("reader-epub-mime-gbk-{}.epub", std::process::id()));
        {
            let f = std::fs::File::create(&path).unwrap();
            let mut zip = ZipWriter::new(f);
            let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
            let deflated =
                SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);

            zip.start_file("mimetype", stored).unwrap();
            zip.write_all(b"application/epub+zip").unwrap();

            zip.start_file("META-INF/container.xml", deflated).unwrap();
            zip.write_all(
                br#"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#,
            )
            .unwrap();

            zip.start_file("OEBPS/content.opf", deflated).unwrap();
            zip.write_all(
                br#"<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Legacy EPUB</dc:title>
    <dc:creator>Tester</dc:creator>
  </metadata>
  <manifest>
    <item id="ch1" href="Text/ch1.xml" media-type="application/xhtml+xml; charset=gbk"/>
  </manifest>
  <spine><itemref idref="ch1"/></spine>
</package>"#,
            )
            .unwrap();

            zip.start_file("OEBPS/Text/ch1.xml", deflated).unwrap();
            let gbk_chapter = "<?xml version=\"1.0\" encoding=\"gbk\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title/></head><body><p>中文测试章节</p></body></html>";
            let (gbk_bytes, _, _) = encoding_rs::GBK.encode(gbk_chapter);
            zip.write_all(&gbk_bytes).unwrap();
            zip.finish().unwrap();
        }

        let (_bytes, mime) = read_epub_resource(&path, "OEBPS/Text/ch1.xml").unwrap();
        assert_eq!(mime, "application/xhtml+xml");

        let plain = extract_epub_spine_plain_text(&path, 0).unwrap();
        assert_eq!(plain, "中文测试章节");

        evict_epub_cache(&path);
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn central_directory_index_reports_accurate_spine_weights_and_resolves_paths() {
        let path = std::env::temp_dir().join(format!(
            "reader-epub-cd-weights-{}.epub",
            std::process::id()
        ));
        {
            let f = std::fs::File::create(&path).unwrap();
            let mut zip = ZipWriter::new(f);
            let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
            let deflated =
                SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);

            zip.start_file("mimetype", stored).unwrap();
            zip.write_all(b"application/epub+zip").unwrap();

            zip.start_file("META-INF/container.xml", deflated).unwrap();
            zip.write_all(
                br#"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#,
            )
            .unwrap();

            zip.start_file("OEBPS/content.opf", deflated).unwrap();
            zip.write_all(
                br#"<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Multi Chapter EPUB</dc:title>
    <dc:creator>Tester</dc:creator>
  </metadata>
  <manifest>
    <item id="ch1" href="Text/ch%201.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="Text/ch2.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
    <itemref idref="ch2"/>
  </spine>
</package>"#,
            )
            .unwrap();

            let short_ch = b"<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>Short chapter.</p></body></html>";
            let long_para = "这是一段用于测试压缩与精确字节权重的长文本。".repeat(200);
            let long_ch = format!(
                "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>{long_para}</p></body></html>"
            );

            zip.start_file("OEBPS/Text/ch 1.xhtml", deflated).unwrap();
            zip.write_all(short_ch).unwrap();

            zip.start_file("OEBPS/Text/ch2.xhtml", deflated).unwrap();
            zip.write_all(long_ch.as_bytes()).unwrap();
            zip.finish().unwrap();

            let spine = read_epub_spine(&path).unwrap();
            assert_eq!(spine.len(), 2);

            let weights = epub_spine_section_weights(&path).unwrap();
            assert_eq!(weights.len(), 2);
            assert_eq!(weights[0], short_ch.len() as u64);
            assert_eq!(weights[1], long_ch.len() as u64);
            assert!(weights[1] > weights[0] * 10);

            let (bytes_ci, _) = read_epub_resource(&path, "oebps/text/ch%201.xhtml").unwrap();
            assert_eq!(bytes_ci, short_ch);
        }

        evict_epub_cache(&path);
        let _ = std::fs::remove_file(&path);
    }
}
