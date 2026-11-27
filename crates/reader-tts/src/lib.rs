pub mod edge;

pub use edge::{gen_ssml, split_sentences, synthesize, SynthesizedAudio};

use md5::{Digest as Md5Digest, Md5};
use reader_model::TtsVoice;
use sha2::Sha256;

/// Extensible TTS provider abstraction (Microsoft Edge open TTS + future offline/system fallback).
pub trait TtsProvider: Send + Sync {
    fn id(&self) -> &'static str;
    fn list_voices(&self) -> Vec<TtsVoice>;
}

pub struct EdgeTtsProvider;

impl TtsProvider for EdgeTtsProvider {
    fn id(&self) -> &'static str {
        "edge"
    }

    fn list_voices(&self) -> Vec<TtsVoice> {
        curated_default_voices()
    }
}

/// Stable rate-independent cache key (`md5(voice|lang|text)`) matching fixed 1.0 synthesis.
pub fn compute_tts_cache_key(voice_id: &str, lang: &str, text: &str) -> String {
    let mut hasher = Md5::new();
    hasher.update(voice_id.as_bytes());
    hasher.update(b"|");
    hasher.update(lang.as_bytes());
    hasher.update(b"|");
    hasher.update(text.as_bytes());
    let digest = hasher.finalize();
    let mut out = String::with_capacity(digest.len() * 2);
    for b in digest {
        out.push_str(&format!("{b:02x}"));
    }
    out
}

pub const EDGE_SPEECH_WSS_URL: &str =
    "wss://api.msedgeservices.com/tts/cognitiveservices/websocket/v1";
pub const EDGE_API_TOKEN: &str = "6A5AA1D4EAFF4E9FB37E23D68491D6F4";
pub const CHROMIUM_FULL_VERSION: &str = "143.0.3650.75";

const WIN_EPOCH_OFFSET_SEC: u64 = 11_644_473_600;
const GEC_PREFIX_WORDS: [u32; 15] = [
    0x7970_6f43,
    0x6867_6972,
    0x4328_2074,
    0x694d_2029,
    0x736f_7263,
    0x2074_666f,
    0x7072_6f43,
    0x7461_726f,
    0x2e6e_6f69,
    0x6c6c_4120,
    0x6769_7220,
    0x2073_7468,
    0x6573_6572,
    0x6465_7672,
    0x0000_002e,
];
const GEC_PREFIX_LEN: usize = 57;

/// Generates Microsoft Edge Read Aloud v2 `Sec-MS-GEC` token matching `readest/src/libs/edgeTTS.ts`.
pub fn generate_sec_ms_gec(unix_millis: u64) -> String {
    let mut ticks = unix_millis / 1000;
    ticks += WIN_EPOCH_OFFSET_SEC;
    ticks -= ticks % 300;
    ticks *= 10_000_000;

    let suffix = format!("{ticks}{EDGE_API_TOKEN}");
    let mut data = Vec::with_capacity(GEC_PREFIX_LEN + suffix.len());
    for word in GEC_PREFIX_WORDS {
        data.extend_from_slice(&word.to_le_bytes());
    }
    data.truncate(GEC_PREFIX_LEN);
    data.extend_from_slice(suffix.as_bytes());

    let digest: [u8; 32] = Sha256::digest(&data).into();
    let words = to_padded_le_words(&data);
    let key0 = u32::from_le_bytes([digest[0], digest[1], digest[2], digest[3]]);
    let key1 = u32::from_le_bytes([digest[4], digest[5], digest[6], digest[7]]);
    let a = key0 | 1;
    let b = key1 | 1;

    let (s0, s1) = cs64_word_swap(&words, a, b);
    let (r0, r1) = cs64_reversible(&words, a, b);
    let mut cs64 = [0u8; 8];
    cs64[..4].copy_from_slice(&(s0 ^ r0).to_le_bytes());
    cs64[4..].copy_from_slice(&(s1 ^ r1).to_le_bytes());

    format!("{}-{}", to_upper_hex(&cs64), to_upper_hex(&digest))
}

fn to_padded_le_words(bytes: &[u8]) -> Vec<u32> {
    let padded_len = bytes.len().div_ceil(8) * 8;
    let mut padded = vec![0u8; padded_len];
    padded[..bytes.len()].copy_from_slice(bytes);
    padded
        .as_chunks::<4>()
        .0
        .iter()
        .map(|c| u32::from_le_bytes(*c))
        .collect()
}

fn cs64_word_swap(words: &[u32], a: u32, b: u32) -> (u32, u32) {
    let mut acc = 0u32;
    let mut last = 0u32;
    for &[x, y] in words.as_chunks::<2>().0 {
        let t = (x.rotate_left(16).wrapping_mul(0xef05_69fb)).wrapping_add(x.wrapping_mul(a));
        let t = t.rotate_left(16);
        let q = t.wrapping_mul(0x76f5_0f34);
        acc = acc
            .wrapping_add(q.rotate_left(16).wrapping_mul(0xc3ef_ea97))
            .wrapping_add(q);

        let t2 = (y.rotate_left(16).wrapping_mul(0xc317_13db)).wrapping_add(y.wrapping_mul(b));
        let t2 = t2.rotate_left(16);
        let q2 = t2.wrapping_mul(0x1881_ce3c);
        last = (q2.rotate_left(16).wrapping_mul(0x35bd_1ec9)).wrapping_add(q2);
        acc = acc.wrapping_add(last);
    }
    (last, acc)
}

fn cs64_reversible(words: &[u32], a: u32, b: u32) -> (u32, u32) {
    let mut state = 0u32;
    let mut acc = 0u32;
    for &[w0, w1] in words.as_chunks::<2>().0 {
        state = state.wrapping_add(w0).wrapping_mul(a);
        for c in [0xcf98_b111u32, 0x8708_5b9f, 0x12ce_b96d, 0x257e_1d83] {
            state = state.rotate_left(16).wrapping_mul(c);
        }
        let mut t = w1.wrapping_add(state).wrapping_mul(b);
        t = t.rotate_left(16).wrapping_mul(0xa274_16f5);
        t = t.rotate_left(16).wrapping_mul(0xd383_96ff).rotate_left(16);
        acc = acc.wrapping_add(state);
        state = t
            .wrapping_mul(0x7c93_2b89)
            .rotate_left(16)
            .wrapping_mul(0xbfa4_9f69);
        acc = acc.wrapping_add(state);
    }
    (state, acc)
}

fn to_upper_hex(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789ABCDEF";
    let mut out = String::with_capacity(bytes.len() * 2);
    for &b in bytes {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0x0f) as usize] as char);
    }
    out
}

pub fn curated_default_voices() -> Vec<TtsVoice> {
    const V: &[(&str, &str, &str, &str)] = &[
        ("zh-CN-XiaoxiaoNeural", "Female", "zh-CN", "中文 (普通话)"),
        ("zh-CN-XiaoyiNeural", "Female", "zh-CN", "中文 (普通话)"),
        ("zh-CN-YunxiNeural", "Male", "zh-CN", "中文 (普通话)"),
        ("zh-CN-YunjianNeural", "Male", "zh-CN", "中文 (普通话)"),
        ("zh-CN-YunxiaNeural", "Male", "zh-CN", "中文 (普通话)"),
        ("zh-CN-YunyangNeural", "Male", "zh-CN", "中文 (普通话)"),
        ("zh-TW-HsiaoChenNeural", "Female", "zh-TW", "中文 (台湾)"),
        ("zh-TW-YunJheNeural", "Male", "zh-TW", "中文 (台湾)"),
        ("zh-HK-HiuGaaiNeural", "Female", "zh-HK", "中文 (粤语)"),
        ("zh-HK-WanLungNeural", "Male", "zh-HK", "中文 (粤语)"),
        ("en-US-AriaNeural", "Female", "en-US", "English (US)"),
        ("en-US-JennyNeural", "Female", "en-US", "English (US)"),
        ("en-US-GuyNeural", "Male", "en-US", "English (US)"),
        ("en-US-AndrewNeural", "Male", "en-US", "English (US)"),
        ("en-GB-SoniaNeural", "Female", "en-GB", "English (UK)"),
        ("en-GB-RyanNeural", "Male", "en-GB", "English (UK)"),
        ("ja-JP-NanamiNeural", "Female", "ja-JP", "日本語"),
        ("ja-JP-KeitaNeural", "Male", "ja-JP", "日本語"),
        ("ko-KR-SunHiNeural", "Female", "ko-KR", "한국어"),
        ("ko-KR-InJoonNeural", "Male", "ko-KR", "한국어"),
        ("fr-FR-DeniseNeural", "Female", "fr-FR", "Français"),
        ("fr-FR-HenriNeural", "Male", "fr-FR", "Français"),
        ("de-DE-KatjaNeural", "Female", "de-DE", "Deutsch"),
        ("de-DE-ConradNeural", "Male", "de-DE", "Deutsch"),
        ("es-ES-ElviraNeural", "Female", "es-ES", "Español"),
        ("es-ES-AlvaroNeural", "Male", "es-ES", "Español"),
        ("ru-RU-SvetlanaNeural", "Female", "ru-RU", "Русский"),
        ("ru-RU-DmitryNeural", "Male", "ru-RU", "Русский"),
    ];
    V.iter()
        .map(|(id, gender, lang, display)| TtsVoice {
            id: (*id).into(),
            name: id
                .trim_start_matches(&format!("{lang}-"))
                .trim_end_matches("Neural")
                .into(),
            lang: (*lang).into(),
            gender: (*gender).into(),
            locale_display: (*display).into(),
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sec_ms_gec_v2_vector_format_is_deterministic() {
        let token = generate_sec_ms_gec(1_760_000_000_000);
        let parts: Vec<&str> = token.split('-').collect();
        assert_eq!(parts.len(), 2);
        assert_eq!(parts[0].len(), 16);
        assert_eq!(parts[1].len(), 64);
        assert_eq!(token, generate_sec_ms_gec(1_760_000_050_000));
    }

    #[test]
    fn tts_cache_key_is_rate_independent_md5() {
        let k1 = compute_tts_cache_key("zh-CN-XiaoxiaoNeural", "zh-CN", "你好");
        let k2 = compute_tts_cache_key("zh-CN-XiaoxiaoNeural", "zh-CN", "你好");
        let k3 = compute_tts_cache_key("zh-CN-YunxiNeural", "zh-CN", "你好");
        assert_eq!(k1.len(), 32);
        assert_eq!(k1, k2);
        assert_ne!(k1, k3);
        let provider = EdgeTtsProvider;
        assert_eq!(provider.id(), "edge");
        assert!(!provider.list_voices().is_empty());
    }
}
