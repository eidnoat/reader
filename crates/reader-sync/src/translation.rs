use std::num::NonZeroU32;

use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine as _;
use reader_model::{
    normalize_target_lang, ReaderError, ReaderResult, TranslationConfig, TranslationSecrets,
    TranslationSyncState,
};
use reader_storage::Storage;
use ring::aead::{Aad, LessSafeKey, Nonce, UnboundKey, AES_256_GCM};
use ring::pbkdf2;
use ring::rand::{SecureRandom, SystemRandom};
use serde::{Deserialize, Serialize};

use crate::{ConditionalGet, RemoteClient};

pub const TRANSLATION_CONFIG_KV_KEY: &str = "translation.config";
pub const TRANSLATION_PENDING_REMOTE_KV_KEY: &str = "translation.pending_remote";
const PBKDF2_ITERATIONS: u32 = 600_000;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct EncryptedSecretsBlob {
    pub v: u32,
    pub salt_b64: String,
    pub iv_b64: String,
    pub ct_b64: String,
}

fn default_enabled_true() -> bool {
    true
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct RemoteTranslationConfig {
    pub v: u32,
    #[serde(default = "default_enabled_true")]
    pub enabled: bool,
    pub preset: String,
    pub base_url: String,
    pub model: String,
    #[serde(default)]
    pub region: String,
    pub default_target_lang: String,
    pub updated_at: i64,
    #[serde(default)]
    pub cleared_at: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub secrets_enc: Option<EncryptedSecretsBlob>,
}

#[derive(Debug, Clone, Default)]
pub struct TranslationSyncResult {
    pub synced: bool,
    pub needs_unlock: bool,
    pub cleared_from_remote: bool,
    pub auto_decrypted: Option<(TranslationSecrets, String, String)>,
}

pub fn normalize_aad_base_url(raw: &str) -> String {
    raw.trim().trim_end_matches('/').to_string()
}

pub fn derive_sync_key_from_passphrase(passphrase: &str) -> ReaderResult<(String, String)> {
    let rng = SystemRandom::new();
    let mut salt = [0u8; 16];
    rng.fill(&mut salt)
        .map_err(|_| ReaderError::Internal("rng failed".into()))?;
    let mut key = [0u8; 32];
    let iters = NonZeroU32::new(PBKDF2_ITERATIONS).expect("non-zero");
    pbkdf2::derive(
        pbkdf2::PBKDF2_HMAC_SHA256,
        iters,
        &salt,
        passphrase.as_bytes(),
        &mut key,
    );
    Ok((B64.encode(key), B64.encode(salt)))
}

pub fn derive_sync_key_with_salt(passphrase: &str, salt_b64: &str) -> ReaderResult<Vec<u8>> {
    let salt = B64
        .decode(salt_b64.trim())
        .map_err(|_| ReaderError::Translation {
            code: "badPassphrase".into(),
            message: "无效的 salt".into(),
        })?;
    let mut key = vec![0u8; 32];
    let iters = NonZeroU32::new(PBKDF2_ITERATIONS).expect("non-zero");
    pbkdf2::derive(
        pbkdf2::PBKDF2_HMAC_SHA256,
        iters,
        &salt,
        passphrase.as_bytes(),
        &mut key,
    );
    Ok(key)
}

pub fn encrypt_translation_secrets(
    secrets: &TranslationSecrets,
    base_url: &str,
    sync_key_b64: &str,
    sync_salt_b64: &str,
) -> ReaderResult<EncryptedSecretsBlob> {
    let key_bytes = B64
        .decode(sync_key_b64.trim())
        .map_err(|_| ReaderError::Translation {
            code: "badPassphrase".into(),
            message: "同步密钥格式无效".into(),
        })?;
    let unbound =
        UnboundKey::new(&AES_256_GCM, &key_bytes).map_err(|_| ReaderError::Translation {
            code: "badPassphrase".into(),
            message: "同步密钥长度无效".into(),
        })?;
    let key = LessSafeKey::new(unbound);

    let rng = SystemRandom::new();
    let mut iv = [0u8; 12];
    rng.fill(&mut iv)
        .map_err(|_| ReaderError::Internal("rng failed".into()))?;
    let nonce = Nonce::assume_unique_for_key(iv);

    let aad_str = normalize_aad_base_url(base_url);
    let mut in_out = serde_json::to_vec(secrets)?;
    key.seal_in_place_append_tag(nonce, Aad::from(aad_str.as_bytes()), &mut in_out)
        .map_err(|_| ReaderError::Internal("aes seal failed".into()))?;

    Ok(EncryptedSecretsBlob {
        v: 1,
        salt_b64: sync_salt_b64.to_string(),
        iv_b64: B64.encode(iv),
        ct_b64: B64.encode(in_out),
    })
}

pub fn decrypt_translation_secrets(
    blob: &EncryptedSecretsBlob,
    base_url: &str,
    sync_key: &[u8],
) -> ReaderResult<TranslationSecrets> {
    let iv_vec = B64
        .decode(blob.iv_b64.trim())
        .map_err(|_| ReaderError::Translation {
            code: "badPassphrase".into(),
            message: "密文 IV 无效".into(),
        })?;
    let iv: [u8; 12] = iv_vec.try_into().map_err(|_| ReaderError::Translation {
        code: "badPassphrase".into(),
        message: "密文 IV 长度无效".into(),
    })?;
    let mut ct = B64
        .decode(blob.ct_b64.trim())
        .map_err(|_| ReaderError::Translation {
            code: "badPassphrase".into(),
            message: "密文内容无效".into(),
        })?;

    let unbound =
        UnboundKey::new(&AES_256_GCM, sync_key).map_err(|_| ReaderError::Translation {
            code: "badPassphrase".into(),
            message: "口令或密钥无效".into(),
        })?;
    let key = LessSafeKey::new(unbound);
    let aad_str = normalize_aad_base_url(base_url);

    let plaintext = key
        .open_in_place(
            Nonce::assume_unique_for_key(iv),
            Aad::from(aad_str.as_bytes()),
            &mut ct,
        )
        .map_err(|_| ReaderError::Translation {
            code: "badPassphrase".into(),
            message: "同步口令错误或配置已被篡改".into(),
        })?;

    serde_json::from_slice::<TranslationSecrets>(plaintext).map_err(|_| ReaderError::Translation {
        code: "badPassphrase".into(),
        message: "解密后的密钥格式损坏".into(),
    })
}

pub fn load_local_translation_config(storage: &Storage) -> ReaderResult<TranslationConfig> {
    match storage.get_sync_kv(TRANSLATION_CONFIG_KV_KEY)? {
        Some(raw) if !raw.trim().is_empty() => Ok(serde_json::from_str(&raw)?),
        _ => Ok(TranslationConfig::default()),
    }
}

pub fn save_local_translation_config(
    storage: &Storage,
    cfg: &TranslationConfig,
) -> ReaderResult<()> {
    storage.set_sync_kv(TRANSLATION_CONFIG_KV_KEY, &serde_json::to_string(cfg)?)
}

pub fn secrets_require_encryption(cfg: &TranslationConfig, secrets: &TranslationSecrets) -> bool {
    let has_secrets = !secrets.api_key.trim().is_empty() || !secrets.extra_headers.is_empty();
    has_secrets || cfg.preset != "custom"
}

pub fn sync_translation_config_with_client(
    storage: &Storage,
    client: &RemoteClient,
    base: &str,
    local_secrets: Option<&TranslationSecrets>,
    local_sync_key_b64: Option<&str>,
    local_sync_salt_b64: Option<&str>,
    cloud_passphrase: Option<&str>,
) -> ReaderResult<TranslationSyncResult> {
    let mut out = TranslationSyncResult::default();
    let mut local = load_local_translation_config(storage)?;
    let path = format!("{base}/translation.json");

    let remote_opt: Option<RemoteTranslationConfig> = match client.get_if_none_match(&path, None)? {
        ConditionalGet::Found { bytes, .. } => Some(
            serde_json::from_slice(&bytes)
                .map_err(|e| ReaderError::Network(format!("corrupt translation.json: {e}")))?,
        ),
        ConditionalGet::NotFound | ConditionalGet::NotModified => None,
    };

    let local_ts = local.updated_at.max(local.cleared_at);
    let remote_ts = remote_opt
        .as_ref()
        .map(|r| r.updated_at.max(r.cleared_at))
        .unwrap_or(0);

    if let Some(remote) = remote_opt.as_ref().filter(|_| remote_ts > local_ts) {
        // Remote wins
        if remote.cleared_at > remote.updated_at {
            let cleared = TranslationConfig {
                cleared_at: remote.cleared_at,
                ..TranslationConfig::default()
            };
            save_local_translation_config(storage, &cleared)?;
            let _ = storage.set_sync_kv(TRANSLATION_PENDING_REMOTE_KV_KEY, "");
            let _ = storage.clear_translation_cache();
            out.synced = true;
            out.cleared_from_remote = true;
            return Ok(out);
        }

        let next_base = TranslationConfig {
            enabled: remote.enabled,
            preset: if remote.preset.trim().is_empty() {
                "openai".into()
            } else {
                remote.preset.clone()
            },
            base_url: remote.base_url.clone(),
            model: remote.model.clone(),
            region: remote.region.clone(),
            default_target_lang: normalize_target_lang(&remote.default_target_lang).to_string(),
            last_test_ok: local.last_test_ok,
            updated_at: remote.updated_at,
            cleared_at: remote.cleared_at,
            sync_state: local.sync_state,
        };

        match &remote.secrets_enc {
            None => {
                // Custom key-less endpoint
                let mut ready = next_base;
                ready.last_test_ok = true;
                ready.sync_state = TranslationSyncState::Synced;
                save_local_translation_config(storage, &ready)?;
                let _ = storage.set_sync_kv(TRANSLATION_PENDING_REMOTE_KV_KEY, "");
                out.synced = true;
                out.auto_decrypted =
                    Some((TranslationSecrets::default(), String::new(), String::new()));
                return Ok(out);
            }
            Some(blob) => {
                let explicit_key = local_sync_salt_b64
                    .filter(|s| *s == blob.salt_b64)
                    .and(local_sync_key_b64)
                    .and_then(|k| B64.decode(k.trim()).ok());
                let derived_key = if explicit_key.is_none() {
                    cloud_passphrase
                        .map(str::trim)
                        .filter(|p| !p.is_empty())
                        .and_then(|p| derive_sync_key_with_salt(p, &blob.salt_b64).ok())
                } else {
                    None
                };
                if let Some(key_bytes) = explicit_key.or(derived_key) {
                    if let Ok(decrypted) =
                        decrypt_translation_secrets(blob, &remote.base_url, &key_bytes)
                    {
                        let mut ready = next_base;
                        ready.last_test_ok = true;
                        ready.sync_state = TranslationSyncState::Synced;
                        save_local_translation_config(storage, &ready)?;
                        let _ = storage.set_sync_kv(TRANSLATION_PENDING_REMOTE_KV_KEY, "");
                        out.synced = true;
                        out.auto_decrypted =
                            Some((decrypted, B64.encode(key_bytes), blob.salt_b64.clone()));
                        return Ok(out);
                    }
                }
                if cloud_passphrase.is_some_and(|p| !p.trim().is_empty()) {
                    // Decryption with current cloud credential failed (e.g. legacy manual passphrase
                    // or rotated cloud secret): keep remote endpoint/model/toggle, clear local key state
                    // so the user can re-save without getting stuck in an unlock prompt.
                    let mut fallback = next_base;
                    fallback.enabled = false;
                    fallback.last_test_ok = false;
                    // Keep Synced state at remote.updated_at so the next sync does not
                    // treat local fallback as newer/dirty and overwrite remote secrets.
                    fallback.sync_state = TranslationSyncState::Synced;
                    save_local_translation_config(storage, &fallback)?;
                    let _ = storage.set_sync_kv(TRANSLATION_PENDING_REMOTE_KV_KEY, "");
                    out.synced = true;
                    out.cleared_from_remote = true;
                    return Ok(out);
                }
                let mut locked = next_base;
                locked.enabled = false;
                locked.last_test_ok = false;
                locked.sync_state = TranslationSyncState::NeedsPassphraseUnlock;
                save_local_translation_config(storage, &locked)?;
                storage.set_sync_kv(
                    TRANSLATION_PENDING_REMOTE_KV_KEY,
                    &serde_json::to_string(remote)?,
                )?;
                out.synced = true;
                out.needs_unlock = true;
                return Ok(out);
            }
        }
    }

    // Local wins or equal
    if local_ts == 0 {
        return Ok(out);
    }
    if local_ts == remote_ts && local.sync_state == TranslationSyncState::Synced {
        return Ok(out);
    }

    if local.cleared_at > local.updated_at {
        let payload = RemoteTranslationConfig {
            v: 1,
            enabled: false,
            preset: "openai".into(),
            base_url: String::new(),
            model: String::new(),
            region: String::new(),
            default_target_lang: "zh-Hans".into(),
            updated_at: 0,
            cleared_at: local.cleared_at,
            secrets_enc: None,
        };
        client.mkcol_all(base)?;
        client.put_with_etag(&path, serde_json::to_vec(&payload)?)?;
        out.synced = true;
        return Ok(out);
    }

    let empty_secrets = TranslationSecrets::default();
    let secrets = local_secrets.unwrap_or(&empty_secrets);
    let need_enc = secrets_require_encryption(&local, secrets);

    let secrets_enc = if need_enc {
        let explicit = match (
            local_sync_key_b64.filter(|x| !x.trim().is_empty()),
            local_sync_salt_b64.filter(|x| !x.trim().is_empty()),
        ) {
            (Some(k), Some(s)) => Some((k.to_string(), s.to_string())),
            _ => None,
        };
        let derived = if explicit.is_none() {
            match cloud_passphrase.map(str::trim).filter(|p| !p.is_empty()) {
                Some(p) => Some(derive_sync_key_from_passphrase(p)?),
                None => None,
            }
        } else {
            None
        };
        let Some((k, s)) = explicit.or(derived) else {
            // Configured locally before enabling cloud sync: mark NeedsPassphraseSetup without blocking sync.
            if local.sync_state != TranslationSyncState::NeedsPassphraseSetup {
                local.sync_state = TranslationSyncState::NeedsPassphraseSetup;
                save_local_translation_config(storage, &local)?;
            }
            return Ok(out);
        };
        Some(encrypt_translation_secrets(
            secrets,
            &local.base_url,
            &k,
            &s,
        )?)
    } else {
        None
    };

    let payload = RemoteTranslationConfig {
        v: 1,
        enabled: local.enabled,
        preset: local.preset.clone(),
        base_url: local.base_url.clone(),
        model: local.model.clone(),
        region: local.region.clone(),
        default_target_lang: local.default_target_lang.clone(),
        updated_at: local.updated_at,
        cleared_at: local.cleared_at,
        secrets_enc,
    };
    client.mkcol_all(base)?;
    client.put_with_etag(&path, serde_json::to_vec(&payload)?)?;
    if local.sync_state != TranslationSyncState::Synced {
        local.sync_state = TranslationSyncState::Synced;
        save_local_translation_config(storage, &local)?;
    }
    out.synced = true;
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use reader_model::TranslationHeader;

    #[test]
    fn pbkdf2_and_aes_gcm_roundtrip_and_rejects_wrong_passphrase_or_aad() {
        let (key_b64, salt_b64) = derive_sync_key_from_passphrase("correct-horse").unwrap();
        let secrets = TranslationSecrets {
            api_key: "sk-secret-123".into(),
            extra_headers: vec![TranslationHeader {
                name: "api-key".into(),
                value: "azure-val".into(),
            }],
        };

        let blob = encrypt_translation_secrets(
            &secrets,
            "https://api.openai.com/v1/",
            &key_b64,
            &salt_b64,
        )
        .unwrap();

        let same_key = derive_sync_key_with_salt("correct-horse", &blob.salt_b64).unwrap();
        let dec =
            decrypt_translation_secrets(&blob, "https://api.openai.com/v1", &same_key).unwrap();
        assert_eq!(dec, secrets);

        let wrong_key = derive_sync_key_with_salt("wrong-pass", &blob.salt_b64).unwrap();
        assert!(
            decrypt_translation_secrets(&blob, "https://api.openai.com/v1", &wrong_key).is_err()
        );
        assert!(
            decrypt_translation_secrets(&blob, "https://evil.example.com/v1", &same_key).is_err()
        );
    }
}
