//! Minimal blocking S3-compatible object storage client (AWS SigV4).

use std::collections::HashMap;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use percent_encoding::{utf8_percent_encode, AsciiSet, NON_ALPHANUMERIC};
use quick_xml::events::Event;
use quick_xml::Reader;
use reader_model::{ReaderError, ReaderResult, WebDavConfig, WebDavEntry};
use reqwest::blocking::Client;
use reqwest::{Method, StatusCode};
use sha2::{Digest, Sha256};

const S3_SEGMENT: &AsciiSet = &NON_ALPHANUMERIC
    .remove(b'-')
    .remove(b'_')
    .remove(b'.')
    .remove(b'~');

const EMPTY_SHA256_HEX: &str = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
const UNSIGNED_PAYLOAD: &str = "UNSIGNED-PAYLOAD";

pub struct S3Client {
    http: Client,
    scheme: String,
    host: String,
    port: Option<u16>,
    base_path: String,
    bucket: String,
    region: String,
    access_key: String,
    secret_key: String,
    path_style: bool,
}

fn net(e: impl std::fmt::Display) -> ReaderError {
    ReaderError::Network(e.to_string())
}

impl S3Client {
    pub fn new(cfg: &WebDavConfig) -> ReaderResult<Self> {
        let raw = cfg.s3_endpoint.trim().trim_end_matches('/').to_string();
        if raw.is_empty() {
            return Err(ReaderError::Network("S3 endpoint is empty".to_string()));
        }
        let normalized = if raw.starts_with("http://") || raw.starts_with("https://") {
            raw
        } else {
            format!("https://{raw}")
        };
        let parsed = url::Url::parse(&normalized)
            .map_err(|e| ReaderError::Network(format!("invalid S3 endpoint: {e}")))?;
        let host = parsed
            .host_str()
            .ok_or_else(|| ReaderError::Network("S3 endpoint missing host".to_string()))?
            .to_string();
        let bucket = reader_model::sync::effective_s3_bucket(&cfg.s3_bucket);
        let region = {
            let r = cfg.s3_region.trim();
            if r.is_empty() {
                "auto".to_string()
            } else {
                r.to_string()
            }
        };
        let access_key = cfg.s3_access_key.trim().to_string();
        let secret_key = cfg.s3_secret_key.clone();
        if access_key.is_empty() || secret_key.is_empty() {
            return Err(ReaderError::Auth(
                "S3 access key or secret key is empty".to_string(),
            ));
        }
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
            scheme: parsed.scheme().to_string(),
            host,
            port: parsed.port(),
            base_path: parsed.path().trim_end_matches('/').to_string(),
            bucket,
            region,
            access_key,
            secret_key,
            path_style: cfg.s3_path_style,
        })
    }

    fn host_header(&self) -> String {
        let raw_host = if self.path_style {
            self.host.clone()
        } else {
            format!("{}.{}", self.bucket, self.host)
        };
        match self.port {
            Some(p) => format!("{raw_host}:{p}"),
            None => raw_host,
        }
    }

    fn canonical_uri_for_key(&self, key: &str) -> String {
        let encoded_key: Vec<String> = key
            .split('/')
            .filter(|s| !s.is_empty())
            .map(|s| utf8_percent_encode(s, S3_SEGMENT).to_string())
            .collect();
        let key_part = encoded_key.join("/");
        let mut parts = Vec::new();
        if !self.base_path.is_empty() {
            for seg in self.base_path.split('/').filter(|s| !s.is_empty()) {
                parts.push(utf8_percent_encode(seg, S3_SEGMENT).to_string());
            }
        }
        if self.path_style {
            parts.push(utf8_percent_encode(&self.bucket, S3_SEGMENT).to_string());
        }
        if !key_part.is_empty() {
            parts.push(key_part);
        }
        if parts.is_empty() {
            "/".to_string()
        } else {
            format!("/{}", parts.join("/"))
        }
    }

    fn send_signed(
        &self,
        method: Method,
        key: &str,
        query: &[(&str, &str)],
        body: Vec<u8>,
    ) -> ReaderResult<reqwest::blocking::Response> {
        let timeout = if body.len() <= 256 * 1024 {
            Some(Duration::from_secs(30))
        } else {
            None
        };
        self.send_signed_with_timeout(method, key, query, body, &[], timeout)
    }

    fn send_signed_streaming(
        &self,
        method: Method,
        key: &str,
        query: &[(&str, &str)],
        body: Vec<u8>,
        extra_headers: &[(&str, &str)],
    ) -> ReaderResult<reqwest::blocking::Response> {
        self.send_signed_with_timeout(method, key, query, body, extra_headers, None)
    }

    fn send_signed_with_timeout(
        &self,
        method: Method,
        key: &str,
        query: &[(&str, &str)],
        body: Vec<u8>,
        extra_headers: &[(&str, &str)],
        request_timeout: Option<Duration>,
    ) -> ReaderResult<reqwest::blocking::Response> {
        let payload_hash = if body.is_empty() {
            EMPTY_SHA256_HEX.to_string()
        } else {
            sha256_hex(&body)
        };
        let is_idempotent = matches!(
            method,
            Method::GET | Method::PUT | Method::DELETE | Method::HEAD
        );
        if is_idempotent {
            let mut time_err: Option<ReaderError> = None;
            let res = crate::retry::send_with_retry(|| {
                let now_secs = match SystemTime::now().duration_since(UNIX_EPOCH) {
                    Ok(d) => d.as_secs(),
                    Err(e) => {
                        time_err = Some(net(e));
                        0
                    }
                };
                if time_err.is_some() {
                    return self
                        .build_signed_request(
                            method.clone(),
                            key,
                            query,
                            &payload_hash,
                            reqwest::blocking::Body::from(Vec::new()),
                            &[],
                            0,
                        )
                        .timeout(Duration::from_secs(30))
                        .send();
                }
                let mut req = self.build_signed_request(
                    method.clone(),
                    key,
                    query,
                    &payload_hash,
                    reqwest::blocking::Body::from(body.clone()),
                    extra_headers,
                    now_secs,
                );
                if let Some(t) = request_timeout {
                    req = req.timeout(t);
                }
                req.send()
            });
            if let Some(err) = time_err {
                return Err(err);
            }
            return res.map_err(net);
        }
        let now_secs = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_err(net)?
            .as_secs();
        self.send_signed_at_inner(
            method,
            key,
            query,
            &payload_hash,
            reqwest::blocking::Body::from(body),
            &[],
            now_secs,
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn build_signed_request(
        &self,
        method: Method,
        key: &str,
        query: &[(&str, &str)],
        payload_hash: &str,
        body: reqwest::blocking::Body,
        extra_headers: &[(&str, &str)],
        now_secs: u64,
    ) -> reqwest::blocking::RequestBuilder {
        let (amz_date, date_stamp) = format_amz_datetime(now_secs);
        let host_hdr = self.host_header();
        let canonical_uri = self.canonical_uri_for_key(key);

        let mut sorted_q: Vec<(String, String)> = query
            .iter()
            .map(|(k, v)| (encode_s3(k), encode_s3(v)))
            .collect();
        sorted_q.sort();
        let canonical_query = sorted_q
            .iter()
            .map(|(k, v)| format!("{k}={v}"))
            .collect::<Vec<_>>()
            .join("&");

        let canonical_headers = format!(
            "host:{host_hdr}\nx-amz-content-sha256:{payload_hash}\nx-amz-date:{amz_date}\n"
        );
        let signed_headers = "host;x-amz-content-sha256;x-amz-date";
        let canonical_request = format!(
            "{}\n{canonical_uri}\n{canonical_query}\n{canonical_headers}\n{signed_headers}\n{payload_hash}",
            method.as_str()
        );

        let scope = format!("{date_stamp}/{}/s3/aws4_request", self.region);
        let string_to_sign = format!(
            "AWS4-HMAC-SHA256\n{amz_date}\n{scope}\n{}",
            sha256_hex(canonical_request.as_bytes())
        );

        let k_date = hmac_sha256(
            format!("AWS4{}", self.secret_key).as_bytes(),
            date_stamp.as_bytes(),
        );
        let k_region = hmac_sha256(&k_date, self.region.as_bytes());
        let k_service = hmac_sha256(&k_region, b"s3");
        let k_signing = hmac_sha256(&k_service, b"aws4_request");
        let signature = hex_lower(&hmac_sha256(&k_signing, string_to_sign.as_bytes()));

        let auth_header = format!(
            "AWS4-HMAC-SHA256 Credential={}/{scope}, SignedHeaders={signed_headers}, Signature={signature}",
            self.access_key
        );

        let url = if canonical_query.is_empty() {
            format!("{}://{host_hdr}{canonical_uri}", self.scheme)
        } else {
            format!(
                "{}://{host_hdr}{canonical_uri}?{canonical_query}",
                self.scheme
            )
        };

        let mut req = self
            .http
            .request(method, url)
            .header("x-amz-content-sha256", payload_hash)
            .header("x-amz-date", &amz_date)
            .header("Authorization", auth_header);
        for (k, v) in extra_headers {
            req = req.header(*k, *v);
        }
        req.body(body)
    }

    #[allow(clippy::too_many_arguments)]
    fn send_signed_at_inner(
        &self,
        method: Method,
        key: &str,
        query: &[(&str, &str)],
        payload_hash: &str,
        body: reqwest::blocking::Body,
        extra_headers: &[(&str, &str)],
        now_secs: u64,
    ) -> ReaderResult<reqwest::blocking::Response> {
        self.build_signed_request(
            method,
            key,
            query,
            payload_hash,
            body,
            extra_headers,
            now_secs,
        )
        .send()
        .map_err(net)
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
        let prefix = normalize_key_prefix(root_path);
        let query: Vec<(&str, &str)> = if prefix.is_empty() {
            vec![("list-type", "2"), ("max-keys", "1")]
        } else {
            vec![("list-type", "2"), ("max-keys", "1"), ("prefix", &prefix)]
        };
        let resp = self.send_signed(Method::GET, "", &query, Vec::new())?;
        Self::check(resp.status(), "S3 ListObjectsV2")
    }

    pub fn get_if_none_match(
        &self,
        path: &str,
        etag: Option<&str>,
    ) -> ReaderResult<crate::ConditionalGet> {
        let key = path.trim_start_matches('/');
        let mut extra = Vec::new();
        if let Some(tag) = etag.filter(|s| !s.trim().is_empty()) {
            extra.push(("If-None-Match", tag));
        }
        let resp = match crate::retry::send_with_retry_fallible(|| {
            let now_secs = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map_err(|e| crate::retry::RetryAttemptError::Other(net(e)))?
                .as_secs();
            self.build_signed_request(
                Method::GET,
                key,
                &[],
                EMPTY_SHA256_HEX,
                reqwest::blocking::Body::from(Vec::new()),
                &extra,
                now_secs,
            )
            .timeout(Duration::from_secs(30))
            .send()
            .map_err(crate::retry::RetryAttemptError::Http)
        }) {
            Ok(r) => r,
            Err(crate::retry::RetryAttemptError::Http(e)) => return Err(net(e)),
            Err(crate::retry::RetryAttemptError::Other(e)) => return Err(e),
        };
        if resp.status() == StatusCode::NOT_MODIFIED {
            return Ok(crate::ConditionalGet::NotModified);
        }
        if resp.status() == StatusCode::NOT_FOUND {
            return Ok(crate::ConditionalGet::NotFound);
        }
        Self::check(resp.status(), &format!("S3 GET {key}"))?;
        let resp_etag = resp
            .headers()
            .get(reqwest::header::ETAG)
            .and_then(|v| v.to_str().ok())
            .map(|s| s.to_string());
        Ok(crate::ConditionalGet::Found {
            bytes: resp.bytes().map_err(net)?.to_vec(),
            etag: resp_etag,
        })
    }

    pub fn get_opt(&self, path: &str) -> ReaderResult<Option<Vec<u8>>> {
        match self.get_if_none_match(path, None)? {
            crate::ConditionalGet::Found { bytes, .. } => Ok(Some(bytes)),
            crate::ConditionalGet::NotFound | crate::ConditionalGet::NotModified => Ok(None),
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
        let key = path.trim_start_matches('/');
        if offset > 0 {
            let range_val = format!("bytes={offset}-");
            let headers = [("range", range_val.as_str())];
            self.send_signed_streaming(Method::GET, key, &[], Vec::new(), &headers)
        } else {
            self.send_signed_streaming(Method::GET, key, &[], Vec::new(), &[])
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
        let key = path.trim_start_matches('/');
        let mut resp = self.send_signed_streaming(Method::GET, key, &[], Vec::new(), &[])?;
        if resp.status() == StatusCode::NOT_FOUND {
            return Err(ReaderError::NotFound(path.to_string()));
        }
        Self::check(resp.status(), &format!("S3 GET {key}"))?;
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
        let key = path.trim_start_matches('/');
        let resp = self.send_signed(Method::PUT, key, &[], body)?;
        Self::check(resp.status(), &format!("S3 PUT {key}"))?;
        Ok(resp
            .headers()
            .get(reqwest::header::ETAG)
            .and_then(|v| v.to_str().ok())
            .map(|s| s.to_string()))
    }

    pub fn put_file(&self, path: &str, file_path: &std::path::Path) -> ReaderResult<()> {
        let key = path.trim_start_matches('/');
        let payload_hash = file_payload_hash_for_scheme(&self.scheme, file_path)?;
        let resp = match crate::retry::send_with_retry_fallible(|| {
            let stream_file = std::fs::File::open(file_path)
                .map_err(|e| crate::retry::RetryAttemptError::Other(ReaderError::from(e)))?;
            let now_secs = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map_err(|e| crate::retry::RetryAttemptError::Other(net(e)))?
                .as_secs();
            self.build_signed_request(
                Method::PUT,
                key,
                &[],
                &payload_hash,
                reqwest::blocking::Body::from(stream_file),
                &[],
                now_secs,
            )
            .send()
            .map_err(crate::retry::RetryAttemptError::Http)
        }) {
            Ok(r) => r,
            Err(crate::retry::RetryAttemptError::Http(e)) => return Err(net(e)),
            Err(crate::retry::RetryAttemptError::Other(e)) => return Err(e),
        };
        Self::check(resp.status(), &format!("S3 PUT {key}"))
    }

    pub fn put(&self, path: &str, body: Vec<u8>) -> ReaderResult<()> {
        self.put_with_etag(path, body).map(|_| ())
    }

    pub fn delete(&self, path: &str) -> ReaderResult<()> {
        let key = path.trim_start_matches('/');
        let resp = self.send_signed(Method::DELETE, key, &[], Vec::new())?;
        if resp.status() == StatusCode::NOT_FOUND {
            return Ok(());
        }
        Self::check(resp.status(), &format!("S3 DELETE {key}"))
    }

    pub fn list(&self, path: &str) -> ReaderResult<Vec<WebDavEntry>> {
        const MAX_LIST_PAGES: usize = 200;
        let prefix = normalize_key_prefix(path);
        let mut all_entries = Vec::new();
        let mut continuation: Option<String> = None;

        for _ in 0..MAX_LIST_PAGES {
            let mut query: Vec<(&str, &str)> = vec![("delimiter", "/"), ("list-type", "2")];
            if !prefix.is_empty() {
                query.push(("prefix", &prefix));
            }
            if let Some(ref token) = continuation {
                query.push(("continuation-token", token.as_str()));
            }
            let resp = self.send_signed(Method::GET, "", &query, Vec::new())?;
            Self::check(resp.status(), &format!("S3 LIST {path}"))?;
            let xml = resp.text().map_err(net)?;
            let (entries, next_token) = parse_list_objects_v2_page(&xml, &prefix)?;
            all_entries.extend(entries);
            match next_token {
                Some(tok) if !tok.is_empty() => continuation = Some(tok),
                _ => break,
            }
        }

        all_entries.sort_by(|a, b| {
            b.is_directory
                .cmp(&a.is_directory)
                .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
        });
        Ok(all_entries)
    }

    /// List `<book_id> -> Option<etag>` for all `state.json` objects under `books_dir_path`
    /// using paginated `ListObjectsV2` (without `delimiter`).
    pub fn list_book_state_etags(
        &self,
        books_dir_path: &str,
    ) -> ReaderResult<Option<HashMap<String, Option<String>>>> {
        const MAX_LIST_PAGES: usize = 200;
        let prefix = normalize_key_prefix(books_dir_path);
        let mut out = HashMap::new();
        let mut continuation: Option<String> = None;

        for _ in 0..MAX_LIST_PAGES {
            let mut query: Vec<(&str, &str)> = vec![("list-type", "2")];
            if !prefix.is_empty() {
                query.push(("prefix", &prefix));
            }
            if let Some(ref token) = continuation {
                query.push(("continuation-token", token.as_str()));
            }
            let resp = self.send_signed(Method::GET, "", &query, Vec::new())?;
            if resp.status() == StatusCode::NOT_FOUND {
                return Ok(Some(HashMap::new()));
            }
            Self::check(resp.status(), &format!("S3 LIST {books_dir_path}"))?;
            let xml = resp.text().map_err(net)?;
            let (items, next_token) = parse_list_objects_v2_etags(&xml)?;
            for (key, etag) in items {
                let rel = if prefix.is_empty() {
                    key.as_str()
                } else if let Some(rest) = key.strip_prefix(&prefix) {
                    rest
                } else {
                    continue;
                };
                if let Some(book_id) = rel.strip_suffix("/state.json") {
                    if !book_id.is_empty() && !book_id.contains('/') {
                        out.insert(book_id.to_string(), etag);
                    }
                }
            }
            match next_token {
                Some(tok) if !tok.is_empty() => continuation = Some(tok),
                _ => return Ok(Some(out)),
            }
        }

        // Fall back safely if the bucket has unexpectedly huge object counts under books/.
        Ok(None)
    }
}

fn normalize_key_prefix(path: &str) -> String {
    let trimmed = path.trim().trim_matches('/');
    if trimmed.is_empty() {
        String::new()
    } else {
        format!("{trimmed}/")
    }
}

fn encode_s3(s: &str) -> String {
    utf8_percent_encode(s, S3_SEGMENT).to_string()
}

fn sha256_hex(data: &[u8]) -> String {
    hex_lower(&Sha256::digest(data))
}

fn file_payload_hash_for_scheme(scheme: &str, file_path: &std::path::Path) -> ReaderResult<String> {
    if scheme.eq_ignore_ascii_case("https") {
        return Ok(UNSIGNED_PAYLOAD.to_string());
    }
    use std::io::Read;
    let mut hasher = Sha256::new();
    let mut f = std::fs::File::open(file_path)?;
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = f.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hex_lower(&hasher.finalize()))
}

fn hex_lower(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        use std::fmt::Write;
        let _ = write!(&mut out, "{b:02x}");
    }
    out
}

fn hmac_sha256(key: &[u8], data: &[u8]) -> [u8; 32] {
    const BLOCK_SIZE: usize = 64;
    let mut key_block = [0u8; BLOCK_SIZE];
    if key.len() > BLOCK_SIZE {
        let hashed = Sha256::digest(key);
        key_block[..32].copy_from_slice(&hashed);
    } else {
        key_block[..key.len()].copy_from_slice(key);
    }
    let mut ipad = [0x36u8; BLOCK_SIZE];
    let mut opad = [0x5cu8; BLOCK_SIZE];
    for i in 0..BLOCK_SIZE {
        ipad[i] ^= key_block[i];
        opad[i] ^= key_block[i];
    }
    let mut inner = Sha256::new();
    inner.update(ipad);
    inner.update(data);
    let inner_hash = inner.finalize();

    let mut outer = Sha256::new();
    outer.update(opad);
    outer.update(inner_hash);
    outer.finalize().into()
}

/// Howard Hinnant's civil-from-days UTC formatter -> `(YYYYMMDDTHHMMSSZ, YYYYMMDD)`.
fn format_amz_datetime(unix_secs: u64) -> (String, String) {
    let days = (unix_secs / 86_400) as i64;
    let secs_of_day = unix_secs % 86_400;
    let hour = secs_of_day / 3_600;
    let min = (secs_of_day % 3_600) / 60;
    let sec = secs_of_day % 60;

    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
    let y = yoe as i64 + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = y + if month <= 2 { 1 } else { 0 };

    let date_stamp = format!("{year:04}{month:02}{day:02}");
    let amz_date = format!("{date_stamp}T{hour:02}{min:02}{sec:02}Z");
    (amz_date, date_stamp)
}

#[cfg(test)]
fn parse_list_objects_v2(xml: &str, prefix: &str) -> ReaderResult<Vec<WebDavEntry>> {
    let (mut out, _) = parse_list_objects_v2_page(xml, prefix)?;
    out.sort_by(|a, b| {
        b.is_directory
            .cmp(&a.is_directory)
            .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
    });
    Ok(out)
}

fn parse_list_objects_v2_page(
    xml: &str,
    prefix: &str,
) -> ReaderResult<(Vec<WebDavEntry>, Option<String>)> {
    let mut reader = Reader::from_str(xml);
    reader.config_mut().trim_text(true);
    let mut out = Vec::new();
    let mut in_contents = false;
    let mut in_common_prefixes = false;
    let mut field = String::new();
    let mut key = String::new();
    let mut size: Option<u64> = None;
    let mut modified: Option<String> = None;
    let mut is_truncated = false;
    let mut next_token = String::new();

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => {
                let name = String::from_utf8_lossy(e.local_name().as_ref()).to_lowercase();
                match name.as_str() {
                    "contents" => {
                        in_contents = true;
                        key.clear();
                        size = None;
                        modified = None;
                    }
                    "commonprefixes" => {
                        in_common_prefixes = true;
                        key.clear();
                    }
                    _ => {}
                }
                field = name;
            }
            Ok(Event::Text(t)) => {
                let value = t.unescape().map_err(net)?.to_string();
                if in_contents {
                    match field.as_str() {
                        "key" => key.push_str(&value),
                        "size" => size = value.trim().parse().ok(),
                        "lastmodified" => match modified.as_mut() {
                            Some(m) => m.push_str(&value),
                            None => modified = Some(value),
                        },
                        _ => {}
                    }
                } else if in_common_prefixes && field == "prefix" {
                    key.push_str(&value);
                } else {
                    match field.as_str() {
                        "istruncated" => is_truncated = value.trim().eq_ignore_ascii_case("true"),
                        "nextcontinuationtoken" => next_token.push_str(&value),
                        _ => {}
                    }
                }
            }
            Ok(Event::End(e)) => {
                let name = String::from_utf8_lossy(e.local_name().as_ref()).to_lowercase();
                if name == "contents" && in_contents {
                    in_contents = false;
                    let trimmed = key.trim_end_matches('/');
                    if !trimmed.is_empty() && key != prefix {
                        let name = trimmed.rsplit('/').next().unwrap_or(trimmed).to_string();
                        out.push(WebDavEntry {
                            name,
                            path: format!("/{trimmed}"),
                            is_directory: false,
                            size,
                            last_modified: modified.take(),
                        });
                    }
                } else if name == "commonprefixes" && in_common_prefixes {
                    in_common_prefixes = false;
                    let trimmed = key.trim_end_matches('/');
                    if !trimmed.is_empty() && key != prefix {
                        let name = trimmed.rsplit('/').next().unwrap_or(trimmed).to_string();
                        out.push(WebDavEntry {
                            name,
                            path: format!("/{trimmed}"),
                            is_directory: true,
                            size: None,
                            last_modified: None,
                        });
                    }
                }
                field.clear();
            }
            Ok(Event::Eof) => break,
            Err(e) => {
                return Err(ReaderError::Network(format!(
                    "invalid S3 ListObjectsV2 xml: {e}"
                )))
            }
            _ => {}
        }
    }

    let token = if is_truncated && !next_token.is_empty() {
        Some(next_token)
    } else {
        None
    };
    Ok((out, token))
}

#[allow(clippy::type_complexity)]
fn parse_list_objects_v2_etags(
    xml: &str,
) -> ReaderResult<(Vec<(String, Option<String>)>, Option<String>)> {
    let mut reader = Reader::from_str(xml);
    reader.config_mut().trim_text(true);
    let mut items = Vec::new();
    let mut in_contents = false;
    let mut in_common_prefixes = false;
    let mut field = String::new();
    let mut key = String::new();
    let mut etag = String::new();
    let mut is_truncated = false;
    let mut next_token = String::new();

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => {
                let name = String::from_utf8_lossy(e.local_name().as_ref()).to_lowercase();
                match name.as_str() {
                    "contents" => {
                        in_contents = true;
                        key.clear();
                        etag.clear();
                    }
                    "commonprefixes" => {
                        in_common_prefixes = true;
                    }
                    "nextcontinuationtoken" if !in_contents && !in_common_prefixes => {
                        next_token.clear();
                    }
                    _ => {}
                }
                field = name;
            }
            Ok(Event::Text(t)) => {
                let value = t.unescape().map_err(net)?;
                if in_contents {
                    match field.as_str() {
                        "key" => key.push_str(value.as_ref()),
                        "etag" => etag.push_str(value.as_ref()),
                        _ => {}
                    }
                } else if !in_common_prefixes {
                    match field.as_str() {
                        "istruncated" => {
                            is_truncated = value.trim().eq_ignore_ascii_case("true");
                        }
                        "nextcontinuationtoken" => next_token.push_str(value.as_ref()),
                        _ => {}
                    }
                }
            }
            Ok(Event::End(e)) => {
                let name = String::from_utf8_lossy(e.local_name().as_ref()).to_lowercase();
                if name == "contents" && in_contents {
                    in_contents = false;
                    if !key.is_empty() {
                        let clean_etag = {
                            let trimmed = etag.trim();
                            if trimmed.is_empty() {
                                None
                            } else {
                                Some(trimmed.to_string())
                            }
                        };
                        items.push((std::mem::take(&mut key), clean_etag));
                    }
                    etag.clear();
                } else if name == "commonprefixes" && in_common_prefixes {
                    in_common_prefixes = false;
                }
                field.clear();
            }
            Ok(Event::Eof) => break,
            Err(e) => {
                return Err(ReaderError::Network(format!(
                    "invalid S3 ListObjectsV2 xml: {e}"
                )))
            }
            _ => {}
        }
    }

    let next = if is_truncated {
        let trimmed = next_token.trim();
        if trimmed.is_empty() {
            None
        } else {
            Some(trimmed.to_string())
        }
    } else {
        None
    };
    Ok((items, next))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn amz_datetime_formats_epoch_and_known_date() {
        assert_eq!(
            format_amz_datetime(0),
            ("19700101T000000Z".into(), "19700101".into())
        );
        // 2024-02-29 12:34:56 UTC = 1709210096
        assert_eq!(
            format_amz_datetime(1_709_210_096),
            ("20240229T123456Z".into(), "20240229".into())
        );
    }

    #[test]
    fn hmac_sha256_matches_rfc_4231_vector() {
        // RFC 4231 Test Case 2: key = "Jefe", data = "what do ya want for nothing?"
        let mac = hmac_sha256(b"Jefe", b"what do ya want for nothing?");
        assert_eq!(
            hex_lower(&mac),
            "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"
        );
    }

    #[test]
    fn parses_list_objects_v2_xml() {
        let xml = r#"<?xml version="1.0" encoding="UTF-8"?>
<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
  <Name>my-bucket</Name>
  <Prefix>Reader/</Prefix>
  <CommonPrefixes><Prefix>Reader/books/</Prefix></CommonPrefixes>
  <Contents>
    <Key>Reader/index.json</Key>
    <LastModified>2026-12-01T10:00:00.000Z</LastModified>
    <Size>1234</Size>
  </Contents>
</ListBucketResult>"#;
        let entries = parse_list_objects_v2(xml, "Reader/").unwrap();
        assert_eq!(entries.len(), 2);
        assert!(entries[0].is_directory);
        assert_eq!(entries[0].name, "books");
        assert_eq!(entries[0].path, "/Reader/books");
        assert!(!entries[1].is_directory);
        assert_eq!(entries[1].name, "index.json");
        assert_eq!(entries[1].size, Some(1234));
    }

    #[test]
    fn parses_list_objects_v2_etags_and_pagination_tokens() {
        let xml = r#"<?xml version="1.0" encoding="UTF-8"?>
<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
  <Name>my-bucket</Name>
  <Prefix>Reader/books/</Prefix>
  <IsTruncated>true</IsTruncated>
  <NextContinuationToken>tok-page-2</NextContinuationToken>
  <Contents>
    <Key>Reader/books/bk1/bk1.epub</Key>
    <ETag>&quot;epub-etag&quot;</ETag>
  </Contents>
  <Contents>
    <Key>Reader/books/bk1/state.json</Key>
    <ETag>&quot;state-etag-1&quot;</ETag>
  </Contents>
  <Contents>
    <Key>Reader/books/bk2/cover.jpg</Key>
    <ETag>cov-etag</ETag>
  </Contents>
  <Contents>
    <Key>Reader/books/bk2/state.json</Key>
    <ETag></ETag>
  </Contents>
</ListBucketResult>"#;
        let (items, next) = parse_list_objects_v2_etags(xml).unwrap();
        assert_eq!(next.as_deref(), Some("tok-page-2"));
        assert_eq!(items.len(), 4);
        assert_eq!(
            items[1],
            (
                "Reader/books/bk1/state.json".to_string(),
                Some("\"state-etag-1\"".to_string())
            )
        );
        assert_eq!(items[3], ("Reader/books/bk2/state.json".to_string(), None));

        let page2 = r#"<?xml version="1.0" encoding="UTF-8"?>
<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
  <IsTruncated>false</IsTruncated>
  <Contents>
    <Key>Reader/books/bk3/state.json</Key>
    <ETag>"state-etag-3"</ETag>
  </Contents>
</ListBucketResult>"#;
        let (items2, next2) = parse_list_objects_v2_etags(page2).unwrap();
        assert!(next2.is_none());
        assert_eq!(
            items2,
            vec![(
                "Reader/books/bk3/state.json".to_string(),
                Some("\"state-etag-3\"".to_string())
            )]
        );
    }

    #[test]
    fn host_header_omits_default_ports_and_preserves_custom_ports() {
        let base_cfg = WebDavConfig {
            backend: "s3".into(),
            s3_bucket: "my-bucket".into(),
            s3_access_key: "ak".into(),
            s3_secret_key: "sk".into(),
            s3_path_style: true,
            ..WebDavConfig::default()
        };

        let https_default = S3Client::new(&WebDavConfig {
            s3_endpoint: "https://s3.example.com:443".into(),
            ..base_cfg.clone()
        })
        .unwrap();
        assert_eq!(https_default.host_header(), "s3.example.com");

        let http_default = S3Client::new(&WebDavConfig {
            s3_endpoint: "http://s3.example.com:80".into(),
            ..base_cfg.clone()
        })
        .unwrap();
        assert_eq!(http_default.host_header(), "s3.example.com");

        let custom_port = S3Client::new(&WebDavConfig {
            s3_endpoint: "https://s3.example.com:9000".into(),
            s3_path_style: false,
            ..base_cfg
        })
        .unwrap();
        assert_eq!(custom_port.host_header(), "my-bucket.s3.example.com:9000");
    }

    #[test]
    fn file_payload_hash_uses_unsigned_payload_only_for_https() {
        let tmp = std::env::temp_dir().join(format!("reader-s3-hash-{}.bin", std::process::id()));
        let payload = b"s3 streaming payload test";
        std::fs::write(&tmp, payload).unwrap();

        assert_eq!(
            file_payload_hash_for_scheme("https", &tmp).unwrap(),
            UNSIGNED_PAYLOAD
        );
        assert_eq!(
            file_payload_hash_for_scheme("HTTPS", &tmp).unwrap(),
            UNSIGNED_PAYLOAD
        );
        assert_eq!(
            file_payload_hash_for_scheme("http", &tmp).unwrap(),
            sha256_hex(payload)
        );
        let _ = std::fs::remove_file(&tmp);
    }
}
