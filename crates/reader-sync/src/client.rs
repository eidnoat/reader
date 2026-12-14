//! Minimal blocking WebDAV client (PROPFIND / GET / PUT / MKCOL / DELETE).

use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::sync::atomic::{AtomicU8, Ordering};
use std::sync::Mutex;
use std::time::Duration;

use percent_encoding::{percent_decode_str, utf8_percent_encode, AsciiSet, NON_ALPHANUMERIC};
use quick_xml::events::Event;
use quick_xml::Reader;
use reader_model::{ReaderError, ReaderResult, WebDavConfig, WebDavEntry};
use reqwest::blocking::{Body, Client, RequestBuilder};
use reqwest::header::{ETAG, IF_NONE_MATCH};
use reqwest::{Method, StatusCode};

use crate::ConditionalGet;

const SEGMENT: &AsciiSet = &NON_ALPHANUMERIC
    .remove(b'-')
    .remove(b'_')
    .remove(b'.')
    .remove(b'~');

pub struct WebDavClient {
    http: Client,
    base: String,
    base_path: String,
    username: String,
    password: String,
    ensured_dirs: Mutex<HashSet<String>>,
    /// 0 = unknown, 1 = Depth: infinity supported, 2 = unsupported (fall back to per-book GET).
    depth_infinity_supported: AtomicU8,
}

fn net(e: impl std::fmt::Display) -> ReaderError {
    ReaderError::Network(e.to_string())
}

impl WebDavClient {
    pub fn new(cfg: &WebDavConfig) -> ReaderResult<Self> {
        let raw = cfg.server_url.trim().trim_end_matches('/').to_string();
        let parsed = url::Url::parse(&raw)
            .map_err(|e| ReaderError::Network(format!("invalid server url: {e}")))?;
        let base_path = parsed.path().trim_end_matches('/').to_string();
        let http = Client::builder()
            .timeout(Duration::from_secs(1800))
            .connect_timeout(Duration::from_secs(20))
            .tcp_keepalive(Some(Duration::from_secs(30)))
            .pool_max_idle_per_host(8)
            .pool_idle_timeout(Duration::from_secs(90))
            .http2_adaptive_window(true)
            .build()
            .map_err(net)?;
        Ok(Self {
            http,
            base: raw,
            base_path,
            username: cfg.username.clone(),
            password: cfg.password.clone(),
            ensured_dirs: Mutex::new(HashSet::new()),
            depth_infinity_supported: AtomicU8::new(0),
        })
    }

    fn url_for(&self, path: &str) -> String {
        let encoded: Vec<String> = path
            .split('/')
            .filter(|s| !s.is_empty())
            .map(|s| utf8_percent_encode(s, SEGMENT).to_string())
            .collect();
        if encoded.is_empty() {
            format!("{}/", self.base)
        } else {
            format!("{}/{}", self.base, encoded.join("/"))
        }
    }

    fn req(&self, method: &str, path: &str) -> RequestBuilder {
        let m = Method::from_bytes(method.as_bytes()).unwrap_or(Method::GET);
        self.http
            .request(m, self.url_for(path))
            .basic_auth(&self.username, Some(&self.password))
    }

    fn meta_req(&self, method: &str, path: &str) -> RequestBuilder {
        self.req(method, path).timeout(Duration::from_secs(30))
    }

    fn check(status: StatusCode, what: &str) -> ReaderResult<()> {
        if status.is_success() {
            return Ok(());
        }
        match status {
            StatusCode::UNAUTHORIZED | StatusCode::FORBIDDEN => {
                Err(ReaderError::Auth(format!("{what}: HTTP {status}")))
            }
            StatusCode::NOT_FOUND => Err(ReaderError::NotFound(what.to_string())),
            _ => Err(ReaderError::Network(format!("{what}: HTTP {status}"))),
        }
    }

    pub fn test_connection(&self, root_path: &str) -> ReaderResult<()> {
        let target = crate::normalize_root_path(root_path);
        match self.list(&target) {
            Ok(_) => Ok(()),
            Err(ReaderError::NotFound(_)) if target != "/" => self.list("/").map(|_| ()),
            Err(err) => Err(err),
        }
    }

    pub fn get_if_none_match(
        &self,
        path: &str,
        etag: Option<&str>,
    ) -> ReaderResult<ConditionalGet> {
        let resp = crate::retry::send_with_retry(|| {
            let mut req = self.meta_req("GET", path);
            if let Some(tag) = etag.filter(|s| !s.trim().is_empty()) {
                req = req.header(IF_NONE_MATCH, tag);
            }
            req.send()
        })
        .map_err(net)?;
        if resp.status() == StatusCode::NOT_MODIFIED {
            self.mark_ancestors_ensured(path);
            return Ok(ConditionalGet::NotModified);
        }
        if resp.status() == StatusCode::NOT_FOUND {
            return Ok(ConditionalGet::NotFound);
        }
        Self::check(resp.status(), &format!("GET {path}"))?;
        self.mark_ancestors_ensured(path);
        let resp_etag = resp
            .headers()
            .get(ETAG)
            .and_then(|v| v.to_str().ok())
            .map(|s| s.to_string());
        Ok(ConditionalGet::Found {
            bytes: resp.bytes().map_err(net)?.to_vec(),
            etag: resp_etag,
        })
    }

    pub fn get_opt(&self, path: &str) -> ReaderResult<Option<Vec<u8>>> {
        match self.get_if_none_match(path, None)? {
            ConditionalGet::Found { bytes, .. } => Ok(Some(bytes)),
            ConditionalGet::NotFound | ConditionalGet::NotModified => Ok(None),
        }
    }

    pub fn get(&self, path: &str) -> ReaderResult<Vec<u8>> {
        self.get_opt(path)?
            .ok_or_else(|| ReaderError::NotFound(path.to_string()))
    }

    pub fn get_with_progress<F>(&self, path: &str, on_progress: F) -> ReaderResult<Vec<u8>>
    where
        F: FnMut(u64, Option<u64>),
    {
        let cancel = std::sync::atomic::AtomicBool::new(false);
        self.get_with_progress_cancellable(path, &cancel, on_progress)
    }

    pub fn get_with_progress_cancellable<F>(
        &self,
        path: &str,
        cancel: &std::sync::atomic::AtomicBool,
        on_progress: F,
    ) -> ReaderResult<Vec<u8>>
    where
        F: FnMut(u64, Option<u64>),
    {
        let mut out = Vec::new();
        self.get_to_writer_with_progress_cancellable(path, &mut out, cancel, on_progress)?;
        Ok(out)
    }

    pub(crate) fn get_range_response_streaming(
        &self,
        path: &str,
        offset: u64,
    ) -> ReaderResult<reqwest::blocking::Response> {
        if offset > 0 {
            let range_val = format!("bytes={offset}-");
            crate::retry::send_with_retry(|| {
                self.req("GET", path)
                    .header(reqwest::header::RANGE, &range_val)
                    .send()
            })
            .map_err(net)
        } else {
            crate::retry::send_with_retry(|| self.req("GET", path).send()).map_err(net)
        }
    }

    pub fn get_to_writer_with_progress_cancellable<W: std::io::Write, F>(
        &self,
        path: &str,
        writer: &mut W,
        cancel: &std::sync::atomic::AtomicBool,
        mut on_progress: F,
    ) -> ReaderResult<()>
    where
        F: FnMut(u64, Option<u64>),
    {
        use std::io::Read;
        use std::sync::atomic::Ordering;
        if cancel.load(Ordering::Relaxed) {
            return Err(ReaderError::Cancelled);
        }
        let mut resp =
            crate::retry::send_with_retry(|| self.req("GET", path).send()).map_err(net)?;
        if resp.status() == StatusCode::NOT_FOUND {
            return Err(ReaderError::NotFound(path.to_string()));
        }
        Self::check(resp.status(), &format!("GET {path}"))?;
        let total = resp.content_length();
        let mut buf = [0u8; 32 * 1024];
        let mut downloaded: u64 = 0;
        let mut last_reported: u64 = 0;
        on_progress(0, total);
        loop {
            if cancel.load(Ordering::Relaxed) {
                return Err(ReaderError::Cancelled);
            }
            let n = resp.read(&mut buf).map_err(net)?;
            if n == 0 {
                break;
            }
            writer.write_all(&buf[..n])?;
            downloaded += n as u64;
            if downloaded.saturating_sub(last_reported) >= 64 * 1024 {
                last_reported = downloaded;
                on_progress(downloaded, total);
            }
        }
        writer.flush()?;
        on_progress(downloaded, total.or(Some(downloaded)));
        Ok(())
    }

    pub fn put_with_etag(&self, path: &str, body: Vec<u8>) -> ReaderResult<Option<String>> {
        let parent = path
            .rsplit_once('/')
            .map(|(p, _)| p)
            .unwrap_or("")
            .trim_end_matches('/');
        let resp =
            crate::retry::send_with_retry(|| self.meta_req("PUT", path).body(body.clone()).send())
                .map_err(net)?;
        let status = resp.status();
        if !parent.is_empty() && (status == StatusCode::NOT_FOUND || status == StatusCode::CONFLICT)
        {
            self.mkcol_all(parent)?;
            let retry = crate::retry::send_with_retry(|| {
                self.meta_req("PUT", path).body(body.clone()).send()
            })
            .map_err(net)?;
            Self::check(retry.status(), &format!("PUT {path}"))?;
            self.mark_ancestors_ensured(path);
            return Ok(retry
                .headers()
                .get(ETAG)
                .and_then(|v| v.to_str().ok())
                .map(|s| s.to_string()));
        }
        Self::check(status, &format!("PUT {path}"))?;
        self.mark_ancestors_ensured(path);
        Ok(resp
            .headers()
            .get(ETAG)
            .and_then(|v| v.to_str().ok())
            .map(|s| s.to_string()))
    }

    pub fn put_file(&self, path: &str, file_path: &Path) -> ReaderResult<()> {
        if let Some((parent, _)) = path.rsplit_once('/') {
            let parent = parent.trim_end_matches('/');
            if !parent.is_empty() {
                self.mkcol_all(parent)?;
            }
        }
        let resp = match crate::retry::send_with_retry_fallible(|| {
            let file =
                std::fs::File::open(file_path).map_err(crate::retry::RetryAttemptError::Other)?;
            self.req("PUT", path)
                .body(Body::from(file))
                .send()
                .map_err(crate::retry::RetryAttemptError::Http)
        }) {
            Ok(r) => r,
            Err(crate::retry::RetryAttemptError::Http(e)) => return Err(net(e)),
            Err(crate::retry::RetryAttemptError::Other(e)) => return Err(e.into()),
        };
        Self::check(resp.status(), &format!("PUT {path}"))?;
        self.mark_ancestors_ensured(path);
        Ok(())
    }

    pub fn put(&self, path: &str, body: Vec<u8>) -> ReaderResult<()> {
        self.put_with_etag(path, body).map(|_| ())
    }

    pub fn delete(&self, path: &str) -> ReaderResult<()> {
        let resp =
            crate::retry::send_with_retry(|| self.meta_req("DELETE", path).send()).map_err(net)?;
        if resp.status() == StatusCode::NOT_FOUND {
            return Ok(());
        }
        Self::check(resp.status(), &format!("DELETE {path}"))
    }

    pub fn delete_dir_best_effort(&self, dir_path: &str) {
        if let Ok(mut ensured) = self.ensured_dirs.lock() {
            let trimmed = dir_path.trim_end_matches('/');
            ensured.retain(|d| d != trimmed && !d.starts_with(&format!("{trimmed}/")));
        }
        let dir_url_no_slash = self.url_for(dir_path);
        let dir_url_slash = if dir_url_no_slash.ends_with('/') {
            dir_url_no_slash.clone()
        } else {
            format!("{dir_url_no_slash}/")
        };
        for url in [dir_url_slash, dir_url_no_slash] {
            if let Ok(resp) = crate::retry::send_with_retry(|| {
                self.http
                    .request(Method::DELETE, &url)
                    .timeout(Duration::from_secs(30))
                    .basic_auth(&self.username, Some(&self.password))
                    .send()
            }) {
                let st = resp.status();
                if st.is_success() || st == StatusCode::NOT_FOUND {
                    break;
                }
            }
        }
    }

    fn mark_dir_and_ancestors_ensured(&self, dir_path: &str) {
        let trimmed = trim_slashes(dir_path);
        if trimmed.is_empty() {
            return;
        }
        if let Ok(mut g) = self.ensured_dirs.lock() {
            let mut acc = String::new();
            for seg in trimmed.split('/').filter(|s| !s.is_empty()) {
                acc.push('/');
                acc.push_str(seg);
                g.insert(acc.clone());
            }
        }
    }

    fn mark_ancestors_ensured(&self, file_path: &str) {
        if let Some((parent, _)) = file_path.rsplit_once('/') {
            self.mark_dir_and_ancestors_ensured(parent);
        }
    }

    /// Create every missing directory along `path` (optimistic 1-RTT leaf MKCOL with 409/404
    /// ancestor fallback and prefix caching).
    pub fn mkcol_all(&self, path: &str) -> ReaderResult<()> {
        let normalized = format!("/{}", trim_slashes(path));
        if normalized == "/" {
            return Ok(());
        }
        if let Ok(ensured) = self.ensured_dirs.lock() {
            if ensured.contains(&normalized) {
                return Ok(());
            }
        }

        let leaf_resp =
            crate::retry::send_with_retry(|| self.meta_req("MKCOL", &normalized).send())
                .map_err(net)?;
        let leaf_st = leaf_resp.status();
        // 405 / 301 = already exists on most servers.
        if leaf_st.is_success()
            || leaf_st == StatusCode::METHOD_NOT_ALLOWED
            || leaf_st.is_redirection()
        {
            self.mark_dir_and_ancestors_ensured(&normalized);
            return Ok(());
        }
        if leaf_st != StatusCode::CONFLICT && leaf_st != StatusCode::NOT_FOUND {
            return Self::check(leaf_st, &format!("MKCOL {normalized}"));
        }

        let mut acc = String::new();
        for seg in path.split('/').filter(|s| !s.is_empty()) {
            acc.push('/');
            acc.push_str(seg);
            let already = self
                .ensured_dirs
                .lock()
                .map(|g| g.contains(&acc))
                .unwrap_or(false);
            if already {
                continue;
            }
            let resp = crate::retry::send_with_retry(|| self.meta_req("MKCOL", &acc).send())
                .map_err(net)?;
            let st = resp.status();
            if st.is_success() || st == StatusCode::METHOD_NOT_ALLOWED || st.is_redirection() {
                if let Ok(mut g) = self.ensured_dirs.lock() {
                    g.insert(acc.clone());
                }
                continue;
            }
            Self::check(st, &format!("MKCOL {acc}"))?;
        }
        Ok(())
    }

    /// List direct children of `path` (directories first, then by name).
    pub fn list(&self, path: &str) -> ReaderResult<Vec<WebDavEntry>> {
        let body = r#"<?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/><d:getlastmodified/></d:prop></d:propfind>"#;
        let resp = crate::retry::send_with_retry(|| {
            self.meta_req("PROPFIND", path)
                .header("Depth", "1")
                .header("Content-Type", "application/xml")
                .body(body)
                .send()
        })
        .map_err(net)?;
        let status = resp.status();
        if status != StatusCode::MULTI_STATUS && !status.is_success() {
            Self::check(status, &format!("PROPFIND {path}"))?;
        }
        let text = resp.text().map_err(net)?;
        let mut entries = self.parse_multistatus(&text)?;
        let me = trim_slashes(path);
        entries.retain(|e| trim_slashes(&e.path) != me);
        entries.sort_by(|a, b| {
            b.is_directory
                .cmp(&a.is_directory)
                .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
        });
        Ok(entries)
    }

    /// Probe `PROPFIND Depth: infinity` under `books_dir_path` to fetch `<book_id> -> Option<etag>`
    /// for all `state.json` files in one round-trip. Falls back cleanly (`Ok(None)`) and caches
    /// unsupported servers (e.g. 403 or silent Depth-1 clamp).
    pub fn list_book_state_etags(
        &self,
        books_dir_path: &str,
    ) -> ReaderResult<Option<HashMap<String, Option<String>>>> {
        if self.depth_infinity_supported.load(Ordering::Relaxed) == 2 {
            return Ok(None);
        }
        let body = r#"<?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop><d:getetag/></d:prop></d:propfind>"#;
        let resp = crate::retry::send_with_retry(|| {
            self.meta_req("PROPFIND", books_dir_path)
                .header("Depth", "infinity")
                .header("Content-Type", "application/xml")
                .body(body)
                .send()
        })
        .map_err(net)?;
        let status = resp.status();
        if status == StatusCode::NOT_FOUND {
            return Ok(None);
        }
        if status == StatusCode::UNAUTHORIZED {
            return Err(ReaderError::Auth(format!(
                "PROPFIND {books_dir_path}: HTTP {status}"
            )));
        }
        if status != StatusCode::MULTI_STATUS && !status.is_success() {
            self.depth_infinity_supported.store(2, Ordering::Relaxed);
            return Ok(None);
        }
        let text = resp.text().map_err(net)?;
        self.parse_depth_infinity_state_etags(&text, books_dir_path)
    }

    fn parse_depth_infinity_state_etags(
        &self,
        xml: &str,
        books_dir_path: &str,
    ) -> ReaderResult<Option<HashMap<String, Option<String>>>> {
        let books_norm = {
            let t = trim_slashes(books_dir_path);
            if t.is_empty() {
                "/".to_string()
            } else {
                format!("/{t}")
            }
        };
        let books_prefix = if books_norm == "/" {
            "/".to_string()
        } else {
            format!("{books_norm}/")
        };

        let mut reader = Reader::from_str(xml);
        reader.config_mut().trim_text(true);
        let mut out = HashMap::new();
        let mut in_response = false;
        let mut in_propstat = false;
        let mut field = String::new();
        let mut href = String::new();
        let mut propstat_ok = true;
        let mut propstat_status = String::new();
        let mut propstat_etag = String::new();
        let mut adopted_etag: Option<String> = None;
        let mut saw_depth1_child = false;
        let mut saw_depth2_item = false;

        loop {
            match reader.read_event() {
                Ok(Event::Start(e)) => {
                    let name = String::from_utf8_lossy(e.local_name().as_ref()).to_lowercase();
                    match name.as_str() {
                        "response" => {
                            in_response = true;
                            in_propstat = false;
                            href.clear();
                            adopted_etag = None;
                        }
                        "propstat" if in_response => {
                            in_propstat = true;
                            propstat_ok = true;
                            propstat_status.clear();
                            propstat_etag.clear();
                        }
                        "href" if in_response && !in_propstat => href.clear(),
                        "status" if in_propstat => propstat_status.clear(),
                        "getetag" if in_propstat => propstat_etag.clear(),
                        _ => {}
                    }
                    field = name;
                }
                Ok(Event::Text(t)) => {
                    let value = t.unescape().map_err(net)?;
                    if in_response && !in_propstat && field == "href" {
                        href.push_str(value.as_ref());
                    } else if in_propstat {
                        match field.as_str() {
                            "status" => propstat_status.push_str(value.as_ref()),
                            "getetag" => propstat_etag.push_str(value.as_ref()),
                            _ => {}
                        }
                    }
                }
                Ok(Event::End(e)) => {
                    let name = String::from_utf8_lossy(e.local_name().as_ref()).to_lowercase();
                    if name == "status" && in_propstat {
                        let st = propstat_status.trim();
                        if !st.is_empty() && !st.contains(" 200 ") {
                            propstat_ok = false;
                        }
                    } else if name == "propstat" && in_propstat {
                        if propstat_ok && adopted_etag.is_none() {
                            let tag = propstat_etag.trim();
                            if !tag.is_empty() {
                                adopted_etag = Some(tag.to_string());
                            }
                        }
                        in_propstat = false;
                    } else if name == "response" && in_response {
                        in_response = false;
                        let norm = self.normalize_href(&href);
                        if norm != books_norm {
                            if let Some(rest) = norm.strip_prefix(&books_prefix) {
                                let rel = rest.trim_matches('/');
                                if !rel.is_empty() {
                                    if !rel.contains('/') {
                                        saw_depth1_child = true;
                                    } else {
                                        saw_depth2_item = true;
                                        if let Some(book_id) = rel.strip_suffix("/state.json") {
                                            if !book_id.is_empty() && !book_id.contains('/') {
                                                out.insert(
                                                    book_id.to_string(),
                                                    adopted_etag.take(),
                                                );
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    field.clear();
                }
                Ok(Event::Eof) => break,
                Err(e) => return Err(ReaderError::Network(format!("invalid PROPFIND xml: {e}"))),
                _ => {}
            }
        }

        if saw_depth1_child && !saw_depth2_item {
            // Server silently clamped Depth: infinity to Depth: 1.
            self.depth_infinity_supported.store(2, Ordering::Relaxed);
            return Ok(None);
        }
        self.depth_infinity_supported.store(1, Ordering::Relaxed);
        Ok(Some(out))
    }

    fn normalize_href(&self, href: &str) -> String {
        let path_part = if href.starts_with("http://") || href.starts_with("https://") {
            url::Url::parse(href)
                .map(|u| u.path().to_string())
                .unwrap_or_else(|_| href.to_string())
        } else {
            href.to_string()
        };
        let decoded = percent_decode_str(&path_part)
            .decode_utf8_lossy()
            .to_string();
        let mut p = decoded.as_str();
        if !self.base_path.is_empty() {
            let bp = percent_decode_str(&self.base_path)
                .decode_utf8_lossy()
                .to_string();
            if let Some(rest) = p.strip_prefix(bp.as_str()) {
                p = rest;
            }
        }
        let t = p.trim_matches('/');
        format!("/{t}")
    }

    fn parse_multistatus(&self, xml: &str) -> ReaderResult<Vec<WebDavEntry>> {
        let mut reader = Reader::from_str(xml);
        reader.config_mut().trim_text(true);
        let mut out = Vec::new();
        let mut cur: Option<(String, bool, Option<u64>, Option<String>)> = None;
        let mut field = String::new();
        loop {
            match reader.read_event() {
                Ok(Event::Start(e)) => {
                    let name = String::from_utf8_lossy(e.local_name().as_ref()).to_lowercase();
                    if name == "response" {
                        cur = Some((String::new(), false, None, None));
                    }
                    field = name;
                }
                Ok(Event::Empty(e)) => {
                    let name = String::from_utf8_lossy(e.local_name().as_ref()).to_lowercase();
                    if name == "collection" {
                        if let Some(c) = cur.as_mut() {
                            c.1 = true;
                        }
                    }
                }
                Ok(Event::Text(t)) => {
                    let value = t.unescape().map_err(net)?.to_string();
                    if let Some(c) = cur.as_mut() {
                        match field.as_str() {
                            "href" => c.0.push_str(&value),
                            "getcontentlength" => c.2 = value.trim().parse().ok(),
                            "getlastmodified" => match c.3.as_mut() {
                                Some(m) => m.push_str(&value),
                                None => c.3 = Some(value),
                            },
                            _ => {}
                        }
                    }
                }
                Ok(Event::End(e)) => {
                    let name = String::from_utf8_lossy(e.local_name().as_ref()).to_lowercase();
                    if name == "response" {
                        if let Some((href, is_dir, size, modified)) = cur.take() {
                            let path = self.normalize_href(&href);
                            let name = path.rsplit('/').next().unwrap_or("").to_string();
                            if !name.is_empty() || path == "/" {
                                out.push(WebDavEntry {
                                    name,
                                    path,
                                    is_directory: is_dir,
                                    size: if is_dir { None } else { size },
                                    last_modified: modified,
                                });
                            }
                        }
                    }
                    field.clear();
                }
                Ok(Event::Eof) => break,
                Err(e) => return Err(ReaderError::Network(format!("invalid PROPFIND xml: {e}"))),
                _ => {}
            }
        }
        Ok(out)
    }
}

fn trim_slashes(p: &str) -> &str {
    p.trim_matches('/')
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeSet;
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::sync::Arc;

    #[test]
    fn mkcol_all_uses_optimistic_single_rtt_and_falls_back_on_409() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let dirs = Arc::new(Mutex::new(BTreeSet::from(["/".to_string()])));
        let log = Arc::new(Mutex::new(Vec::<(String, u16)>::new()));
        let dirs_srv = Arc::clone(&dirs);
        let log_srv = Arc::clone(&log);

        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let dirs = Arc::clone(&dirs_srv);
                let log = Arc::clone(&log_srv);
                std::thread::spawn(move || {
                    let mut buf = Vec::new();
                    let mut tmp = [0u8; 2048];
                    loop {
                        let n = stream.read(&mut tmp).unwrap_or(0);
                        if n == 0 {
                            return;
                        }
                        buf.extend_from_slice(&tmp[..n]);
                        if buf.windows(4).any(|w| w == b"\r\n\r\n") {
                            break;
                        }
                    }
                    let head = String::from_utf8_lossy(&buf);
                    let mut parts = head.lines().next().unwrap_or("").split(' ');
                    let method = parts.next().unwrap_or("").to_string();
                    let raw_path = parts.next().unwrap_or("/");
                    let path = raw_path
                        .strip_prefix("/dav")
                        .unwrap_or(raw_path)
                        .trim_end_matches('/');
                    let norm = if path.is_empty() {
                        "/".to_string()
                    } else {
                        path.to_string()
                    };

                    let mut d = dirs.lock().unwrap();
                    let (code, status) = if method == "MKCOL" {
                        if d.contains(&norm) {
                            (405u16, "405 Method Not Allowed")
                        } else {
                            let parent = norm
                                .rsplit_once('/')
                                .map(|(p, _)| if p.is_empty() { "/" } else { p })
                                .unwrap_or("/");
                            if !d.contains(parent) {
                                (409u16, "409 Conflict")
                            } else {
                                d.insert(norm.clone());
                                (201u16, "201 Created")
                            }
                        }
                    } else {
                        (405u16, "405 Method Not Allowed")
                    };
                    log.lock().unwrap().push((norm, code));
                    let reply = format!(
                        "HTTP/1.1 {status}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    );
                    let _ = stream.write_all(reply.as_bytes());
                });
            }
        });

        let cfg = WebDavConfig {
            server_url: format!("http://127.0.0.1:{port}/dav"),
            username: "u".into(),
            password: "p".into(),
            ..WebDavConfig::default()
        };
        let client = WebDavClient::new(&cfg).unwrap();

        // Missing parents -> optimistic /a/b/c hits 409, then creates /a, /a/b, /a/b/c.
        client.mkcol_all("/a/b/c").unwrap();
        assert_eq!(
            *log.lock().unwrap(),
            vec![
                ("/a/b/c".to_string(), 409),
                ("/a".to_string(), 201),
                ("/a/b".to_string(), 201),
                ("/a/b/c".to_string(), 201),
            ]
        );

        // Repeat on already-ensured dir -> 0 requests.
        log.lock().unwrap().clear();
        client.mkcol_all("/a/b/c").unwrap();
        assert!(log.lock().unwrap().is_empty());

        // Sibling under existing /a/b -> optimistic 1-RTT MKCOL succeeds immediately.
        client.mkcol_all("/a/b/d").unwrap();
        assert_eq!(*log.lock().unwrap(), vec![("/a/b/d".to_string(), 201)]);
    }
}
