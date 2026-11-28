//! Microsoft Edge Read Aloud (open TTS) WebSocket client.
//! Protocol reference: readest `src/libs/edgeTTS.ts` (wss + Sec-MS-GEC v2 + WordBoundary).

use std::time::Duration;

use futures_util::{SinkExt, StreamExt};
use reader_model::{ReaderError, ReaderResult, TtsWordBoundary};
use serde::Deserialize;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::tungstenite::http::HeaderValue;
use tokio_tungstenite::tungstenite::Message;

use crate::{generate_sec_ms_gec, CHROMIUM_FULL_VERSION, EDGE_API_TOKEN, EDGE_SPEECH_WSS_URL};

const OUTPUT_FORMAT: &str = "audio-24khz-48kbitrate-mono-mp3";
const INACTIVITY: Duration = Duration::from_secs(15);

pub struct SynthesizedAudio {
    pub mp3: Vec<u8>,
    pub boundaries: Vec<TtsWordBoundary>,
}

pub fn escape_xml(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            // control chars other than whitespace are invalid in XML
            c if (c as u32) < 0x20 && !matches!(c, '\n' | '\r' | '\t') => out.push(' '),
            c => out.push(c),
        }
    }
    out
}

pub fn gen_ssml(lang: &str, text: &str, voice: &str, rate: f64) -> String {
    format!(
        "<speak version=\"1.0\" xml:lang=\"{lang}\"><voice name=\"{voice}\"><prosody rate=\"{rate:.2}\">{}</prosody></voice></speak>",
        escape_xml(text)
    )
}

/// JS-`Date().toString()`-like timestamp (`Thu Jan 01 1970 00:00:00 GMT+0000 (Coordinated Universal Time)`).
pub fn js_date_string(unix_secs: i64) -> String {
    const DAYS: [&str; 7] = ["Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed"];
    const MONTHS: [&str; 12] = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ];
    let days = unix_secs.div_euclid(86_400);
    let rem = unix_secs.rem_euclid(86_400);
    // civil-from-days (Howard Hinnant)
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = if m <= 2 { y + 1 } else { y };
    format!(
        "{} {} {:02} {} {:02}:{:02}:{:02} GMT+0000 (Coordinated Universal Time)",
        DAYS[days.rem_euclid(7) as usize],
        MONTHS[(m - 1) as usize],
        d,
        y,
        rem / 3600,
        (rem % 3600) / 60,
        rem % 60
    )
}

#[derive(Deserialize)]
struct MetaBody {
    #[serde(rename = "Metadata", default)]
    metadata: Vec<MetaEntry>,
}
#[derive(Deserialize)]
struct MetaEntry {
    #[serde(rename = "Type", default)]
    kind: String,
    #[serde(rename = "Data")]
    data: Option<MetaData>,
}
#[derive(Deserialize)]
struct MetaData {
    #[serde(rename = "Offset", default)]
    offset: u64,
    #[serde(rename = "Duration", default)]
    duration: u64,
    text: Option<MetaText>,
}
#[derive(Deserialize)]
struct MetaText {
    #[serde(rename = "Text", default)]
    text: String,
}

pub fn parse_audio_metadata(body: &str) -> Vec<TtsWordBoundary> {
    let Ok(parsed) = serde_json::from_str::<MetaBody>(body.trim()) else {
        return vec![];
    };
    parsed
        .metadata
        .into_iter()
        .filter(|e| e.kind == "WordBoundary")
        .filter_map(|e| {
            let d = e.data?;
            let text = d.text?.text;
            if text.is_empty() {
                return None;
            }
            Some(TtsWordBoundary {
                offset_ticks: d.offset,
                duration_ticks: d.duration,
                text,
            })
        })
        .collect()
}

fn parse_headers(msg: &str) -> (std::collections::HashMap<String, String>, String) {
    let mut headers = std::collections::HashMap::new();
    let mut lines = msg.split('\n');
    for line in lines.by_ref() {
        let line = line.trim();
        if line.is_empty() {
            break;
        }
        if let Some((k, v)) = line.split_once(':') {
            headers.insert(k.trim().to_string(), v.trim().to_string());
        }
    }
    (headers, lines.collect::<Vec<_>>().join("\n"))
}

fn err(e: impl std::fmt::Display) -> ReaderError {
    ReaderError::Tts(e.to_string())
}

fn now_secs() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// Synthesize `text` with the Edge open TTS service.
pub async fn synthesize(
    text: &str,
    voice: &str,
    lang: &str,
    rate: f64,
) -> ReaderResult<SynthesizedAudio> {
    let connect_id = uuid::Uuid::new_v4().simple().to_string();
    let muid = uuid::Uuid::new_v4().simple().to_string().to_uppercase();
    let now_ms = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0);
    let url = format!(
        "{EDGE_SPEECH_WSS_URL}?ConnectionId={connect_id}&Ocp-Apim-Subscription-Key={EDGE_API_TOKEN}&Sec-MS-GEC={}&Sec-MS-GEC-Version=2-{CHROMIUM_FULL_VERSION}",
        generate_sec_ms_gec(now_ms)
    );
    let major = CHROMIUM_FULL_VERSION.split('.').next().unwrap_or("143");
    let mut req = url.into_client_request().map_err(err)?;
    {
        let h = req.headers_mut();
        let ua = format!(
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/{major}.0.0.0 Safari/537.36 Edg/{major}.0.0.0"
        );
        h.insert("User-Agent", HeaderValue::from_str(&ua).map_err(err)?);
        h.insert("Pragma", HeaderValue::from_static("no-cache"));
        h.insert("Cache-Control", HeaderValue::from_static("no-cache"));
        h.insert(
            "Origin",
            HeaderValue::from_static("chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold"),
        );
        h.insert(
            "Accept-Language",
            HeaderValue::from_static("en-US,en;q=0.9"),
        );
        h.insert(
            "Cookie",
            HeaderValue::from_str(&format!("muid={muid};")).map_err(err)?,
        );
    }

    let (mut ws, _) = tokio::time::timeout(INACTIVITY, tokio_tungstenite::connect_async(req))
        .await
        .map_err(|_| ReaderError::Tts("connect timed out".into()))?
        .map_err(err)?;

    let date = js_date_string(now_secs());
    let config_body = r#"{"context":{"synthesis":{"audio":{"metadataoptions":{"sentenceBoundaryEnabled":false,"wordBoundaryEnabled":true},"outputFormat":"audio-24khz-48kbitrate-mono-mp3"}}}}"#;
    debug_assert!(config_body.contains(OUTPUT_FORMAT));
    let config = format!(
        "Content-Type: application/json; charset=utf-8\r\nPath: speech.config\r\nX-Timestamp: {date}\r\n\r\n{config_body}"
    );
    let ssml = format!(
        "Content-Type: application/ssml+xml\r\nPath: ssml\r\nX-RequestId: {connect_id}\r\nX-Timestamp: {date}\r\n\r\n{}",
        gen_ssml(lang, text, voice, rate)
    );
    tokio::time::timeout(INACTIVITY, ws.send(Message::text(config)))
        .await
        .map_err(|_| ReaderError::Tts("timed out sending config".into()))?
        .map_err(err)?;
    tokio::time::timeout(INACTIVITY, ws.send(Message::text(ssml)))
        .await
        .map_err(|_| ReaderError::Tts("timed out sending ssml".into()))?
        .map_err(err)?;

    let mut mp3 = Vec::new();
    let mut boundaries = Vec::new();
    loop {
        let next = tokio::time::timeout(INACTIVITY, ws.next())
            .await
            .map_err(|_| ReaderError::Tts("timed out waiting for audio".into()))?;
        match next {
            Some(Ok(Message::Text(t))) => {
                let (headers, body) = parse_headers(t.as_str());
                match headers.get("Path").map(String::as_str) {
                    Some("audio.metadata") => boundaries.extend(parse_audio_metadata(&body)),
                    Some("turn.end") => break,
                    _ => {}
                }
            }
            Some(Ok(Message::Binary(b))) => {
                if b.len() >= 2 {
                    let header_len = u16::from_be_bytes([b[0], b[1]]) as usize;
                    if b.len() > header_len + 2 {
                        mp3.extend_from_slice(&b[2 + header_len..]);
                    }
                }
            }
            Some(Ok(Message::Close(_))) | None => break,
            Some(Ok(_)) => {}
            Some(Err(e)) => return Err(err(e)),
        }
    }
    let _ = tokio::time::timeout(Duration::from_secs(2), ws.close(None)).await;
    if mp3.is_empty() {
        return Err(ReaderError::Tts("no audio data received".into()));
    }
    Ok(SynthesizedAudio { mp3, boundaries })
}

/// Split reading text into speakable sentences (CJK + Latin punctuation).
pub fn split_sentences(text: &str, max_chars: usize) -> Vec<String> {
    let mut out = Vec::new();
    let mut cur = String::new();
    let chars: Vec<char> = text.chars().collect();
    let flush = |cur: &mut String, out: &mut Vec<String>| {
        let t = cur.trim();
        if t.chars().any(|c| c.is_alphanumeric()) {
            out.push(t.to_string());
        }
        cur.clear();
    };
    for (i, &c) in chars.iter().enumerate() {
        if c == '\n' || c == '\r' {
            flush(&mut cur, &mut out);
            continue;
        }
        cur.push(c);
        let strong = matches!(c, '。' | '！' | '？' | '!' | '?' | '；' | ';' | '…');
        let dot_end = c == '.' && chars.get(i + 1).map(|n| n.is_whitespace()).unwrap_or(true);
        let closing_quote = matches!(
            chars.get(i + 1),
            Some('”' | '’' | '"' | '」' | '』' | ')' | '）')
        );
        let len = cur.chars().count();
        let soft_break = len >= max_chars && matches!(c, '，' | ',' | '、' | '：' | ':' | ' ');
        if ((strong || dot_end) && !closing_quote) || soft_break || len >= max_chars * 2 {
            flush(&mut cur, &mut out);
        }
    }
    flush(&mut cur, &mut out);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ssml_escapes_and_wraps() {
        let s = gen_ssml("zh-CN", "a<b>&c", "zh-CN-XiaoxiaoNeural", 1.0);
        assert!(s.contains("a&lt;b&gt;&amp;c"));
        assert!(s.contains("voice name=\"zh-CN-XiaoxiaoNeural\""));
        assert!(s.contains("rate=\"1.00\""));
    }

    #[test]
    fn js_date_matches_known_epoch() {
        assert_eq!(
            js_date_string(0),
            "Thu Jan 01 1970 00:00:00 GMT+0000 (Coordinated Universal Time)"
        );
        assert_eq!(
            js_date_string(1_709_210_096),
            "Thu Feb 29 2024 12:34:56 GMT+0000 (Coordinated Universal Time)"
        );
    }

    #[test]
    fn parses_word_boundaries() {
        let body = r#"{"Metadata":[{"Type":"WordBoundary","Data":{"Offset":1000000,"Duration":2500000,"text":{"Text":"你好","Length":2,"BoundaryType":"WordBoundary"}}},{"Type":"SessionEnd","Data":{"Offset":9}}]}"#;
        let b = parse_audio_metadata(body);
        assert_eq!(b.len(), 1);
        assert_eq!(b[0].text, "你好");
        assert_eq!(b[0].offset_ticks, 1_000_000);
        assert_eq!(b[0].duration_ticks, 2_500_000);
    }

    #[test]
    fn splits_cjk_and_latin_sentences() {
        let v = split_sentences("你好。今天天气不错！Hello world. Next one?\n\n第三段", 80);
        assert_eq!(
            v,
            vec![
                "你好。",
                "今天天气不错！",
                "Hello world.",
                "Next one?",
                "第三段"
            ]
        );
    }

    #[test]
    fn keeps_closing_quote_with_sentence() {
        let v = split_sentences("他说：“走吧。”然后离开了。", 80);
        assert_eq!(v, vec!["他说：“走吧。”然后离开了。"]);
    }

    #[tokio::test]
    #[ignore = "live network check against api.msedgeservices.com"]
    async fn live_edge_tts_synthesizes_with_word_boundaries() {
        let _ = rustls::crypto::ring::default_provider().install_default();
        let audio = synthesize("你好，世界。", "zh-CN-XiaoxiaoNeural", "zh-CN", 1.0)
            .await
            .expect("Edge TTS websocket synthesis should succeed");
        assert!(!audio.mp3.is_empty(), "MP3 audio must not be empty");
        assert!(
            !audio.boundaries.is_empty(),
            "WordBoundary metadata must not be empty"
        );
    }
}
