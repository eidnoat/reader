use std::sync::Arc;

use reader_model::{
    normalize_target_lang, target_lang_prompt_name, ReaderError, ReaderResult, TranslationConfig,
    TranslationSecrets, TranslationSyncState, WebDavConfig, COMMON_TARGET_LANGS,
};
use reader_sync::{
    decrypt_translation_secrets, derive_sync_key_from_passphrase, derive_sync_key_with_salt,
    load_local_translation_config, save_local_translation_config, RemoteTranslationConfig,
    SyncOutcome, TRANSLATION_PENDING_REMOTE_KV_KEY,
};
use reader_translate::{
    chunk_text, normalize_azure_translate_url, normalize_chat_completions_url, rejoin_chunks,
    TranslateError, TranslateRequest,
};
use sha2::{Digest, Sha256};
use tokio::sync::watch;

use crate::{now_epoch_ms, AppCore};

pub const TRANSLATION_CACHE_MAX_BYTES: u64 = 8 * 1024 * 1024; // 8 MiB
pub const TRANSLATION_CHUNK_MAX_CHARS: usize = 1200;
pub const TRANSLATION_CHUNK_CONCURRENCY: usize = 3;

#[derive(Debug, Clone)]
pub struct TranslationResult {
    pub text: String,
    pub target_lang: String,
    pub from_cache: bool,
}

#[derive(Debug, Clone)]
pub struct UnlockedTranslation {
    pub config: TranslationConfig,
    pub secrets: TranslationSecrets,
    pub sync_key_b64: String,
    pub sync_salt_b64: String,
}

struct CancelRegistration<'a> {
    core: &'a AppCore,
    request_id: String,
}

impl Drop for CancelRegistration<'_> {
    fn drop(&mut self) {
        if let Ok(mut map) = self.core.translation_cancellations.lock() {
            map.remove(&self.request_id);
        }
    }
}

pub fn normalize_pdf_selection_text(raw: &str) -> String {
    let normalized_newlines = raw.replace("\r\n", "\n").replace('\r', "\n");
    let chars: Vec<char> = normalized_newlines.chars().collect();
    let mut joined_hyphens = String::with_capacity(normalized_newlines.len());
    let mut i = 0usize;

    while i < chars.len() {
        if chars[i] == '-'
            && i > 0
            && chars[i - 1].is_ascii_alphabetic()
            && i + 2 < chars.len()
            && chars[i + 1] == '\n'
            && chars[i + 2].is_ascii_alphabetic()
        {
            // Drop hyphen and newline when an ASCII word is broken across lines in PDF.
            i += 2;
            continue;
        }
        joined_hyphens.push(chars[i]);
        i += 1;
    }

    // Preserve paragraph breaks (\n\n+), turn single \n inside a paragraph into a space.
    let mut out = String::with_capacity(joined_hyphens.len());
    let mut newline_run = 0usize;
    for ch in joined_hyphens.chars() {
        if ch == '\n' {
            newline_run += 1;
            continue;
        }
        if newline_run >= 2 {
            out.push_str("\n\n");
        } else if newline_run == 1 && !out.ends_with(' ') && !out.is_empty() {
            out.push(' ');
        }
        newline_run = 0;
        out.push(ch);
    }
    out.trim().to_string()
}

pub fn validate_and_prepare_text(raw: &str, is_pdf: bool) -> Result<String, TranslateError> {
    let prepared = if is_pdf {
        normalize_pdf_selection_text(raw)
    } else {
        raw.replace("\r\n", "\n")
            .replace('\r', "\n")
            .trim()
            .to_string()
    };

    if prepared.is_empty() {
        return Err(TranslateError::InvalidInput("选中文本为空".into()));
    }

    let has_alphabetic = prepared.chars().any(|c| c.is_alphabetic());
    if !has_alphabetic {
        let all_numeric_like = prepared.chars().all(|c| {
            c.is_numeric() || c.is_whitespace() || matches!(c, '+' | '-' | '.' | ',' | '%' | '‰')
        });
        if all_numeric_like {
            return Err(TranslateError::InvalidInput("纯数字内容无需翻译".into()));
        }
        return Err(TranslateError::InvalidInput("纯标点或符号无需翻译".into()));
    }

    Ok(prepared)
}

fn sha256_hex(input: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(input.as_bytes());
    let digest = hasher.finalize();
    digest.iter().map(|b| format!("{b:02x}")).collect()
}

impl AppCore {
    pub fn load_translation_config(&self) -> ReaderResult<TranslationConfig> {
        load_local_translation_config(&self.storage)
    }

    pub fn save_translation_config(
        &self,
        mut cfg: TranslationConfig,
    ) -> ReaderResult<TranslationConfig> {
        cfg.preset = if cfg.preset.trim().eq_ignore_ascii_case("azure") {
            "azure".into()
        } else {
            "openai".into()
        };
        cfg.base_url = cfg.base_url.trim().to_string();
        cfg.model = cfg.model.trim().to_string();
        cfg.region = if cfg.preset == "azure" && cfg.region.trim().is_empty() {
            "eastasia".into()
        } else {
            cfg.region.trim().to_string()
        };
        cfg.default_target_lang = normalize_target_lang(&cfg.default_target_lang).to_string();
        if cfg.updated_at <= 0 {
            cfg.updated_at = now_epoch_ms();
        }
        save_local_translation_config(&self.storage, &cfg)?;
        Ok(cfg)
    }

    pub fn clear_translation_config(&self, clear_cloud: bool) -> ReaderResult<()> {
        let mut next = TranslationConfig::default();
        if clear_cloud {
            next.cleared_at = now_epoch_ms();
        }
        save_local_translation_config(&self.storage, &next)?;
        let _ = self
            .storage
            .set_sync_kv(TRANSLATION_PENDING_REMOTE_KV_KEY, "");
        let _ = self.storage.clear_translation_cache()?;
        Ok(())
    }

    pub fn get_book_translation_lang(&self, book_id: &str) -> ReaderResult<Option<String>> {
        Ok(self
            .storage
            .get_book_translation_lang(book_id)?
            .map(|(lang, _)| lang))
    }

    pub fn set_book_translation_lang(&self, book_id: &str, target: &str) -> ReaderResult<()> {
        if !self.is_active_book(book_id)? {
            return Ok(());
        }
        let normalized = normalize_target_lang(target);
        self.storage
            .save_book_translation_lang(book_id, normalized, now_epoch_ms())
    }

    pub fn translation_cache_stats(&self) -> ReaderResult<(u64, u32)> {
        self.storage.get_translation_cache_stats()
    }

    pub fn clear_translation_cache(&self) -> ReaderResult<u32> {
        self.storage.clear_translation_cache()
    }

    pub fn cancel_translation(&self, request_id: &str) {
        if let Ok(map) = self.translation_cancellations.lock() {
            if let Some(tx) = map.get(request_id) {
                let _ = tx.send(true);
            }
        }
    }

    pub async fn translation_test(
        &self,
        cfg: TranslationConfig,
        secrets: TranslationSecrets,
    ) -> Result<(), TranslateError> {
        if cfg.base_url.trim().is_empty() {
            return Err(TranslateError::NotConfigured);
        }
        if cfg.preset == "azure" {
            if secrets.api_key.trim().is_empty() {
                return Err(TranslateError::Auth);
            }
        } else if cfg.model.trim().is_empty() {
            return Err(TranslateError::NotConfigured);
        }
        let target = normalize_target_lang(&cfg.default_target_lang);
        let req = TranslateRequest {
            preset: &cfg.preset,
            base_url: &cfg.base_url,
            model: &cfg.model,
            region: &cfg.region,
            api_key: &secrets.api_key,
            extra_headers: &secrets.extra_headers,
            text: "Hello",
            source_lang: None,
            target_lang: target,
            target_lang_name: target_lang_prompt_name(target),
        };
        self.translator.test_connection(&req).await
    }

    pub async fn translate_selection(
        &self,
        request_id: &str,
        book_id: &str,
        text: &str,
        is_pdf: bool,
        secrets: TranslationSecrets,
    ) -> Result<TranslationResult, TranslateError> {
        self.translate_internal(request_id, book_id, text, is_pdf, None, secrets)
            .await
    }

    pub async fn translate_and_set_book_lang(
        &self,
        request_id: &str,
        book_id: &str,
        text: &str,
        is_pdf: bool,
        target_lang: &str,
        secrets: TranslationSecrets,
    ) -> Result<TranslationResult, TranslateError> {
        let normalized_target = normalize_target_lang(target_lang).to_string();
        let res = self
            .translate_internal(
                request_id,
                book_id,
                text,
                is_pdf,
                Some(normalized_target.clone()),
                secrets,
            )
            .await?;

        let storage = Arc::clone(&self.storage);
        let book_id_owned = book_id.to_string();
        let target_owned = normalized_target;
        let _ = tokio::task::spawn_blocking(move || {
            let active = storage
                .get_book(&book_id_owned)?
                .is_some_and(|b| b.deleted_at.is_none());
            if active {
                storage.save_book_translation_lang(
                    &book_id_owned,
                    &target_owned,
                    now_epoch_ms(),
                )?;
            }
            Ok::<_, ReaderError>(())
        })
        .await;

        Ok(res)
    }

    async fn translate_internal(
        &self,
        request_id: &str,
        book_id: &str,
        raw_text: &str,
        is_pdf: bool,
        explicit_target: Option<String>,
        secrets: TranslationSecrets,
    ) -> Result<TranslationResult, TranslateError> {
        let prepared = validate_and_prepare_text(raw_text, is_pdf)?;

        let storage = Arc::clone(&self.storage);
        let book_id_owned = book_id.to_string();
        let (cfg, effective_target) = tokio::task::spawn_blocking(move || {
            let cfg = load_local_translation_config(&storage)?;
            let target = if let Some(t) = explicit_target {
                normalize_target_lang(&t).to_string()
            } else {
                let book_lang = storage
                    .get_book_translation_lang(&book_id_owned)?
                    .map(|(l, _)| l)
                    .filter(|l| COMMON_TARGET_LANGS.contains(&l.as_str()));
                book_lang
                    .unwrap_or_else(|| normalize_target_lang(&cfg.default_target_lang).to_string())
            };
            Ok::<_, ReaderError>((cfg, target))
        })
        .await
        .map_err(|e| TranslateError::Network(e.to_string()))?
        .map_err(|e| TranslateError::Network(e.to_string()))?;

        if !cfg.is_available(&secrets) {
            return Err(TranslateError::NotConfigured);
        }

        let provider_sig = if cfg.preset == "azure" {
            let normalized_endpoint =
                normalize_azure_translate_url(&cfg.base_url, &effective_target)?;
            sha256_hex(&format!(
                "azure|{normalized_endpoint}|{}",
                cfg.region.trim()
            ))
        } else {
            let normalized_endpoint = normalize_chat_completions_url(&cfg.base_url)?;
            sha256_hex(&format!("{normalized_endpoint}|{}", cfg.model.trim()))
        };
        let cache_key = sha256_hex(&format!(
            "{provider_sig}|auto|{effective_target}|{prepared}"
        ));

        let storage_hit = Arc::clone(&self.storage);
        let cache_key_hit = cache_key.clone();
        let cached = tokio::task::spawn_blocking(move || {
            storage_hit.get_translation_cache(&cache_key_hit, now_epoch_ms())
        })
        .await
        .map_err(|e| TranslateError::Network(e.to_string()))?
        .map_err(|e| TranslateError::Network(e.to_string()))?;

        if let Some(hit) = cached {
            return Ok(TranslationResult {
                text: hit,
                target_lang: effective_target,
                from_cache: true,
            });
        }

        let (tx, rx) = watch::channel(false);
        if let Ok(mut map) = self.translation_cancellations.lock() {
            map.insert(request_id.to_string(), tx);
        }
        let _reg = CancelRegistration {
            core: self,
            request_id: request_id.to_string(),
        };

        let chunks = chunk_text(&prepared, TRANSLATION_CHUNK_MAX_CHARS);
        let chunk_texts: Vec<String> = chunks.iter().map(|c| c.text.clone()).collect();

        let req = TranslateRequest {
            preset: &cfg.preset,
            base_url: &cfg.base_url,
            model: &cfg.model,
            region: &cfg.region,
            api_key: &secrets.api_key,
            extra_headers: &secrets.extra_headers,
            text: "",
            source_lang: None,
            target_lang: &effective_target,
            target_lang_name: target_lang_prompt_name(&effective_target),
        };

        let translated_parts = self
            .translator
            .translate_chunks(
                &req,
                &chunk_texts,
                TRANSLATION_CHUNK_CONCURRENCY,
                rx.clone(),
            )
            .await?;

        if *rx.borrow() {
            return Err(TranslateError::Cancelled);
        }

        let final_text = rejoin_chunks(&chunks, &translated_parts);

        let storage_put = Arc::clone(&self.storage);
        let cache_key_put = cache_key;
        let target_put = effective_target.clone();
        let sig_put = provider_sig;
        let text_put = final_text.clone();
        let _ = tokio::task::spawn_blocking(move || {
            storage_put.put_translation_cache(
                &cache_key_put,
                "auto",
                &target_put,
                &sig_put,
                &text_put,
                now_epoch_ms(),
                TRANSLATION_CACHE_MAX_BYTES,
            )
        })
        .await;

        Ok(TranslationResult {
            text: final_text,
            target_lang: effective_target,
            from_cache: false,
        })
    }

    pub fn translation_derive_sync_key(
        passphrase: &str,
    ) -> Result<(String, String), TranslateError> {
        if passphrase.trim().is_empty() {
            return Err(TranslateError::BadPassphrase);
        }
        derive_sync_key_from_passphrase(passphrase).map_err(|_| TranslateError::BadPassphrase)
    }

    pub fn translation_unlock_remote(
        &self,
        passphrase: &str,
    ) -> Result<UnlockedTranslation, TranslateError> {
        if passphrase.trim().is_empty() {
            return Err(TranslateError::BadPassphrase);
        }
        let raw = self
            .storage
            .get_sync_kv(TRANSLATION_PENDING_REMOTE_KV_KEY)
            .map_err(|e| TranslateError::Network(e.to_string()))?
            .filter(|s| !s.trim().is_empty())
            .ok_or(TranslateError::NotConfigured)?;
        let remote: RemoteTranslationConfig =
            serde_json::from_str(&raw).map_err(|_| TranslateError::BadResponse)?;
        let blob = remote
            .secrets_enc
            .as_ref()
            .ok_or(TranslateError::BadResponse)?;
        let key_bytes = derive_sync_key_with_salt(passphrase, &blob.salt_b64)
            .map_err(|_| TranslateError::BadPassphrase)?;
        let secrets = decrypt_translation_secrets(blob, &remote.base_url, &key_bytes)
            .map_err(|_| TranslateError::BadPassphrase)?;

        use base64::engine::general_purpose::STANDARD as B64;
        use base64::Engine as _;
        let sync_key_b64 = B64.encode(key_bytes);

        let mut cfg = self
            .load_translation_config()
            .map_err(|e| TranslateError::Network(e.to_string()))?;
        cfg.preset = if remote.preset.trim().is_empty() {
            "openai".into()
        } else {
            remote.preset
        };
        cfg.base_url = remote.base_url;
        cfg.model = remote.model;
        cfg.default_target_lang = normalize_target_lang(&remote.default_target_lang).to_string();
        cfg.updated_at = remote.updated_at;
        cfg.cleared_at = remote.cleared_at;
        cfg.last_test_ok = true;
        cfg.enabled = true;
        cfg.sync_state = TranslationSyncState::Synced;

        save_local_translation_config(&self.storage, &cfg)
            .map_err(|e| TranslateError::Network(e.to_string()))?;
        let _ = self
            .storage
            .set_sync_kv(TRANSLATION_PENDING_REMOTE_KV_KEY, "");

        Ok(UnlockedTranslation {
            config: cfg,
            secrets,
            sync_key_b64,
            sync_salt_b64: blob.salt_b64.clone(),
        })
    }

    pub fn webdav_sync_with_translation(
        &self,
        cfg: WebDavConfig,
        secrets: Option<&TranslationSecrets>,
        sync_key_b64: Option<&str>,
        sync_salt_b64: Option<&str>,
    ) -> ReaderResult<SyncOutcome> {
        let _guard = self
            .library_sync_mutex
            .lock()
            .map_err(|_| ReaderError::Storage("library sync mutex poisoned".to_string()))?;
        let cfg = self.webdav_with_device(cfg)?;
        let client = self.get_or_create_sync_client(&cfg)?;
        let ctx = match (secrets, sync_key_b64, sync_salt_b64) {
            (Some(s), Some(k), Some(salt)) if !k.is_empty() && !salt.is_empty() => {
                Some((s, k, salt))
            }
            _ => None,
        };
        reader_sync::sync_all_with_translation(
            &self.storage,
            &cfg,
            &client,
            &self.data_dir,
            &self.book_state_locks,
            ctx,
        )
    }

    pub fn webdav_sync_library_with_translation(
        &self,
        cfg: WebDavConfig,
        secrets: Option<&TranslationSecrets>,
        sync_key_b64: Option<&str>,
        sync_salt_b64: Option<&str>,
    ) -> ReaderResult<SyncOutcome> {
        let _guard = self
            .library_sync_mutex
            .lock()
            .map_err(|_| ReaderError::Storage("library sync mutex poisoned".to_string()))?;
        let cfg = self.webdav_with_device(cfg)?;
        let client = self.get_or_create_sync_client(&cfg)?;
        let ctx = match (secrets, sync_key_b64, sync_salt_b64) {
            (Some(s), Some(k), Some(salt)) if !k.is_empty() && !salt.is_empty() => {
                Some((s, k, salt))
            }
            _ => None,
        };
        reader_sync::sync_library_changes_with_translation(
            &self.storage,
            &cfg,
            &client,
            &self.data_dir,
            &self.book_state_locks,
            ctx,
        )
    }

    pub fn webdav_sync_translation_config(
        &self,
        cfg: WebDavConfig,
        secrets: Option<&TranslationSecrets>,
        sync_key_b64: Option<&str>,
        sync_salt_b64: Option<&str>,
    ) -> ReaderResult<SyncOutcome> {
        let cfg = self.webdav_with_device(cfg)?;
        let client = self.get_or_create_sync_client(&cfg)?;
        reader_sync::sync_translation_config_with_client(
            &self.storage,
            &cfg,
            &client,
            secrets,
            sync_key_b64,
            sync_salt_b64,
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use reader_model::{Book, BookFormat, ReadingStatus};
    use std::sync::atomic::{AtomicUsize, Ordering};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    fn temp_dir(name: &str) -> std::path::PathBuf {
        let p = std::env::temp_dir().join(format!(
            "reader_core_tr_test_{name}_{}",
            uuid::Uuid::new_v4()
        ));
        let _ = std::fs::create_dir_all(&p);
        p
    }

    async fn spawn_count_server() -> (String, Arc<AtomicUsize>) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let hits = Arc::new(AtomicUsize::new(0));
        let hits_clone = Arc::clone(&hits);
        tokio::spawn(async move {
            loop {
                let Ok((mut stream, _)) = listener.accept().await else {
                    break;
                };
                let hits_inner = Arc::clone(&hits_clone);
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 8192];
                    let _ = stream.read(&mut buf).await;
                    let n = hits_inner.fetch_add(1, Ordering::SeqCst) + 1;
                    let body = format!(r#"{{"choices":[{{"message":{{"content":"译文#{n}"}}}}]}}"#);
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                        body.len()
                    );
                    let _ = stream.write_all(resp.as_bytes()).await;
                });
            }
        });
        (format!("http://{addr}"), hits)
    }

    #[test]
    fn validates_input_and_normalizes_pdf_linebreaks() {
        assert!(matches!(
            validate_and_prepare_text("   \n\t ", false),
            Err(TranslateError::InvalidInput(_))
        ));
        assert!(matches!(
            validate_and_prepare_text("12,345.67", false),
            Err(TranslateError::InvalidInput(_))
        ));
        assert!(matches!(
            validate_and_prepare_text("... !? —", false),
            Err(TranslateError::InvalidInput(_))
        ));
        // Same-language text is NOT blocked.
        assert_eq!(
            validate_and_prepare_text("中文短句", false).unwrap(),
            "中文短句"
        );

        let pdf = "This is a hyphen-\nated word.\nNext line.\n\nSecond para.";
        assert_eq!(
            validate_and_prepare_text(pdf, true).unwrap(),
            "This is a hyphenated word. Next line.\n\nSecond para."
        );
    }

    #[tokio::test]
    async fn core_translation_caches_and_respects_book_lang_precedence() {
        let root = temp_dir("cache_lang");
        let core = AppCore::open(root.join("data"), root.join("cache"), None).unwrap();
        core.storage
            .upsert_book(&Book {
                book_id: "b1".into(),
                format: BookFormat::Epub,
                title: "Book".into(),
                author: "Auth".into(),
                language: None,
                description: None,
                page_count: None,
                file_size: 10,
                original_filename: "b.epub".into(),
                local_path: None,
                cover_path: None,
                cover_sha256: None,
                reading_status: ReadingStatus::Unread,
                group_name: None,
                progress_fraction: 0.0,
                has_file_on_remote: false,
                created_at: 1,
                updated_at: 1,
                meta_updated_at: 1,
                status_updated_at: 1,
                deleted_at: None,
            })
            .unwrap();

        let (url, hits) = spawn_count_server().await;
        core.save_translation_config(TranslationConfig {
            enabled: true,
            preset: "openai".into(),
            base_url: url,
            model: "local-m".into(),
            region: String::new(),
            default_target_lang: "zh-Hans".into(),
            last_test_ok: true,
            updated_at: 100,
            cleared_at: 0,
            sync_state: TranslationSyncState::LocalOnly,
        })
        .unwrap();

        let secrets = TranslationSecrets::default();
        let r1 = core
            .translate_selection("req1", "b1", "Hello world", false, secrets.clone())
            .await
            .unwrap();
        assert!(!r1.from_cache);
        assert_eq!(r1.target_lang, "zh-Hans");
        assert_eq!(hits.load(Ordering::SeqCst), 1);

        // Cache hit on same text + target + provider
        let r2 = core
            .translate_selection("req2", "b1", "Hello world", false, secrets.clone())
            .await
            .unwrap();
        assert!(r2.from_cache);
        assert_eq!(r2.text, r1.text);
        assert_eq!(hits.load(Ordering::SeqCst), 1);

        // Switch book lang -> misses cache, saves per-book lang
        let r3 = core
            .translate_and_set_book_lang("req3", "b1", "Hello world", false, "ja", secrets.clone())
            .await
            .unwrap();
        assert!(!r3.from_cache);
        assert_eq!(r3.target_lang, "ja");
        assert_eq!(hits.load(Ordering::SeqCst), 2);
        assert_eq!(
            core.get_book_translation_lang("b1").unwrap().as_deref(),
            Some("ja")
        );

        // Subsequent translate_selection uses per-book lang ("ja")
        let r4 = core
            .translate_selection("req4", "b1", "Hello world", false, secrets)
            .await
            .unwrap();
        assert!(r4.from_cache);
        assert_eq!(r4.target_lang, "ja");

        let _ = std::fs::remove_dir_all(&root);
    }
}
