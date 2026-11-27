use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TtsVoice {
    pub id: String,
    pub name: String,
    pub lang: String,
    pub gender: String,
    pub locale_display: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TtsWordBoundary {
    /// Start offset in 100-nanosecond ticks relative to sentence audio start.
    pub offset_ticks: u64,
    /// Duration in 100-nanosecond ticks.
    pub duration_ticks: u64,
    /// Verbatim text span.
    pub text: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TtsSentence {
    pub sentence_index: u32,
    pub section_index: u32,
    pub locator: String,
    pub text: String,
    pub lang: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TtsAudioArtifact {
    pub cache_key: String,
    pub audio_path: String,
    pub boundaries: Vec<TtsWordBoundary>,
}
