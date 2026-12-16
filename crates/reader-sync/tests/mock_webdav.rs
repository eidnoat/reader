use std::collections::{BTreeMap, BTreeSet};
use std::io::{Read, Write};
use std::net::TcpListener;
use std::sync::{Arc, Mutex};

use reader_model::{Book, BookFormat, BookProgress, ConflictPolicy, ReadingStatus, WebDavConfig};
use reader_storage::Storage;

#[derive(Default)]
struct Dav {
    files: BTreeMap<String, Vec<u8>>,
    etags: BTreeMap<String, String>,
    next_etag: u64,
    dirs: BTreeSet<String>,
}

fn pct_decode(s: &str) -> String {
    percent_encoding::percent_decode_str(s)
        .decode_utf8_lossy()
        .to_string()
}

type RequestLog = Arc<Mutex<Vec<(String, String, u16)>>>;

#[derive(Clone, Copy)]
enum DepthInfinityMode {
    Full,
    Forbidden403,
    ClampedDepth1,
}

#[derive(Clone)]
enum MockMode {
    WebDav {
        emit_put_etag: bool,
        depth_infinity: DepthInfinityMode,
    },
    S3PathStyle {
        bucket: String,
        max_list_keys: usize,
    },
}

fn start_server() -> String {
    start_server_with_log(true).0
}

fn start_server_with_log(emit_put_etag: bool) -> (String, RequestLog) {
    start_mock_server(MockMode::WebDav {
        emit_put_etag,
        depth_infinity: DepthInfinityMode::Full,
    })
}

fn start_server_with_depth_mode(depth_infinity: DepthInfinityMode) -> (String, RequestLog) {
    start_mock_server(MockMode::WebDav {
        emit_put_etag: true,
        depth_infinity,
    })
}

fn start_s3_server(bucket: &str) -> (String, RequestLog) {
    start_s3_server_with_max_keys(bucket, 1000)
}

fn start_s3_server_with_max_keys(bucket: &str, max_list_keys: usize) -> (String, RequestLog) {
    start_mock_server(MockMode::S3PathStyle {
        bucket: bucket.to_string(),
        max_list_keys,
    })
}

fn xml_escape(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}

fn parse_query_params(query: &str) -> BTreeMap<String, String> {
    let mut map = BTreeMap::new();
    for pair in query.split('&').filter(|p| !p.is_empty()) {
        let (k, v) = pair.split_once('=').unwrap_or((pair, ""));
        map.insert(pct_decode(k), pct_decode(v));
    }
    map
}

fn start_mock_server(mode: MockMode) -> (String, RequestLog) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let dav = Arc::new(Mutex::new(Dav::default()));
    let log: RequestLog = Arc::new(Mutex::new(Vec::new()));
    let log_srv = Arc::clone(&log);
    let mode_srv = mode.clone();
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { continue };
            let dav = dav.clone();
            let log = Arc::clone(&log_srv);
            let mode = mode_srv.clone();
            std::thread::spawn(move || {
                let mut buf = Vec::new();
                let mut tmp = [0u8; 8192];
                let header_end;
                loop {
                    let n = stream.read(&mut tmp).unwrap_or(0);
                    if n == 0 {
                        return;
                    }
                    buf.extend_from_slice(&tmp[..n]);
                    if let Some(p) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
                        header_end = p + 4;
                        break;
                    }
                }
                let head = String::from_utf8_lossy(&buf[..header_end]).to_string();
                let mut lines = head.lines();
                let first = lines.next().unwrap();
                let mut parts = first.split(' ');
                let method = parts.next().unwrap().to_string();
                let raw_path = parts.next().unwrap().to_string();
                let len: usize = head
                    .lines()
                    .find_map(|l| {
                        l.to_lowercase()
                            .strip_prefix("content-length:")
                            .map(|v| v.trim().parse().unwrap())
                    })
                    .unwrap_or(0);
                while buf.len() < header_end + len {
                    let n = stream.read(&mut tmp).unwrap_or(0);
                    if n == 0 {
                        break;
                    }
                    buf.extend_from_slice(&tmp[..n]);
                }
                let body = buf[header_end..(header_end + len).min(buf.len())].to_vec();
                let (raw_uri, query) = raw_path.split_once('?').unwrap_or((raw_path.as_str(), ""));
                let decoded = pct_decode(raw_uri);
                let path = match &mode {
                    MockMode::WebDav { .. } => decoded
                        .strip_prefix("/dav")
                        .unwrap_or(&decoded)
                        .trim_end_matches('/')
                        .to_string(),
                    MockMode::S3PathStyle { bucket, .. } => {
                        let bucket_prefix = format!("/{bucket}");
                        decoded
                            .strip_prefix(&bucket_prefix)
                            .unwrap_or(&decoded)
                            .trim_end_matches('/')
                            .to_string()
                    }
                };
                let if_none_match: Option<String> = head.lines().find_map(|l| {
                    l.to_lowercase().strip_prefix("if-none-match:").map(|_| {
                        l.split_once(':')
                            .map(|(_, v)| v.trim().to_string())
                            .unwrap_or_default()
                    })
                });
                let depth = head
                    .lines()
                    .find_map(|l| {
                        l.to_lowercase().strip_prefix("depth:").map(|_| {
                            l.split_once(':')
                                .map(|(_, v)| v.trim().to_ascii_lowercase())
                                .unwrap_or_default()
                        })
                    })
                    .unwrap_or_else(|| "1".to_string());
                let mut d = dav.lock().unwrap();
                let mut resp_etag: Option<String> = None;
                let (status_code, status, resp): (u16, &str, Vec<u8>) = match (
                    &mode,
                    method.as_str(),
                ) {
                    (MockMode::WebDav { .. }, "MKCOL") => {
                        if d.dirs.contains(&path) {
                            (405, "405 Method Not Allowed", vec![])
                        } else {
                            let parent = path.rsplit_once('/').map(|(p, _)| p).unwrap_or("");
                            if !parent.is_empty() && !d.dirs.contains(parent) {
                                (409, "409 Conflict", vec![])
                            } else {
                                d.dirs.insert(path.clone());
                                (201, "201 Created", vec![])
                            }
                        }
                    }
                    (MockMode::WebDav { emit_put_etag, .. }, "PUT") => {
                        let parent = path.rsplit_once('/').map(|(p, _)| p).unwrap_or("");
                        if !parent.is_empty() && !d.dirs.contains(parent) {
                            (409, "409 Conflict", vec![])
                        } else {
                            d.next_etag += 1;
                            let tag = format!("\"{}\"", d.next_etag);
                            d.etags.insert(path.clone(), tag.clone());
                            d.files.insert(path.clone(), body);
                            if *emit_put_etag {
                                resp_etag = Some(tag);
                            }
                            (201, "201 Created", vec![])
                        }
                    }
                    (MockMode::S3PathStyle { .. }, "PUT") => {
                        d.next_etag += 1;
                        let tag = format!("\"{}\"", d.next_etag);
                        d.etags.insert(path.clone(), tag.clone());
                        d.files.insert(path.clone(), body);
                        resp_etag = Some(tag);
                        (200, "200 OK", vec![])
                    }
                    (
                        MockMode::S3PathStyle {
                            bucket,
                            max_list_keys,
                        },
                        "GET",
                    ) if path.is_empty() && query.contains("list-type=2") => {
                        let params = parse_query_params(query);
                        let prefix = params.get("prefix").cloned().unwrap_or_default();
                        let delimiter = params.get("delimiter").cloned();
                        let limit = params
                            .get("max-keys")
                            .and_then(|v| v.parse::<usize>().ok())
                            .unwrap_or(*max_list_keys)
                            .min(*max_list_keys)
                            .max(1);
                        let offset = params
                            .get("continuation-token")
                            .and_then(|v| v.parse::<usize>().ok())
                            .unwrap_or(0);

                        enum ListItem {
                            Dir(String),
                            Obj(String, Option<String>, usize),
                        }
                        let mut items: Vec<ListItem> = Vec::new();
                        let mut seen_dirs = BTreeSet::new();
                        for (file_path, bytes) in &d.files {
                            let s3_key = file_path.trim_start_matches('/');
                            if !s3_key.starts_with(&prefix) {
                                continue;
                            }
                            let rest = &s3_key[prefix.len()..];
                            if delimiter.as_deref() == Some("/") {
                                if let Some((dir, _)) = rest.split_once('/') {
                                    let cp = format!("{prefix}{dir}/");
                                    if seen_dirs.insert(cp.clone()) {
                                        items.push(ListItem::Dir(cp));
                                    }
                                    continue;
                                }
                            }
                            items.push(ListItem::Obj(
                                s3_key.to_string(),
                                d.etags.get(file_path).cloned(),
                                bytes.len(),
                            ));
                        }

                        let end = (offset + limit).min(items.len());
                        let is_truncated = end < items.len();
                        let mut xml = format!(
                            "<?xml version=\"1.0\" encoding=\"UTF-8\"?><ListBucketResult xmlns=\"http://s3.amazonaws.com/doc/2006-03-01/\"><Name>{}</Name><Prefix>{}</Prefix><IsTruncated>{}</IsTruncated>",
                            xml_escape(bucket),
                            xml_escape(&prefix),
                            if is_truncated { "true" } else { "false" }
                        );
                        if is_truncated {
                            xml.push_str(&format!(
                                "<NextContinuationToken>{end}</NextContinuationToken>"
                            ));
                        }
                        for item in &items[offset..end] {
                            match item {
                                ListItem::Dir(cp) => {
                                    xml.push_str(&format!(
                                        "<CommonPrefixes><Prefix>{}</Prefix></CommonPrefixes>",
                                        xml_escape(cp)
                                    ));
                                }
                                ListItem::Obj(k, etag, sz) => {
                                    let etag_xml = etag
                                        .as_deref()
                                        .map(|e| format!("<ETag>{}</ETag>", xml_escape(e)))
                                        .unwrap_or_default();
                                    xml.push_str(&format!(
                                        "<Contents><Key>{}</Key>{etag_xml}<Size>{sz}</Size></Contents>",
                                        xml_escape(k)
                                    ));
                                }
                            }
                        }
                        xml.push_str("</ListBucketResult>");
                        (200, "200 OK", xml.into_bytes())
                    }
                    (_, "GET") => match d.files.get(&path) {
                        Some(b) => {
                            let tag = d.etags.get(&path).cloned();
                            if if_none_match.is_some() && if_none_match == tag {
                                (304, "304 Not Modified", vec![])
                            } else {
                                resp_etag = tag;
                                (200, "200 OK", b.clone())
                            }
                        }
                        None => (404, "404 Not Found", vec![]),
                    },
                    (_, "DELETE") => {
                        d.files.remove(&path);
                        d.etags.remove(&path);
                        d.dirs.remove(&path);
                        let prefix = format!("{path}/");
                        d.files.retain(|k, _| !k.starts_with(&prefix));
                        d.etags.retain(|k, _| !k.starts_with(&prefix));
                        d.dirs.retain(|k| !k.starts_with(&prefix));
                        (204, "204 No Content", vec![])
                    }
                    (MockMode::WebDav { depth_infinity, .. }, "PROPFIND") => {
                        let is_root = path.is_empty();
                        if !is_root && !d.dirs.contains(&path) {
                            (404, "404 Not Found", vec![])
                        } else if depth == "infinity"
                            && matches!(depth_infinity, DepthInfinityMode::Forbidden403)
                        {
                            (403, "403 Forbidden", vec![])
                        } else {
                            let prefix = format!("{path}/");
                            let include_descendants = depth == "infinity"
                                && matches!(depth_infinity, DepthInfinityMode::Full);
                            let mut xml = String::from(
                                "<?xml version=\"1.0\"?><D:multistatus xmlns:D=\"DAV:\">",
                            );
                            xml.push_str(&format!("<D:response><D:href>/dav{}/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>", path));
                            for dir in d.dirs.iter().filter(|x| {
                                x.starts_with(&prefix)
                                    && (include_descendants || !x[prefix.len()..].contains('/'))
                            }) {
                                xml.push_str(&format!("<D:response><D:href>/dav{}/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>", dir));
                            }
                            for (f, b) in d.files.iter().filter(|(x, _)| {
                                x.starts_with(&prefix)
                                    && (include_descendants || !x[prefix.len()..].contains('/'))
                            }) {
                                let etag_xml = if include_descendants {
                                    d.etags
                                        .get(f)
                                        .map(|e| {
                                            format!("<D:getetag>{}</D:getetag>", xml_escape(e))
                                        })
                                        .unwrap_or_default()
                                } else {
                                    String::new()
                                };
                                xml.push_str(&format!("<D:response><D:href>/dav{}</D:href><D:propstat><D:prop><D:resourcetype/><D:getcontentlength>{}</D:getcontentlength>{etag_xml}</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>", f.replace(' ', "%20"), b.len()));
                            }
                            xml.push_str("</D:multistatus>");
                            (207, "207 Multi-Status", xml.into_bytes())
                        }
                    }
                    _ => (405, "405 Method Not Allowed", vec![]),
                };
                log.lock().unwrap().push((method, path, status_code));
                let etag_hdr = resp_etag
                    .map(|t| format!("ETag: {t}\r\n"))
                    .unwrap_or_default();
                let head = format!(
                    "HTTP/1.1 {status}\r\n{etag_hdr}Content-Length: {}\r\nConnection: close\r\n\r\n",
                    resp.len()
                );
                let _ = stream.write_all(head.as_bytes());
                let _ = stream.write_all(&resp);
            });
        }
    });
    let base_url = match mode {
        MockMode::WebDav { .. } => format!("http://127.0.0.1:{port}/dav"),
        MockMode::S3PathStyle { .. } => format!("http://127.0.0.1:{port}"),
    };
    (base_url, log)
}

fn cfg(url: &str, device: &str, policy: ConflictPolicy) -> WebDavConfig {
    WebDavConfig {
        enabled: true,
        server_url: url.into(),
        username: "u".into(),
        password: "p".into(),
        root_path: "/sync".into(),
        sync_progress: true,
        sync_bookmarks: true,
        sync_notes: true,
        sync_shelf: true,
        sync_books: true,
        conflict_policy: policy,
        device_id: device.into(),
        ..WebDavConfig::default()
    }
}

fn tmp(name: &str) -> std::path::PathBuf {
    let p = std::env::temp_dir().join(format!("reader-sync-{name}-{}", std::process::id()));
    std::fs::create_dir_all(&p).unwrap();
    p
}

fn book(id: &str, path: &str) -> Book {
    Book {
        book_id: id.into(),
        format: BookFormat::Txt,
        title: "Hello".into(),
        author: "A".into(),
        language: None,
        description: None,
        page_count: None,
        file_size: 5,
        original_filename: "hello.txt".into(),
        local_path: Some(path.into()),
        cover_path: None,
        cover_sha256: None,
        reading_status: ReadingStatus::default(),
        group_name: None,
        progress_fraction: 0.0,
        has_file_on_remote: false,
        created_at: 10,
        updated_at: 10,
        meta_updated_at: 10,
        status_updated_at: 0,
        deleted_at: None,
    }
}

fn progress(id: &str, frac: f64, at: i64, dev: &str) -> BookProgress {
    BookProgress {
        book_id: id.into(),
        section_index: 1,
        locator: format!("loc-{frac}"),
        fraction: frac,
        page_current: 0,
        page_total: 0,
        updated_at: at,
        device_id: dev.into(),
    }
}

#[test]
fn two_device_roundtrip_with_subpath() {
    let url = start_server();
    let dir_a = tmp("a");
    let dir_b = tmp("b");
    let file_a = dir_a.join("book.txt");
    std::fs::write(&file_a, b"hello").unwrap();

    let a = Storage::open_in_memory().unwrap();
    let b = Storage::open_in_memory().unwrap();
    a.upsert_book(&book("bk1", file_a.to_str().unwrap()))
        .unwrap();
    a.upsert_progress(&progress("bk1", 0.3, 100, "A")).unwrap();

    let ca = cfg(&url, "A", ConflictPolicy::Silent);
    let cb = cfg(&url, "B", ConflictPolicy::Silent);
    reader_sync::test_connection(&ca).unwrap();

    let ra = reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert_eq!(ra.result.files_uploaded, 1);
    assert!(ra.result.failures.is_empty(), "{:?}", ra.result.failures);

    let rb = reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    assert_eq!(rb.result.books_added, 1);
    let got = b.get_progress("bk1").unwrap().unwrap();
    assert!((got.fraction - 0.3).abs() < 1e-9);
    let remote_book = b.get_book("bk1").unwrap().unwrap();
    assert!(remote_book.local_path.is_none() && remote_book.has_file_on_remote);

    let path = reader_sync::download_book(&b, &cb, "bk1", &dir_b.join("books")).unwrap();
    assert_eq!(std::fs::read(path).unwrap(), b"hello");

    // B reads further, A receives it.
    b.upsert_progress(&progress("bk1", 0.8, 200, "B")).unwrap();
    reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert!((a.get_progress("bk1").unwrap().unwrap().fraction - 0.8).abs() < 1e-9);

    // Remote browser sees the Reader folder.
    let entries = reader_sync::browse(&ca, "/sync/Reader").unwrap();
    assert!(entries
        .iter()
        .any(|e| e.name == "index.json" && !e.is_directory));
    assert!(entries.iter().any(|e| e.name == "books" && e.is_directory));
}

#[test]
fn prompt_policy_reports_conflict_and_resolves() {
    let url = start_server();
    let dir_a = tmp("pa");
    let dir_b = tmp("pb");
    let file_a = dir_a.join("book.txt");
    std::fs::write(&file_a, b"hello").unwrap();
    let a = Storage::open_in_memory().unwrap();
    let b = Storage::open_in_memory().unwrap();
    a.upsert_book(&book("bk2", file_a.to_str().unwrap()))
        .unwrap();
    a.upsert_progress(&progress("bk2", 0.1, 100, "A")).unwrap();
    let ca = cfg(&url, "A", ConflictPolicy::Prompt);
    let cb = cfg(&url, "B", ConflictPolicy::Prompt);
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    reader_sync::sync_all(&b, &cb, &dir_b).unwrap();

    // A moves ahead and uploads; B has an older, different local position.
    a.upsert_progress(&progress("bk2", 0.9, 300, "A")).unwrap();
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    b.upsert_progress(&progress("bk2", 0.2, 150, "B")).unwrap();
    let rb = reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    assert_eq!(rb.conflicts.len(), 1);
    assert!((b.get_progress("bk2").unwrap().unwrap().fraction - 0.2).abs() < 1e-9);

    reader_sync::resolve_conflict(&b, &cb, "bk2", true).unwrap();
    assert!((b.get_progress("bk2").unwrap().unwrap().fraction - 0.9).abs() < 1e-9);
}

#[test]
fn syncs_status_group_cover_and_note_tombstones() {
    use reader_model::{BookNote, HighlightStyle, NoteType};

    let url = start_server();
    let dir_a = tmp("sa");
    let dir_b = tmp("sb");
    let file_a = dir_a.join("book.txt");
    let cover_a = dir_a.join("cover.jpg");
    std::fs::write(&file_a, b"hello-sync").unwrap();
    std::fs::write(&cover_a, b"jpeg-bytes").unwrap();

    let a = Storage::open_in_memory().unwrap();
    let b = Storage::open_in_memory().unwrap();
    let mut bk = book("bk3", file_a.to_str().unwrap());
    bk.cover_path = Some(cover_a.to_str().unwrap().to_string());
    bk.cover_sha256 = Some("sha_cover_1".to_string());
    bk.reading_status = ReadingStatus::Reading;
    bk.group_name = Some("科幻".to_string());
    bk.status_updated_at = 250;
    a.upsert_book(&bk).unwrap();

    a.upsert_note(&BookNote {
        note_id: "n1".into(),
        book_id: "bk3".into(),
        note_type: NoteType::Note,
        section_index: 0,
        locator: "range:1:4".into(),
        quote_text: Some("hel".into()),
        note_text: Some("first note".into()),
        color: "yellow".into(),
        style: HighlightStyle::Highlight,
        created_at: 100,
        updated_at: 100,
        deleted_at: None,
    })
    .unwrap();

    let ca = cfg(&url, "A", ConflictPolicy::Silent);
    let cb = cfg(&url, "B", ConflictPolicy::Silent);
    let ra = reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert_eq!(ra.result.covers_synced, 1);

    let rb = reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    assert_eq!(rb.result.books_added, 1);
    assert_eq!(rb.result.covers_synced, 1);
    let synced_b = b.get_book("bk3").unwrap().unwrap();
    assert_eq!(synced_b.reading_status, ReadingStatus::Reading);
    assert_eq!(synced_b.group_name.as_deref(), Some("科幻"));
    assert!(synced_b
        .cover_path
        .as_deref()
        .is_some_and(|p| std::path::Path::new(p).is_file()));
    assert_eq!(b.list_notes("bk3", false).unwrap().len(), 1);

    // B deletes the note (tombstone) and updates reading_status -> Finished; A receives both.
    b.soft_delete_note("n1", 500).unwrap();
    b.update_book_reading_status("bk3", ReadingStatus::Finished, 600)
        .unwrap();
    reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert!(a.list_notes("bk3", false).unwrap().is_empty());
    assert_eq!(
        a.get_book("bk3").unwrap().unwrap().reading_status,
        ReadingStatus::Finished
    );
}

#[test]
fn local_delete_keeps_cloud_and_cloud_delete_propagates_tombstone() {
    let url = start_server();
    let dir_a = tmp("del_a");
    let dir_b = tmp("del_b");
    let file_local = dir_a.join("local_del.txt");
    let file_cloud = dir_a.join("cloud_del.txt");
    let file_queued = dir_a.join("queued_del.txt");
    std::fs::write(&file_local, b"book-local").unwrap();
    std::fs::write(&file_cloud, b"book-cloud").unwrap();
    std::fs::write(&file_queued, b"book-queued").unwrap();

    let a = Storage::open_in_memory().unwrap();
    let b = Storage::open_in_memory().unwrap();
    a.upsert_book(&book("bk_local", file_local.to_str().unwrap()))
        .unwrap();
    a.upsert_book(&book("bk_cloud", file_cloud.to_str().unwrap()))
        .unwrap();
    a.upsert_book(&book("bk_queued", file_queued.to_str().unwrap()))
        .unwrap();

    let ca = cfg(&url, "A", ConflictPolicy::Silent);
    let cb = cfg(&url, "B", ConflictPolicy::Silent);
    assert_eq!(
        reader_sync::sync_all(&a, &ca, &dir_a)
            .unwrap()
            .result
            .files_uploaded,
        3
    );
    assert_eq!(
        reader_sync::sync_all(&b, &cb, &dir_b)
            .unwrap()
            .result
            .books_added,
        3
    );
    reader_sync::download_book(&b, &cb, "bk_cloud", &dir_b.join("books")).unwrap();
    reader_sync::download_book(&b, &cb, "bk_queued", &dir_b.join("books")).unwrap();

    // 1. Local-only delete on A: does not touch remote or resurrect on A, B keeps book.
    a.soft_delete_book("bk_local", 500, true, false).unwrap();
    let _ = std::fs::remove_file(&file_local);
    let ra_local = reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert!(ra_local.result.failures.is_empty());
    assert!(a
        .get_book("bk_local")
        .unwrap()
        .unwrap()
        .deleted_at
        .is_some());
    reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    assert!(b
        .get_book("bk_local")
        .unwrap()
        .unwrap()
        .deleted_at
        .is_none());

    // 2. Immediate cloud delete on A -> B deletes local copy on next sync.
    a.soft_delete_book("bk_cloud", 600, true, true).unwrap();
    reader_sync::delete_remote_book(&a, &ca, "bk_cloud").unwrap();
    assert!(reader_sync::download_book(&b, &cb, "bk_cloud", &dir_b.join("books")).is_err());

    // 3. Offline queued cloud delete on A executed during sync_all -> B cleans local copy too.
    a.soft_delete_book("bk_queued", 700, true, true).unwrap();
    reader_sync::add_pending_cloud_delete(&a, "bk_queued").unwrap();
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert!(reader_sync::list_pending_cloud_deletes(&a)
        .unwrap()
        .is_empty());

    let rb_after = reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    assert_eq!(rb_after.result.books_deleted, 2);
    let b_cloud = b.get_book("bk_cloud").unwrap().unwrap();
    let b_queued = b.get_book("bk_queued").unwrap().unwrap();
    assert!(b_cloud.deleted_at.is_some() && b_cloud.local_path.is_none());
    assert!(b_queued.deleted_at.is_some() && b_queued.local_path.is_none());
    assert!(!dir_b.join("books/bk_cloud.txt").exists());
    assert!(!dir_b.join("books/bk_queued.txt").exists());
}

#[test]
fn corrupt_index_errors_and_sync_books_false_skips_remote_only() {
    let url = start_server();
    let dir_a = tmp("err_a");
    let dir_b = tmp("err_b");
    let file_a = dir_a.join("b.txt");
    std::fs::write(&file_a, b"abc").unwrap();

    let a = Storage::open_in_memory().unwrap();
    let b = Storage::open_in_memory().unwrap();
    a.upsert_book(&book("bk_x", file_a.to_str().unwrap()))
        .unwrap();

    let ca = cfg(&url, "A", ConflictPolicy::Silent);
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    reader_sync::test_connection(&WebDavConfig {
        root_path: "/not-created-yet".into(),
        ..ca.clone()
    })
    .unwrap();

    // Device B with sync_books = false does not import remote-only books.
    let mut cb = cfg(&url, "B", ConflictPolicy::Silent);
    cb.sync_books = false;
    let rb = reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    assert_eq!(rb.result.books_added, 0);
    assert!(b.get_book("bk_x").unwrap().is_none());

    // Corrupt index.json fails loudly instead of wiping remote index.
    let corrupt_path = dir_a.join("corrupt.bin");
    std::fs::write(&corrupt_path, b"{not-valid-json").unwrap();
    let client = reader_sync::client::WebDavClient::new(&ca).unwrap();
    client
        .put(
            "/sync/Reader/index.json",
            std::fs::read(&corrupt_path).unwrap(),
        )
        .unwrap();
    assert!(reader_sync::sync_all(&a, &ca, &dir_a).is_err());
    assert!(reader_sync::delete_remote_book(&a, &ca, "bk_x").is_err());
}

#[test]
fn delete_local_and_cloud_then_reimport_does_not_restore_old_progress() {
    let url = start_server();
    let dir_a = tmp("reimp_a");
    let file_a = dir_a.join("reimp.txt");
    std::fs::write(&file_a, b"Chapter 1\nHello reimport test content.").unwrap();

    let a = Storage::open_in_memory().unwrap();
    let initial = book("bk_reimp", file_a.to_str().unwrap());
    a.upsert_book(&initial).unwrap();
    a.upsert_progress(&progress("bk_reimp", 0.72, 1000, "A"))
        .unwrap();

    let ca = cfg(&url, "A", ConflictPolicy::Silent);
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();

    // Online local+cloud delete + purge, then re-import same book_id cleanly -> must stay at 0.0 even after sync.
    a.purge_book_data("bk_reimp").unwrap();
    a.soft_delete_book("bk_reimp", 1100, true, true).unwrap();
    reader_sync::delete_remote_book(&a, &ca, "bk_reimp").unwrap();

    let t_base = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64
        + 10_000;
    let mut reimported = book("bk_reimp", file_a.to_str().unwrap());
    reimported.created_at = t_base;
    reimported.updated_at = t_base;
    reimported.meta_updated_at = t_base;
    reimported.status_updated_at = t_base;
    a.upsert_book(&reimported).unwrap();

    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert!(a.get_progress("bk_reimp").unwrap().is_none());
    let b_after_online = a.get_book("bk_reimp").unwrap().unwrap();
    assert_eq!(b_after_online.progress_fraction, 0.0);
    assert_eq!(b_after_online.reading_status, ReadingStatus::Unread);

    // Offline queued cloud delete -> immediate re-import before sync -> pending cloud state reset prevents resurrecting old remote state.json.
    a.upsert_progress(&progress("bk_reimp", 0.85, t_base + 100, "A"))
        .unwrap();
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    a.purge_book_data("bk_reimp").unwrap();
    a.soft_delete_book("bk_reimp", t_base + 200, true, true)
        .unwrap();
    reader_sync::add_pending_cloud_delete(&a, "bk_reimp").unwrap();

    let mut reimported2 = book("bk_reimp", file_a.to_str().unwrap());
    reimported2.created_at = t_base + 300;
    reimported2.updated_at = t_base + 300;
    reimported2.meta_updated_at = t_base + 300;
    reimported2.status_updated_at = t_base + 300;
    a.upsert_book(&reimported2).unwrap();
    reader_sync::remove_pending_cloud_delete(&a, "bk_reimp").unwrap();
    reader_sync::add_pending_cloud_state_reset(&a, "bk_reimp").unwrap();

    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert!(a.get_progress("bk_reimp").unwrap().is_none());
    assert!(reader_sync::list_pending_cloud_state_resets(&a)
        .unwrap()
        .is_empty());
    let b_after_offline = a.get_book("bk_reimp").unwrap().unwrap();
    assert_eq!(b_after_offline.progress_fraction, 0.0);
    assert_eq!(b_after_offline.reading_status, ReadingStatus::Unread);
}

fn note(
    id: &str,
    book: &str,
    ty: reader_model::NoteType,
    loc: &str,
    at: i64,
) -> reader_model::BookNote {
    reader_model::BookNote {
        note_id: id.into(),
        book_id: book.into(),
        note_type: ty,
        section_index: 2,
        locator: loc.into(),
        quote_text: Some("q".into()),
        note_text: None,
        color: "yellow".into(),
        style: reader_model::HighlightStyle::Highlight,
        created_at: at,
        updated_at: at,
        deleted_at: None,
    }
}

#[test]
fn syncs_bookshelf_group_without_syncing_shelf_selection() {
    use reader_model::ShelfState;
    let url = start_server();
    let dir_a = tmp("shelf_a");
    let dir_b = tmp("shelf_b");
    let file_a = dir_a.join("book.txt");
    std::fs::write(&file_a, b"hello").unwrap();

    let a = Storage::open_in_memory().unwrap();
    let b = Storage::open_in_memory().unwrap();
    let mut bk = book("bk_shelf", file_a.to_str().unwrap());
    bk.description = Some("初版简介".into());
    bk.group_name = Some("小说".into());
    bk.status_updated_at = 300;
    a.upsert_book(&bk).unwrap();
    a.save_shelf_state(&ShelfState {
        selected_group: Some("小说".into()),
        sort_mode: Some("title_asc".into()),
        is_grid_view: Some(false),
        updated_at: 500,
    })
    .unwrap();
    b.save_shelf_state(&ShelfState {
        selected_group: Some("历史".into()),
        sort_mode: Some("updated_desc".into()),
        is_grid_view: Some(true),
        updated_at: 100,
    })
    .unwrap();

    let ca = cfg(&url, "A", ConflictPolicy::Silent);
    let cb = cfg(&url, "B", ConflictPolicy::Silent);
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    assert_eq!(
        b.get_book("bk_shelf")
            .unwrap()
            .unwrap()
            .group_name
            .as_deref(),
        Some("小说")
    );
    // Device B's local bookshelf selection must not be overwritten by device A.
    let shelf_b = b.get_shelf_state().unwrap();
    assert_eq!(shelf_b.selected_group.as_deref(), Some("历史"));
    assert_eq!(shelf_b.sort_mode.as_deref(), Some("updated_desc"));
    assert_eq!(shelf_b.is_grid_view, Some(true));

    assert_eq!(
        b.get_book("bk_shelf")
            .unwrap()
            .unwrap()
            .description
            .as_deref(),
        Some("初版简介")
    );
    // B changes the group and description later; A receives them.
    b.update_book_metadata(
        "bk_shelf",
        "Hello",
        "A",
        Some("修订后的云同步简介"),
        Some("科幻"),
        ReadingStatus::Unread,
        9_000,
    )
    .unwrap();
    reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    let synced_a = a.get_book("bk_shelf").unwrap().unwrap();
    assert_eq!(synced_a.group_name.as_deref(), Some("科幻"));
    assert_eq!(synced_a.description.as_deref(), Some("修订后的云同步简介"));

    // sync_shelf = false leaves local group untouched.
    let mut ca_off = ca.clone();
    ca_off.sync_shelf = false;
    b.update_book_metadata(
        "bk_shelf",
        "Hello",
        "A",
        Some("不应覆盖的简介"),
        Some("历史"),
        ReadingStatus::Unread,
        20_000,
    )
    .unwrap();
    reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    reader_sync::sync_all(&a, &ca_off, &dir_a).unwrap();
    assert_eq!(
        a.get_book("bk_shelf")
            .unwrap()
            .unwrap()
            .group_name
            .as_deref(),
        Some("科幻")
    );
}

#[test]
fn syncs_bookmarks_independently_and_dedupes_same_location() {
    use reader_model::NoteType;
    let url = start_server();
    let dir_a = tmp("bm_a");
    let dir_b = tmp("bm_b");
    let file_a = dir_a.join("book.txt");
    std::fs::write(&file_a, b"hello").unwrap();

    let a = Storage::open_in_memory().unwrap();
    let b = Storage::open_in_memory().unwrap();
    a.upsert_book(&book("bk_bm", file_a.to_str().unwrap()))
        .unwrap();

    let ca = cfg(&url, "A", ConflictPolicy::Silent);
    let cb = cfg(&url, "B", ConflictPolicy::Silent);
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    reader_sync::sync_all(&b, &cb, &dir_b).unwrap();

    // Both devices bookmark the same location with different ids, A also adds a highlight.
    a.upsert_note(&note("bm_a1", "bk_bm", NoteType::Bookmark, "char:10", 100))
        .unwrap();
    a.upsert_note(&note(
        "hl_a1",
        "bk_bm",
        NoteType::Highlight,
        "range:1:3",
        100,
    ))
    .unwrap();
    b.upsert_note(&note("bm_b1", "bk_bm", NoteType::Bookmark, "char:10", 200))
        .unwrap();

    // A syncs with notes disabled: only the bookmark travels.
    let mut ca_bm_only = ca.clone();
    ca_bm_only.sync_notes = false;
    reader_sync::sync_all(&a, &ca_bm_only, &dir_a).unwrap();
    reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();

    for s in [&a, &b] {
        let active: Vec<_> = s
            .list_notes("bk_bm", false)
            .unwrap()
            .into_iter()
            .filter(|n| n.note_type == NoteType::Bookmark)
            .collect();
        assert_eq!(
            active.len(),
            1,
            "duplicate bookmark must converge: {:?}",
            s.list_notes("bk_bm", true).unwrap()
        );
    }
    reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    assert_eq!(
        b.list_notes("bk_bm", false)
            .unwrap()
            .iter()
            .filter(|n| n.note_type == NoteType::Highlight)
            .count(),
        1
    );

    // Bookmark deletion propagates as tombstone.
    let keep = a
        .list_notes("bk_bm", false)
        .unwrap()
        .into_iter()
        .find(|n| n.note_type == NoteType::Bookmark)
        .unwrap();
    a.soft_delete_note(&keep.note_id, 50_000).unwrap();
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    assert!(b
        .list_notes("bk_bm", false)
        .unwrap()
        .iter()
        .all(|n| n.note_type != NoteType::Bookmark));

    // sync_bookmarks = false leaves bookmarks local.
    let mut cb_off = cb.clone();
    cb_off.sync_bookmarks = false;
    b.upsert_note(&note(
        "bm_b2",
        "bk_bm",
        NoteType::Bookmark,
        "char:99",
        60_000,
    ))
    .unwrap();
    reader_sync::sync_all(&b, &cb_off, &dir_b).unwrap();
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert!(a
        .list_notes("bk_bm", false)
        .unwrap()
        .iter()
        .all(|n| n.note_id != "bm_b2"));
}

#[test]
fn legacy_webdav_config_defaults_new_sync_flags_to_true() {
    let json = r#"{"enabled":true,"serverUrl":"u","username":"x","password":"","rootPath":"/","syncProgress":true,"syncNotes":false,"syncBooks":true,"conflictPolicy":"silent","deviceId":""}"#;
    let c: WebDavConfig = serde_json::from_str(json).unwrap();
    assert!(c.sync_bookmarks && c.sync_shelf && !c.sync_notes);
}

#[test]
fn sync_book_state_syncs_single_book_without_touching_others() {
    use reader_model::{BookNote, HighlightStyle, NoteType};

    let url = start_server();
    let dir_a = tmp("book_state_a");
    let dir_b = tmp("book_state_b");
    let file_a1 = dir_a.join("bk1.txt");
    let file_a2 = dir_a.join("bk2.txt");
    std::fs::write(&file_a1, b"hello 1").unwrap();
    std::fs::write(&file_a2, b"hello 2").unwrap();

    let a = Storage::open_in_memory().unwrap();
    let b = Storage::open_in_memory().unwrap();
    let ca = cfg(&url, "devA", ConflictPolicy::Silent);
    let cb = cfg(&url, "devB", ConflictPolicy::Silent);

    a.upsert_book(&book("bk1", file_a1.to_str().unwrap()))
        .unwrap();
    a.upsert_book(&book("bk2", file_a2.to_str().unwrap()))
        .unwrap();
    a.upsert_progress(&progress("bk1", 0.1, 2000, "devA"))
        .unwrap();
    a.upsert_progress(&progress("bk2", 0.2, 2000, "devA"))
        .unwrap();
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    reader_sync::sync_all(&b, &cb, &dir_b).unwrap();

    // Device A advances BOTH bk1 and bk2 and adds a highlight to bk1, then syncs.
    a.upsert_progress(&BookProgress {
        book_id: "bk1".into(),
        section_index: 4,
        locator: "char:450".into(),
        fraction: 0.65,
        page_current: 7,
        page_total: 10,
        updated_at: 9000,
        device_id: "devA".into(),
    })
    .unwrap();
    a.upsert_note(&BookNote {
        note_id: "n_bk1".into(),
        book_id: "bk1".into(),
        note_type: NoteType::Highlight,
        section_index: 4,
        locator: "range:10:20".into(),
        quote_text: Some("hello".into()),
        note_text: Some("world".into()),
        color: "yellow".into(),
        style: HighlightStyle::Highlight,
        created_at: 9000,
        updated_at: 9000,
        deleted_at: None,
    })
    .unwrap();
    a.upsert_progress(&BookProgress {
        book_id: "bk2".into(),
        section_index: 8,
        locator: "char:800".into(),
        fraction: 0.9,
        page_current: 9,
        page_total: 10,
        updated_at: 9000,
        device_id: "devA".into(),
    })
    .unwrap();
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();

    // Device B opens only bk1 -> calls lightweight sync_book_state("bk1").
    let out = reader_sync::sync_book_state(&b, &cb, "bk1").unwrap();
    assert_eq!(out.result.total_books, 1);
    assert_eq!(out.result.states_downloaded, 1);

    // bk1 progress + note are updated on B.
    let p1 = b.get_progress("bk1").unwrap().unwrap();
    assert_eq!(p1.section_index, 4);
    assert_eq!(p1.locator, "char:450");
    assert_eq!(b.list_notes("bk1", false).unwrap().len(), 1);

    // bk2 on B was NOT touched!
    let p2 = b.get_progress("bk2").unwrap().unwrap();
    assert_eq!(p2.section_index, 1);
    assert_eq!(p2.locator, "loc-0.2");
}

#[test]
fn etag_304_skips_unchanged_and_handles_local_edits() {
    let url = start_server();
    let dir_a = tmp("etag_a");
    let a = Storage::open(&dir_a.join("reader.db")).unwrap();
    let ca = cfg(&url, "devA", ConflictPolicy::Silent);

    let file1 = dir_a.join("books/b1.epub");
    let file2 = dir_a.join("books/b2.epub");
    std::fs::create_dir_all(file1.parent().unwrap()).unwrap();
    std::fs::write(&file1, b"epub-1").unwrap();
    std::fs::write(&file2, b"epub-2").unwrap();

    a.upsert_book(&book("b1", file1.to_str().unwrap())).unwrap();
    a.upsert_book(&book("b2", file2.to_str().unwrap())).unwrap();
    a.upsert_progress(&BookProgress {
        book_id: "b1".into(),
        section_index: 1,
        locator: "loc-1".into(),
        fraction: 0.2,
        page_current: 2,
        page_total: 10,
        updated_at: 1000,
        device_id: "devA".into(),
    })
    .unwrap();

    let first = reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert_eq!(first.result.files_uploaded, 2);
    assert_eq!(first.result.states_uploaded, 1);

    // Second sync with zero changes -> 304 fast-path hits cleanly.
    let second = reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert_eq!(second.result.files_uploaded, 0);
    assert_eq!(second.result.states_uploaded, 0);
    assert_eq!(second.result.states_downloaded, 0);
    assert!(second.result.failures.is_empty());

    // Local progress edit on b1 while remote is unchanged -> must still merge & upload b1.
    a.upsert_progress(&BookProgress {
        book_id: "b1".into(),
        section_index: 3,
        locator: "loc-3".into(),
        fraction: 0.6,
        page_current: 6,
        page_total: 10,
        updated_at: 2000,
        device_id: "devA".into(),
    })
    .unwrap();
    let third = reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert_eq!(third.result.states_uploaded, 1);
    assert_eq!(third.result.states_downloaded, 0);
    assert!(third.result.failures.is_empty());
}

#[test]
fn concurrent_multi_book_sync_and_streaming_download() {
    let url = start_server();
    let dir_a = tmp("conc_a");
    let dir_b = tmp("conc_b");
    let a = Storage::open(&dir_a.join("reader.db")).unwrap();
    let b = Storage::open(&dir_b.join("reader.db")).unwrap();
    let ca = cfg(&url, "devA", ConflictPolicy::Silent);
    let cb = cfg(&url, "devB", ConflictPolicy::Silent);

    std::fs::create_dir_all(dir_a.join("books")).unwrap();
    std::fs::create_dir_all(dir_a.join("covers")).unwrap();

    for i in 0..10 {
        let id = format!("bk_{i:02}");
        let fp = dir_a.join(format!("books/{id}.epub"));
        let cp = dir_a.join(format!("covers/{id}.jpg"));
        std::fs::write(&fp, format!("payload-{i}-{}", "x".repeat(128))).unwrap();
        std::fs::write(&cp, format!("cover-{i}")).unwrap();

        let mut bk = book(&id, fp.to_str().unwrap());
        bk.cover_path = Some(cp.to_str().unwrap().into());
        bk.cover_sha256 = Some(format!("sha_{i}"));
        a.upsert_book(&bk).unwrap();
        a.upsert_progress(&BookProgress {
            book_id: id.clone(),
            section_index: i as u32,
            locator: format!("loc-{i}"),
            fraction: (i as f64) * 0.08,
            page_current: i as u32 + 1,
            page_total: 10,
            updated_at: 1000 + i as i64,
            device_id: "devA".into(),
        })
        .unwrap();
        a.upsert_note(&note(
            &format!("n_{i}"),
            &id,
            reader_model::NoteType::Note,
            &format!("loc-{i}"),
            2000 + i as i64,
        ))
        .unwrap();
    }

    let up = reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert_eq!(up.result.files_uploaded, 10);
    assert_eq!(up.result.states_uploaded, 10);
    assert!(up.result.failures.is_empty());

    let down = reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    assert_eq!(down.result.books_added, 10);
    assert_eq!(down.result.states_downloaded, 10);
    assert_eq!(down.result.covers_synced, 10);
    assert!(down.result.failures.is_empty());

    for i in 0..10 {
        let id = format!("bk_{i:02}");
        assert_eq!(
            b.get_progress(&id).unwrap().unwrap().section_index,
            i as u32
        );
        assert_eq!(b.list_notes(&id, false).unwrap().len(), 1);
    }

    let dl_path = reader_sync::download_book(&b, &cb, "bk_05", &dir_b.join("books")).unwrap();
    assert_eq!(
        std::fs::read(&dl_path).unwrap(),
        format!("payload-5-{}", "x".repeat(128)).as_bytes()
    );
    assert!(!dir_b.join("books/bk_05.epub.part").exists());
}

#[test]
fn prompt_conflict_persists_across_304_syncs_until_resolved() {
    let url = start_server();
    let dir_a = tmp("prompt_304_a");
    let dir_b = tmp("prompt_304_b");
    let file_a = dir_a.join("b.txt");
    std::fs::write(&file_a, b"text").unwrap();

    let a = Storage::open(&dir_a.join("reader.db")).unwrap();
    let b = Storage::open(&dir_b.join("reader.db")).unwrap();
    let ca = cfg(&url, "devA", ConflictPolicy::Prompt);
    let cb = cfg(&url, "devB", ConflictPolicy::Prompt);

    a.upsert_book(&book("bk_p", file_a.to_str().unwrap()))
        .unwrap();
    a.upsert_progress(&BookProgress {
        book_id: "bk_p".into(),
        section_index: 1,
        locator: "loc-1".into(),
        fraction: 0.1,
        page_current: 1,
        page_total: 10,
        updated_at: 1000,
        device_id: "devA".into(),
    })
    .unwrap();
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    reader_sync::sync_all(&b, &cb, &dir_b).unwrap();

    // Device B reads to 50% and uploads.
    b.upsert_progress(&BookProgress {
        book_id: "bk_p".into(),
        section_index: 5,
        locator: "loc-5".into(),
        fraction: 0.5,
        page_current: 5,
        page_total: 10,
        updated_at: 2000,
        device_id: "devB".into(),
    })
    .unwrap();
    reader_sync::sync_all(&b, &cb, &dir_b).unwrap();

    // Device A syncs without resolving -> conflict must still be reported on repeated syncs.
    let c1 = reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert_eq!(c1.conflicts.len(), 1);
    let c2 = reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert_eq!(c2.conflicts.len(), 1);

    // Resolve using remote -> next sync has zero conflicts.
    reader_sync::resolve_conflict(&a, &ca, "bk_p", true).unwrap();
    let c3 = reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert!(c3.conflicts.is_empty());
    assert!((a.get_progress("bk_p").unwrap().unwrap().fraction - 0.5).abs() < 1e-6);
}

fn s3_cfg(endpoint: &str, bucket: &str, device: &str, policy: ConflictPolicy) -> WebDavConfig {
    WebDavConfig {
        enabled: true,
        backend: "s3".into(),
        server_url: String::new(),
        s3_endpoint: endpoint.into(),
        s3_region: "auto".into(),
        s3_bucket: bucket.into(),
        s3_access_key: "ak".into(),
        s3_secret_key: "sk".into(),
        s3_path_style: true,
        root_path: "/sync".into(),
        sync_progress: true,
        sync_bookmarks: true,
        sync_notes: true,
        sync_shelf: true,
        sync_books: true,
        conflict_policy: policy,
        device_id: device.into(),
        ..WebDavConfig::default()
    }
}

#[test]
fn s3_sync_book_state_works_without_server_url_and_skips_incomplete_config() {
    let bucket = "reader-bucket";
    let (endpoint, log) = start_s3_server(bucket);
    let dir_a = tmp("s3_state_a");
    let dir_b = tmp("s3_state_b");
    let file_a = dir_a.join("book.txt");
    std::fs::write(&file_a, b"s3 book content").unwrap();

    let a = Storage::open_in_memory().unwrap();
    let b = Storage::open_in_memory().unwrap();
    a.upsert_book(&book("bk_s3", file_a.to_str().unwrap()))
        .unwrap();
    a.upsert_progress(&progress("bk_s3", 0.15, 100, "A"))
        .unwrap();

    let ca = s3_cfg(&endpoint, bucket, "A", ConflictPolicy::Silent);
    let cb = s3_cfg(&endpoint, bucket, "B", ConflictPolicy::Silent);
    reader_sync::test_connection(&ca).unwrap();

    let up = reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert_eq!(up.result.files_uploaded, 1);
    assert_eq!(up.result.states_uploaded, 1);
    let down = reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    assert_eq!(down.result.books_added, 1);

    // Device A reads further and triggers lightweight single-book sync with empty `server_url`.
    a.upsert_progress(&progress("bk_s3", 0.65, 200, "A"))
        .unwrap();
    let pushed = reader_sync::sync_book_state(&a, &ca, "bk_s3").unwrap();
    assert_eq!(pushed.result.states_uploaded, 1);
    assert!(pushed.result.failures.is_empty());

    // Device B pulls single-book state via S3 with empty `server_url`.
    let pulled = reader_sync::sync_book_state(&b, &cb, "bk_s3").unwrap();
    assert_eq!(pulled.result.states_downloaded, 1);
    assert!((b.get_progress("bk_s3").unwrap().unwrap().fraction - 0.65).abs() < 1e-9);

    // Disabled or incomplete S3 config exits cleanly without making network calls.
    log.lock().unwrap().clear();
    let mut disabled = cb.clone();
    disabled.enabled = false;
    let out_disabled = reader_sync::sync_book_state(&b, &disabled, "bk_s3").unwrap();
    assert_eq!(out_disabled.result.total_books, 0);

    let mut incomplete = cb.clone();
    incomplete.s3_access_key = String::new();
    let out_incomplete = reader_sync::sync_book_state(&b, &incomplete, "bk_s3").unwrap();
    assert_eq!(out_incomplete.result.total_books, 0);
    assert!(log.lock().unwrap().is_empty(), "{:?}", log.lock().unwrap());
}

#[test]
fn cover_gets_avoided_when_unused_and_delete_remote_updates_index_cache() {
    let (url, log) = start_server_with_log(true);
    let dir_a = tmp("cov_del_a");
    let dir_b = tmp("cov_del_b");
    let file_nocover = dir_a.join("nocover.txt");
    let file_cover = dir_a.join("covered.txt");
    let cover_path = dir_a.join("cover.jpg");
    std::fs::write(&file_nocover, b"no cover book").unwrap();
    std::fs::write(&file_cover, b"covered book").unwrap();
    std::fs::write(&cover_path, b"jpeg-payload").unwrap();

    let a = Storage::open_in_memory().unwrap();
    let b = Storage::open_in_memory().unwrap();
    let ca = cfg(&url, "devA", ConflictPolicy::Silent);
    let cb = cfg(&url, "devB", ConflictPolicy::Silent);

    let bk_nocover = book("bk_nocover", file_nocover.to_str().unwrap());
    let mut bk_cover = book("bk_cover", file_cover.to_str().unwrap());
    bk_cover.cover_path = Some(cover_path.to_str().unwrap().into());
    bk_cover.cover_sha256 = Some("sha_cov_1".into());
    a.upsert_book(&bk_nocover).unwrap();
    a.upsert_book(&bk_cover).unwrap();

    let ra = reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert_eq!(ra.result.files_uploaded, 2);
    assert_eq!(ra.result.covers_synced, 1);

    // Device B first sync: skips coverless book's cover.jpg and only fetches covered book's cover.
    log.lock().unwrap().clear();
    let rb = reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    assert_eq!(rb.result.books_added, 2);
    assert_eq!(rb.result.covers_synced, 1);
    {
        let reqs = log.lock().unwrap();
        assert!(
            !reqs
                .iter()
                .any(|(m, p, _)| m == "GET" && p.ends_with("/bk_nocover/cover.jpg")),
            "coverless book should not issue GET cover.jpg: {reqs:?}"
        );
        let cov_gets = reqs
            .iter()
            .filter(|(m, p, _)| m == "GET" && p.ends_with("/bk_cover/cover.jpg"))
            .count();
        assert_eq!(cov_gets, 1, "{reqs:?}");
    }

    // Device B downloads both books: neither should issue cover.jpg GET (one has no cover, one already exists).
    log.lock().unwrap().clear();
    reader_sync::download_book(&b, &cb, "bk_nocover", &dir_b.join("books")).unwrap();
    reader_sync::download_book(&b, &cb, "bk_cover", &dir_b.join("books")).unwrap();
    {
        let reqs = log.lock().unwrap();
        assert!(
            !reqs
                .iter()
                .any(|(m, p, _)| m == "GET" && p.ends_with("/cover.jpg")),
            "download_book unexpectedly re-fetched cover.jpg: {reqs:?}"
        );
    }

    // If local cover file for bk_cover goes missing, download_book falls back to fetching cover.jpg.
    let local_cover_b = b.get_book("bk_cover").unwrap().unwrap().cover_path.unwrap();
    std::fs::remove_file(&local_cover_b).unwrap();
    log.lock().unwrap().clear();
    reader_sync::download_book(&b, &cb, "bk_cover", &dir_b.join("books")).unwrap();
    {
        let reqs = log.lock().unwrap();
        assert!(
            reqs.iter()
                .any(|(m, p, st)| m == "GET" && p.ends_with("/bk_cover/cover.jpg") && *st == 200),
            "expected fallback GET cover.jpg when local cover is missing: {reqs:?}"
        );
        assert!(std::path::Path::new(&local_cover_b).is_file());
    }

    // Device A deletes bk_cover remotely -> uses 304 on cached index.json without redundant MKCOL,
    // updates index cache ETag -> next sync_all also hits 304 on index.json.
    a.soft_delete_book("bk_cover", 9_999, true, true).unwrap();
    log.lock().unwrap().clear();
    reader_sync::delete_remote_book(&a, &ca, "bk_cover").unwrap();
    {
        let del_reqs = log.lock().unwrap();
        assert!(
            del_reqs
                .iter()
                .any(|(m, p, st)| m == "GET" && p == "/sync/Reader/index.json" && *st == 304),
            "expected delete_remote_book to hit 304 on cached index.json: {del_reqs:?}"
        );
        assert!(
            !del_reqs.iter().any(|(m, _, _)| m == "MKCOL"),
            "expected delete_remote_book to skip redundant MKCOL: {del_reqs:?}"
        );
    }
    log.lock().unwrap().clear();
    let ra_after = reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert!(ra_after.result.failures.is_empty());
    let reqs = log.lock().unwrap().clone();
    assert!(
        reqs.iter()
            .any(|(m, p, st)| m == "GET" && p == "/sync/Reader/index.json" && *st == 304),
        "expected 304 on index.json after delete_remote_book: {reqs:?}"
    );
    assert!(
        !reqs.iter().any(|(m, _, _)| m == "PUT"),
        "expected zero PUTs after delete_remote_book: {reqs:?}"
    );
}

#[test]
fn note_only_sync_hits_304_fast_path_and_handles_missing_put_etag() {
    use reader_model::{BookNote, HighlightStyle, NoteType};

    // Part 1: note-only download updates local_sig so next sync hits 304 without PUTs.
    let (url, log) = start_server_with_log(true);
    let dir_a = tmp("note_fast_a");
    let dir_b = tmp("note_fast_b");
    let file_a = dir_a.join("book.txt");
    std::fs::write(&file_a, b"note sync text").unwrap();

    let a = Storage::open_in_memory().unwrap();
    let b = Storage::open_in_memory().unwrap();
    let ca = cfg(&url, "devA", ConflictPolicy::Silent);
    let cb = cfg(&url, "devB", ConflictPolicy::Silent);

    a.upsert_book(&book("bk_n", file_a.to_str().unwrap()))
        .unwrap();
    a.upsert_progress(&progress("bk_n", 0.2, 100, "devA"))
        .unwrap();
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    reader_sync::sync_all(&b, &cb, &dir_b).unwrap();

    // Device A adds only a note (progress unchanged).
    a.upsert_note(&BookNote {
        note_id: "hl_1".into(),
        book_id: "bk_n".into(),
        note_type: NoteType::Highlight,
        section_index: 0,
        locator: "range:0:4".into(),
        quote_text: Some("note".into()),
        note_text: None,
        color: "yellow".into(),
        style: HighlightStyle::Highlight,
        created_at: 200,
        updated_at: 200,
        deleted_at: None,
    })
    .unwrap();
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();

    let b_dl = reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    assert_eq!(b_dl.result.states_downloaded, 1);
    assert_eq!(b.list_notes("bk_n", false).unwrap().len(), 1);

    log.lock().unwrap().clear();
    let b_idle = reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    assert_eq!(b_idle.result.states_downloaded, 0);
    assert_eq!(b_idle.result.states_uploaded, 0);
    {
        let reqs = log.lock().unwrap();
        assert!(
            reqs.iter().any(|(m, p, st)| m == "GET"
                && p == "/sync/Reader/books/bk_n/state.json"
                && *st == 304),
            "expected 304 on state.json after note-only download: {reqs:?}"
        );
        assert!(
            !reqs.iter().any(|(m, _, _)| m == "PUT"),
            "idle sync after note-only download issued PUT: {reqs:?}"
        );
    }

    // Part 2: note-only upload when PUT omits ETag clears stale cache and recovers fresh ETag cleanly.
    let (url_no_put_etag, log2) = start_server_with_log(false);
    let dir_c = tmp("note_no_put_etag");
    let file_c = dir_c.join("book.txt");
    std::fs::write(&file_c, b"no put etag").unwrap();
    let c = Storage::open_in_memory().unwrap();
    let cc = cfg(&url_no_put_etag, "devC", ConflictPolicy::Silent);

    c.upsert_book(&book("bk_noetag", file_c.to_str().unwrap()))
        .unwrap();
    c.upsert_progress(&progress("bk_noetag", 0.3, 100, "devC"))
        .unwrap();
    // Initial sync uploads state.json (PUT omits ETag); second sync gets 200 + ETag and caches it.
    reader_sync::sync_all(&c, &cc, &dir_c).unwrap();
    reader_sync::sync_all(&c, &cc, &dir_c).unwrap();

    // Add note only (progress unchanged) and sync -> PUT omits ETag, so cache must not keep stale ETag.
    c.upsert_note(&BookNote {
        note_id: "hl_noetag".into(),
        book_id: "bk_noetag".into(),
        note_type: NoteType::Note,
        section_index: 0,
        locator: "range:1:5".into(),
        quote_text: Some("put".into()),
        note_text: Some("note".into()),
        color: "blue".into(),
        style: HighlightStyle::Underline,
        created_at: 300,
        updated_at: 300,
        deleted_at: None,
    })
    .unwrap();
    let up = reader_sync::sync_all(&c, &cc, &dir_c).unwrap();
    assert_eq!(up.result.states_uploaded, 1);

    // Next sync recovers fresh ETag via 200 GET, and the sync after that hits 304 cleanly.
    log2.lock().unwrap().clear();
    reader_sync::sync_all(&c, &cc, &dir_c).unwrap();
    {
        let reqs = log2.lock().unwrap();
        assert!(
            reqs.iter().any(|(m, p, st)| {
                m == "GET" && p == "/sync/Reader/books/bk_noetag/state.json" && *st == 200
            }),
            "expected 200 GET to recover fresh ETag: {reqs:?}"
        );
        assert!(!reqs.iter().any(|(m, _, _)| m == "PUT"), "{reqs:?}");
    }

    log2.lock().unwrap().clear();
    reader_sync::sync_all(&c, &cc, &dir_c).unwrap();
    {
        let reqs = log2.lock().unwrap();
        assert!(
            reqs.iter().any(|(m, p, st)| {
                m == "GET" && p == "/sync/Reader/books/bk_noetag/state.json" && *st == 304
            }),
            "expected 304 on state.json after ETag recovery: {reqs:?}"
        );
    }
}

#[test]
fn s3_prescan_eliminates_state_gets_skips_unread_and_handles_pagination_and_prompt() {
    let bucket = "reader-bucket";
    // Set max_list_keys = 2 to exercise ContinuationToken pagination across 8+ objects.
    let (endpoint, log) = start_s3_server_with_max_keys(bucket, 2);
    let dir_a = tmp("s3_prescan_a");
    let dir_b = tmp("s3_prescan_b");
    std::fs::create_dir_all(dir_a.join("books")).unwrap();

    let a = Storage::open(&dir_a.join("reader.db")).unwrap();
    let b = Storage::open(&dir_b.join("reader.db")).unwrap();
    let ca = s3_cfg(&endpoint, bucket, "devA", ConflictPolicy::Silent);
    let cb = s3_cfg(&endpoint, bucket, "devB", ConflictPolicy::Silent);

    for i in 0..5 {
        let id = format!("bk_{i}");
        let fp = dir_a.join(format!("books/{id}.txt"));
        std::fs::write(&fp, format!("content {i}")).unwrap();
        a.upsert_book(&book(&id, fp.to_str().unwrap())).unwrap();
        if i < 3 {
            a.upsert_progress(&progress(
                &id,
                0.2 + 0.1 * i as f64,
                1000 + i as i64,
                "devA",
            ))
            .unwrap();
        }
    }

    let up = reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert_eq!(up.result.files_uploaded, 5);
    assert_eq!(up.result.states_uploaded, 3);

    // Device B first sync: fetches only the 3 existing state.json files (zero 404s for bk_3/bk_4).
    log.lock().unwrap().clear();
    let down = reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    assert_eq!(down.result.books_added, 5);
    assert_eq!(down.result.states_downloaded, 3);
    {
        let reqs = log.lock().unwrap();
        let state_gets: Vec<_> = reqs
            .iter()
            .filter(|(m, p, _)| m == "GET" && p.ends_with("/state.json"))
            .collect();
        assert_eq!(state_gets.len(), 3, "expected 0 404 state GETs: {reqs:?}");
        assert!(
            state_gets.iter().all(|(_, _, st)| *st == 200),
            "{state_gets:?}"
        );
    }

    // Idle sync on B: 0 GET state.json requests (index.json 304 + paginated ListObjectsV2 only).
    log.lock().unwrap().clear();
    let idle = reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    assert_eq!(idle.result.states_downloaded, 0);
    assert_eq!(idle.result.states_uploaded, 0);
    {
        let reqs = log.lock().unwrap();
        assert!(
            !reqs
                .iter()
                .any(|(m, p, _)| m == "GET" && p.ends_with("/state.json")),
            "idle S3 sync should issue zero state.json GETs: {reqs:?}"
        );
    }

    // Local-only edit on A (bk_1): skips GET state.json and directly PUTs using cached remote state.
    a.upsert_progress(&progress("bk_1", 0.55, 2000, "devA"))
        .unwrap();
    log.lock().unwrap().clear();
    let local_up = reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    assert_eq!(local_up.result.states_uploaded, 1);
    {
        let reqs = log.lock().unwrap();
        assert!(
            !reqs
                .iter()
                .any(|(m, p, _)| m == "GET" && p.ends_with("/state.json")),
            "local-only edit should skip GET state.json before PUT: {reqs:?}"
        );
        assert!(reqs.iter().any(|(m, p, st)| m == "PUT"
            && p == "/sync/Reader/books/bk_1/state.json"
            && *st == 200));
    }

    // Device B syncs: only bk_1's ETag changed, so B issues GET ONLY for bk_1.
    log.lock().unwrap().clear();
    let remote_dl = reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    assert_eq!(remote_dl.result.states_downloaded, 1);
    {
        let reqs = log.lock().unwrap();
        let state_gets: Vec<_> = reqs
            .iter()
            .filter(|(m, p, _)| m == "GET" && p.ends_with("/state.json"))
            .map(|(_, p, st)| (p.clone(), *st))
            .collect();
        assert_eq!(
            state_gets,
            vec![("/sync/Reader/books/bk_1/state.json".to_string(), 200)]
        );
    }
    assert!((b.get_progress("bk_1").unwrap().unwrap().fraction - 0.55).abs() < 1e-9);

    // Prompt conflict must still re-report across subsequent S3 pre-scan syncs until resolved.
    let cb_prompt = s3_cfg(&endpoint, bucket, "devB", ConflictPolicy::Prompt);
    a.upsert_progress(&progress("bk_0", 0.85, 5000, "devA"))
        .unwrap();
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    b.upsert_progress(&progress("bk_0", 0.4, 3000, "devB"))
        .unwrap();
    let c1 = reader_sync::sync_all(&b, &cb_prompt, &dir_b).unwrap();
    assert_eq!(c1.conflicts.len(), 1);
    let c2 = reader_sync::sync_all(&b, &cb_prompt, &dir_b).unwrap();
    assert_eq!(c2.conflicts.len(), 1);
}

#[test]
fn webdav_depth_infinity_prescan_and_fallbacks_work() {
    // 1. Full Depth: infinity support -> 0 GET state.json on idle multi-book sync.
    let (url_full, log_full) = start_server_with_depth_mode(DepthInfinityMode::Full);
    let dir_a = tmp("dav_inf_a");
    let dir_b = tmp("dav_inf_b");
    std::fs::create_dir_all(dir_a.join("books")).unwrap();
    let a = Storage::open(&dir_a.join("reader.db")).unwrap();
    let b = Storage::open(&dir_b.join("reader.db")).unwrap();
    let ca = cfg(&url_full, "devA", ConflictPolicy::Silent);
    let cb = cfg(&url_full, "devB", ConflictPolicy::Silent);

    for i in 0..3 {
        let id = format!("bk_{i}");
        let fp = dir_a.join(format!("books/{id}.txt"));
        std::fs::write(&fp, format!("data {i}")).unwrap();
        a.upsert_book(&book(&id, fp.to_str().unwrap())).unwrap();
        if i < 2 {
            a.upsert_progress(&progress(&id, 0.25, 1000 + i as i64, "devA"))
                .unwrap();
        }
    }
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    reader_sync::sync_all(&b, &cb, &dir_b).unwrap();

    let client_b = reader_sync::RemoteClient::new(&cb).unwrap();
    log_full.lock().unwrap().clear();
    let idle = reader_sync::sync_all_with_client(&b, &cb, &client_b, &dir_b).unwrap();
    assert_eq!(idle.result.states_downloaded, 0);
    assert_eq!(idle.result.states_uploaded, 0);
    {
        let reqs = log_full.lock().unwrap();
        assert!(
            reqs.iter()
                .any(|(m, p, st)| m == "PROPFIND" && p == "/sync/Reader/books" && *st == 207),
            "{reqs:?}"
        );
        assert!(
            !reqs
                .iter()
                .any(|(m, p, _)| m == "GET" && p.ends_with("/state.json")),
            "Depth: infinity idle sync should skip all GET state.json: {reqs:?}"
        );
    }

    // 2. 403 Forbidden fallback -> marks unsupported in client and skips PROPFIND next sync.
    let (url_403, log_403) = start_server_with_depth_mode(DepthInfinityMode::Forbidden403);
    let dir_c = tmp("dav_403_a");
    let dir_d = tmp("dav_403_b");
    std::fs::create_dir_all(dir_c.join("books")).unwrap();
    let c = Storage::open(&dir_c.join("reader.db")).unwrap();
    let d = Storage::open(&dir_d.join("reader.db")).unwrap();
    let cc = cfg(&url_403, "devC", ConflictPolicy::Silent);
    let cd = cfg(&url_403, "devD", ConflictPolicy::Silent);
    for i in 0..2 {
        let id = format!("bk_{i}");
        let fp = dir_c.join(format!("books/{id}.txt"));
        std::fs::write(&fp, format!("data {i}")).unwrap();
        c.upsert_book(&book(&id, fp.to_str().unwrap())).unwrap();
        c.upsert_progress(&progress(&id, 0.3, 1000, "devC"))
            .unwrap();
    }
    reader_sync::sync_all(&c, &cc, &dir_c).unwrap();
    let client_d = reader_sync::RemoteClient::new(&cd).unwrap();
    log_403.lock().unwrap().clear();
    let first_403 = reader_sync::sync_all_with_client(&d, &cd, &client_d, &dir_d).unwrap();
    assert_eq!(first_403.result.states_downloaded, 2);
    {
        let reqs = log_403.lock().unwrap();
        assert_eq!(
            reqs.iter()
                .filter(|(m, p, st)| m == "PROPFIND" && p == "/sync/Reader/books" && *st == 403)
                .count(),
            1
        );
    }
    log_403.lock().unwrap().clear();
    let second_403 = reader_sync::sync_all_with_client(&d, &cd, &client_d, &dir_d).unwrap();
    assert_eq!(second_403.result.states_downloaded, 0);
    {
        let reqs = log_403.lock().unwrap();
        assert!(
            !reqs.iter().any(|(m, _, _)| m == "PROPFIND"),
            "cached unsupported client should not retry PROPFIND: {reqs:?}"
        );
        assert_eq!(
            reqs.iter()
                .filter(|(m, p, st)| m == "GET" && p.ends_with("/state.json") && *st == 304)
                .count(),
            2
        );
    }

    // 3. Silent Depth: 1 clamp fallback -> detects clamp and still downloads states via GET.
    let (url_clamp, log_clamp) = start_server_with_depth_mode(DepthInfinityMode::ClampedDepth1);
    let dir_e = tmp("dav_clamp_a");
    let dir_f = tmp("dav_clamp_b");
    std::fs::create_dir_all(dir_e.join("books")).unwrap();
    let e = Storage::open(&dir_e.join("reader.db")).unwrap();
    let f = Storage::open(&dir_f.join("reader.db")).unwrap();
    let ce = cfg(&url_clamp, "devE", ConflictPolicy::Silent);
    let cf = cfg(&url_clamp, "devF", ConflictPolicy::Silent);
    for i in 0..2 {
        let id = format!("bk_{i}");
        let fp = dir_e.join(format!("books/{id}.txt"));
        std::fs::write(&fp, format!("data {i}")).unwrap();
        e.upsert_book(&book(&id, fp.to_str().unwrap())).unwrap();
        e.upsert_progress(&progress(&id, 0.4, 1000, "devE"))
            .unwrap();
    }
    reader_sync::sync_all(&e, &ce, &dir_e).unwrap();
    let client_f = reader_sync::RemoteClient::new(&cf).unwrap();
    let first_clamp = reader_sync::sync_all_with_client(&f, &cf, &client_f, &dir_f).unwrap();
    assert_eq!(first_clamp.result.states_downloaded, 2);
    assert!((f.get_progress("bk_0").unwrap().unwrap().fraction - 0.4).abs() < 1e-9);
    log_clamp.lock().unwrap().clear();
    reader_sync::sync_all_with_client(&f, &cf, &client_f, &dir_f).unwrap();
    assert!(
        !log_clamp
            .lock()
            .unwrap()
            .iter()
            .any(|(m, _, _)| m == "PROPFIND"),
        "clamped Depth: 1 detection should persist in client"
    );
}

#[test]
fn sync_library_changes_skips_state_scans_and_processes_pending_resets() {
    let (url, log) = start_server_with_depth_mode(DepthInfinityMode::Forbidden403);
    let dir_a = tmp("lib_only_a");
    std::fs::create_dir_all(dir_a.join("books")).unwrap();
    let a = Storage::open(&dir_a.join("reader.db")).unwrap();
    let ca = cfg(&url, "devA", ConflictPolicy::Silent);

    let f1 = dir_a.join("books/bk_existing.txt");
    std::fs::write(&f1, b"existing book").unwrap();
    a.upsert_book(&book("bk_existing", f1.to_str().unwrap()))
        .unwrap();
    a.upsert_progress(&progress("bk_existing", 0.5, 1000, "devA"))
        .unwrap();
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();

    // Add a new book locally + queue a pending state reset on another book, then run library-only sync.
    let f2 = dir_a.join("books/bk_new.txt");
    std::fs::write(&f2, b"new imported book").unwrap();
    a.upsert_book(&book("bk_new", f2.to_str().unwrap()))
        .unwrap();

    let f3 = dir_a.join("books/bk_reset.txt");
    std::fs::write(&f3, b"reimported").unwrap();
    a.upsert_book(&book("bk_reset", f3.to_str().unwrap()))
        .unwrap();
    reader_sync::add_pending_cloud_state_reset(&a, "bk_reset").unwrap();

    log.lock().unwrap().clear();
    let res = reader_sync::sync_library_changes(&a, &ca, &dir_a).unwrap();
    assert_eq!(res.result.files_uploaded, 2);
    assert_eq!(res.result.states_uploaded, 0);
    assert_eq!(res.result.states_downloaded, 0);
    assert!(reader_sync::list_pending_cloud_state_resets(&a)
        .unwrap()
        .is_empty());

    let reqs = log.lock().unwrap();
    assert!(
        !reqs
            .iter()
            .any(|(m, p, _)| m == "GET" && p.ends_with("/state.json")),
        "library-only sync must not GET state.json: {reqs:?}"
    );
    assert!(
        !reqs.iter().any(|(m, _, _)| m == "PROPFIND"),
        "library-only sync must not PROPFIND books/: {reqs:?}"
    );
    assert!(
        reqs.iter()
            .any(|(m, p, _)| m == "DELETE" && p == "/sync/Reader/books/bk_reset/state.json"),
        "library-only sync must still execute pending state resets: {reqs:?}"
    );
}

#[test]
fn download_retries_on_truncated_response_body() {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let payload: Vec<u8> = (0u8..100).collect();
    let payload_srv = payload.clone();
    let attempts = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let attempts_srv = Arc::clone(&attempts);
    let saw_range = Arc::new(std::sync::atomic::AtomicBool::new(false));
    let saw_range_srv = Arc::clone(&saw_range);

    std::thread::spawn(move || {
        for stream in listener.incoming().take(2) {
            let Ok(mut stream) = stream else { break };
            let mut tmp = [0u8; 4096];
            let read_n = stream.read(&mut tmp).unwrap_or(0);
            let req_text = String::from_utf8_lossy(&tmp[..read_n]).to_ascii_lowercase();
            let n = attempts_srv.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            if n == 0 {
                let header = format!(
                    "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    payload_srv.len()
                );
                let _ = stream.write_all(header.as_bytes());
                // Simulate mid-body connection drop ("request or response body error").
                let _ = stream.write_all(&payload_srv[..10]);
            } else {
                if req_text.contains("range: bytes=10-") {
                    saw_range_srv.store(true, std::sync::atomic::Ordering::SeqCst);
                }
                let rem = &payload_srv[10..];
                let header = format!(
                    "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 10-{}/{}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    payload_srv.len() - 1,
                    payload_srv.len(),
                    rem.len()
                );
                let _ = stream.write_all(header.as_bytes());
                let _ = stream.write_all(rem);
            }
            let _ = stream.flush();
        }
    });

    let dir = tmp("retry_body");
    let dest = dir.join("book.txt");
    let url = format!("http://127.0.0.1:{port}");
    let c = cfg(&url, "devA", ConflictPolicy::Silent);
    let written = reader_sync::download_to(&c, "/books/book.txt", &dest).unwrap();
    assert_eq!(written, 100);
    assert_eq!(std::fs::read(&dest).unwrap(), payload);
    assert_eq!(attempts.load(std::sync::atomic::Ordering::SeqCst), 2);
    assert!(
        saw_range.load(std::sync::atomic::Ordering::SeqCst),
        "retry should resume with Range: bytes=10-"
    );
}

// ---- browser-extension site books (web:<host>) ------------------------------

/// A device with **no imported books at all** must still pull its web vocabulary.
///
/// This is the scenario that used to deadlock: site books are deliberately kept
/// out of `index.json`, and the local `books` table starts empty, so the only
/// way to learn about `books/web:*/state.json` is to list the remote `books/`
/// directory. It must happen before the `!active_books.is_empty()` gate, and the
/// `books` row must exist before `vocab_entries` is written (foreign key).
#[test]
fn zero_shelf_device_discovers_web_site_books() {
    let (url, log) = start_server_with_log(true);
    let dir_a = tmp("web_zero_a");
    let dir_b = tmp("web_zero_b");
    let file_a = dir_a.join("book.txt");
    std::fs::write(&file_a, b"seed").unwrap();

    let a = Storage::open_in_memory().unwrap();
    let ca = cfg(&url, "devA", ConflictPolicy::Silent);
    a.upsert_book(&book("bk_seed", file_a.to_str().unwrap()))
        .unwrap();
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();

    // Device A: collect one word from a browser page (site book + source).
    let mut site = reader_model::web_site_book("web:medium.com", 100);
    site.book_id = "web:medium.com".into();
    a.upsert_book(&site).unwrap();
    a.vocab_add_entry(
        "e_web_1",
        "ubiquitous",
        "ubiquitous",
        "web:medium.com",
        0,
        "web|https://medium.com/@u/post|p3f2a1b8|How I Learned Rust",
        "It was ubiquitous in the codebase.",
        100,
    )
    .unwrap();
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();

    // Device B is brand new: no books, no index merge to lean on.
    let b = Storage::open_in_memory().unwrap();
    let cb = cfg(&url, "devB", ConflictPolicy::Silent);
    log.lock().unwrap().clear();
    let pulled = reader_sync::sync_all(&b, &cb, &dir_b).unwrap();

    // Site books must not be reported as "books added": they never appear on
    // any shelf, so the sync log would contradict the library count.
    assert_eq!(
        pulled.result.books_added, 1,
        "only the seeded real book may be counted"
    );

    // The remote `books/` directory is enumerated exactly once per sync.
    let propfinds = log
        .lock()
        .unwrap()
        .iter()
        .filter(|(m, p, _)| m == "PROPFIND" && p == "/sync/Reader/books")
        .count();
    assert_eq!(propfinds, 1, "listing must not be requested twice");

    // The site book row was materialized and the source came through.
    let site_row = b
        .get_book("web:medium.com")
        .unwrap()
        .expect("site book row");
    assert_eq!(site_row.title, "medium.com");
    assert_eq!(
        site_row.group_name.as_deref(),
        Some(reader_model::WEB_SITE_GROUP)
    );
    assert!(site_row.local_path.is_none());
    assert!(!site_row.has_file_on_remote);

    let entries = b.vocab_entries_for_lemma("ubiquitous").unwrap();
    assert_eq!(entries.len(), 1);
    assert_eq!(entries[0].book_id, "web:medium.com");

    // The library surfaces stay clean: only the seeded real book is listed,
    // and the site book neither counts nor offers a shelf filter.
    let listed: Vec<String> = b
        .list_books(&reader_storage::LibraryQuery::default())
        .unwrap()
        .into_iter()
        .map(|r| r.book_id)
        .collect();
    assert_eq!(listed, vec!["bk_seed".to_string()]);
    assert_eq!(b.count_active_books().unwrap(), 1);
    assert!(!b
        .list_groups()
        .unwrap()
        .iter()
        .any(|g| g == reader_model::WEB_SITE_GROUP));
}

/// Site books must never be written into `index.json`, and any entry that
/// leaked there earlier must be dropped from the merge.
#[test]
fn web_site_books_are_excluded_from_the_remote_index() {
    let (url, _log) = start_server_with_log(true);
    let dir_a = tmp("web_index_a");
    let dir_b = tmp("web_index_b");
    let file_a = dir_a.join("book.txt");
    std::fs::write(&file_a, b"seed").unwrap();

    let a = Storage::open_in_memory().unwrap();
    let ca = cfg(&url, "devA", ConflictPolicy::Silent);
    a.upsert_book(&book("bk_seed", file_a.to_str().unwrap()))
        .unwrap();
    a.upsert_book(&reader_model::web_site_book("web:example.org", 100))
        .unwrap();
    // A site book only reaches the remote through a source; without one there is
    // no `books/<id>/state.json` to list.
    a.vocab_add_entry(
        "e_web_idx",
        "run",
        "run",
        "web:example.org",
        0,
        "web|https://example.org/a|p9|Example Page",
        "A run.",
        100,
    )
    .unwrap();
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();

    // A second device must not resurrect it as an ordinary book either: any
    // leaked index entry is stripped before the merge, and the discovery pass
    // is what creates the row (with its group intact).
    let b = Storage::open_in_memory().unwrap();
    let cb = cfg(&url, "devB", ConflictPolicy::Silent);
    reader_sync::sync_all(&b, &cb, &dir_b).unwrap();
    let all = b
        .list_books(&reader_storage::LibraryQuery {
            include_deleted: true,
            include_web_sites: true,
            ..Default::default()
        })
        .unwrap();
    let row = all
        .iter()
        .find(|r| r.book_id == "web:example.org")
        .expect("site book row must still exist after the index merge");
    assert_eq!(
        row.group_name.as_deref(),
        Some(reader_model::WEB_SITE_GROUP),
        "site book lost its group and would show up on the shelf"
    );
    assert!(row.local_path.is_none());

    // Re-syncing from the device that owns the site book must not push it into
    // the index either; the row stays a site book everywhere.
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();
    let again = a.get_book("web:example.org").unwrap().unwrap();
    assert_eq!(
        again.group_name.as_deref(),
        Some(reader_model::WEB_SITE_GROUP)
    );
}

/// The S3 backend discovers site books through `ListObjectsV2 prefix=books/`.
///
/// Mirrors `zero_shelf_device_discovers_web_site_books` for the other remote
/// backend, including pagination (the mock is configured with `max_keys = 2`).
#[test]
fn s3_zero_shelf_device_discovers_web_site_books_across_pages() {
    let bucket = "reader-bucket";
    let (endpoint, _log) = start_s3_server_with_max_keys(bucket, 2);
    let dir_a = tmp("s3_web_a");
    let dir_b = tmp("s3_web_b");
    std::fs::create_dir_all(dir_a.join("books")).unwrap();

    let a = Storage::open(&dir_a.join("reader.db")).unwrap();
    let dirbook = dir_a.join("books/seed.txt");
    std::fs::write(&dirbook, b"seed").unwrap();
    let ca = s3_cfg(&endpoint, bucket, "devA", ConflictPolicy::Silent);
    a.upsert_book(&book("bk_seed", dirbook.to_str().unwrap()))
        .unwrap();

    // Three different sites so the object list spans several pages.
    for (i, host) in ["medium.com", "zenn.dev", "example.org"].iter().enumerate() {
        let site = format!("web:{host}");
        a.upsert_book(&reader_model::web_site_book(&site, 100))
            .unwrap();
        a.vocab_add_entry(
            &format!("e_web_{i}"),
            "ubiquitous",
            "ubiquitous",
            &site,
            0,
            &format!("web|https://{host}/a|p{i}|Page {i}"),
            "It was ubiquitous.",
            100,
        )
        .unwrap();
    }
    reader_sync::sync_all(&a, &ca, &dir_a).unwrap();

    // Brand-new device, no local books.
    let b = Storage::open_in_memory().unwrap();
    let cb = s3_cfg(&endpoint, bucket, "devB", ConflictPolicy::Silent);
    let pulled = reader_sync::sync_all(&b, &cb, &dir_b).unwrap();

    assert_eq!(pulled.result.books_added, 1, "only bk_seed counts");
    for host in ["medium.com", "zenn.dev", "example.org"] {
        let id = format!("web:{host}");
        let row = b
            .get_book(&id)
            .unwrap()
            .unwrap_or_else(|| panic!("site book {id} not discovered"));
        assert_eq!(row.title, *host);
        assert_eq!(
            row.group_name.as_deref(),
            Some(reader_model::WEB_SITE_GROUP)
        );
        assert!(row.local_path.is_none());
    }
    assert_eq!(b.vocab_entries_for_lemma("ubiquitous").unwrap().len(), 3);
}
