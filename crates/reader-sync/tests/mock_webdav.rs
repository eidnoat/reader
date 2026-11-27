use std::collections::{BTreeMap, BTreeSet};
use std::io::{Read, Write};
use std::net::TcpListener;
use std::sync::{Arc, Mutex};

use reader_model::{Book, BookFormat, BookProgress, ConflictPolicy, ReadingStatus, WebDavConfig};
use reader_storage::Storage;

#[derive(Default)]
struct Dav {
    files: BTreeMap<String, Vec<u8>>,
    dirs: BTreeSet<String>,
}

fn pct_decode(s: &str) -> String {
    percent_encoding::percent_decode_str(s)
        .decode_utf8_lossy()
        .to_string()
}

fn start_server() -> String {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let dav = Arc::new(Mutex::new(Dav::default()));
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { continue };
            let dav = dav.clone();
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
                let body = buf[header_end..].to_vec();
                // Server is mounted under /dav
                let path = pct_decode(&raw_path);
                let path = path
                    .strip_prefix("/dav")
                    .unwrap_or(&path)
                    .trim_end_matches('/')
                    .to_string();
                let mut d = dav.lock().unwrap();
                let (status, resp): (&str, Vec<u8>) = match method.as_str() {
                    "MKCOL" => {
                        if d.dirs.insert(path) {
                            ("201 Created", vec![])
                        } else {
                            ("405 Method Not Allowed", vec![])
                        }
                    }
                    "PUT" => {
                        d.files.insert(path, body);
                        ("201 Created", vec![])
                    }
                    "GET" => match d.files.get(&path) {
                        Some(b) => ("200 OK", b.clone()),
                        None => ("404 Not Found", vec![]),
                    },
                    "DELETE" => {
                        d.files.remove(&path);
                        ("204 No Content", vec![])
                    }
                    "PROPFIND" => {
                        let is_root = path.is_empty();
                        if !is_root && !d.dirs.contains(&path) {
                            ("404 Not Found", vec![])
                        } else {
                            let prefix = format!("{path}/");
                            let mut xml = String::from(
                                "<?xml version=\"1.0\"?><D:multistatus xmlns:D=\"DAV:\">",
                            );
                            xml.push_str(&format!("<D:response><D:href>/dav{}/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>", path));
                            for dir in d.dirs.iter().filter(|x| {
                                x.starts_with(&prefix) && !x[prefix.len()..].contains('/')
                            }) {
                                xml.push_str(&format!("<D:response><D:href>/dav{}/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>", dir));
                            }
                            for (f, b) in d.files.iter().filter(|(x, _)| {
                                x.starts_with(&prefix) && !x[prefix.len()..].contains('/')
                            }) {
                                xml.push_str(&format!("<D:response><D:href>/dav{}</D:href><D:propstat><D:prop><D:resourcetype/><D:getcontentlength>{}</D:getcontentlength></D:prop></D:propstat></D:response>", f.replace(' ', "%20"), b.len()));
                            }
                            xml.push_str("</D:multistatus>");
                            ("207 Multi-Status", xml.into_bytes())
                        }
                    }
                    _ => ("405 Method Not Allowed", vec![]),
                };
                let head = format!(
                    "HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    resp.len()
                );
                let _ = stream.write_all(head.as_bytes());
                let _ = stream.write_all(&resp);
            });
        }
    });
    format!("http://127.0.0.1:{port}/dav")
}

fn cfg(url: &str, device: &str, policy: ConflictPolicy) -> WebDavConfig {
    WebDavConfig {
        enabled: true,
        server_url: url.into(),
        username: "u".into(),
        password: "p".into(),
        root_path: "/sync".into(),
        sync_progress: true,
        sync_notes: true,
        sync_books: true,
        conflict_policy: policy,
        device_id: device.into(),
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
