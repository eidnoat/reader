use crate::ReaderResult;
use sha2::{Digest, Sha256};
use std::fs::File;
use std::io::Read;
use std::path::Path;

const HASH_BUF_SIZE: usize = 64 * 1024;

pub fn compute_bytes_sha256(bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    hex_lower(&hasher.finalize())
}

pub fn compute_bytes_book_id(bytes: &[u8]) -> String {
    compute_bytes_sha256(bytes)[..32].to_string()
}

pub fn compute_file_sha256(path: &Path) -> ReaderResult<String> {
    let mut file = File::open(path)?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; HASH_BUF_SIZE];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hex_lower(&hasher.finalize()))
}

pub fn compute_file_book_id(path: &Path) -> ReaderResult<String> {
    let full = compute_file_sha256(path)?;
    Ok(full[..32].to_string())
}

fn hex_lower(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for &b in bytes {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0x0f) as usize] as char);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sha256_book_id_is_32_hex_chars() {
        let id = compute_bytes_book_id(b"hello reader");
        assert_eq!(id.len(), 32);
        assert!(id
            .chars()
            .all(|c| c.is_ascii_hexdigit() && !c.is_uppercase()));
        assert_eq!(id, compute_bytes_book_id(b"hello reader"));
        assert_ne!(id, compute_bytes_book_id(b"hello reader!"));
    }

    #[test]
    fn file_book_id_matches_bytes() {
        let tmp = std::env::temp_dir().join(format!("reader-hash-test-{}.txt", std::process::id()));
        let payload = b"streaming sha256 content test";
        std::fs::write(&tmp, payload).unwrap();
        let file_id = compute_file_book_id(&tmp).unwrap();
        let _ = std::fs::remove_file(&tmp);
        assert_eq!(file_id, compute_bytes_book_id(payload));
    }
}
