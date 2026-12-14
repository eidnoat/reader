use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TranslationHeader {
    pub name: String,
    pub value: String,
}

/// 仅存于平台系统安全存储与运行时内存，绝不落盘进普通配置或 sqlite。
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TranslationSecrets {
    #[serde(default)]
    pub api_key: String,
    #[serde(default)]
    pub extra_headers: Vec<TranslationHeader>,
}

#[derive(Debug, Clone, Copy, Default, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum TranslationSyncState {
    #[default]
    LocalOnly,
    Synced,
    NeedsPassphraseSetup,
    NeedsPassphraseUnlock,
}

impl TranslationSyncState {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::LocalOnly => "localOnly",
            Self::Synced => "synced",
            Self::NeedsPassphraseSetup => "needsPassphraseSetup",
            Self::NeedsPassphraseUnlock => "needsPassphraseUnlock",
        }
    }

    pub fn from_str_lossy(s: &str) -> Self {
        match s.trim() {
            "synced" => Self::Synced,
            "needsPassphraseSetup" => Self::NeedsPassphraseSetup,
            "needsPassphraseUnlock" => Self::NeedsPassphraseUnlock,
            _ => Self::LocalOnly,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TranslationConfig {
    /// 总开关（仅本机生效，绝不参与云同步）
    #[serde(default)]
    pub enabled: bool,
    /// 预设模板 id："openai" | "azure"
    #[serde(default = "default_preset")]
    pub preset: String,
    #[serde(default)]
    pub base_url: String,
    #[serde(default)]
    pub model: String,
    /// Azure Translator 区域（如 eastasia；全局资源可留空）
    #[serde(default)]
    pub region: String,
    /// 设置中的默认目标语言（仅作为新书初始值）
    #[serde(default = "default_target_lang")]
    pub default_target_lang: String,
    /// 本机连通性测试通过标记（连接参数修改时重置，跨设备解锁后置 true）
    #[serde(default)]
    pub last_test_ok: bool,
    /// 非密钥配置最近修改时间戳（ms）
    #[serde(default)]
    pub updated_at: i64,
    /// 勾选「同步清除云端」时写入的墓碑时间戳（ms）
    #[serde(default)]
    pub cleared_at: i64,
    #[serde(default)]
    pub sync_state: TranslationSyncState,
}

impl Default for TranslationConfig {
    fn default() -> Self {
        Self {
            enabled: false,
            preset: default_preset(),
            base_url: String::new(),
            model: String::new(),
            region: String::new(),
            default_target_lang: default_target_lang(),
            last_test_ok: false,
            updated_at: 0,
            cleared_at: 0,
            sync_state: TranslationSyncState::LocalOnly,
        }
    }
}

impl TranslationConfig {
    /// 决定划词操作栏/右键菜单是否展示「翻译」入口。
    pub fn is_available(&self, secrets: &TranslationSecrets) -> bool {
        if !self.enabled
            || !self.last_test_ok
            || self.base_url.trim().is_empty()
            || self.sync_state == TranslationSyncState::NeedsPassphraseUnlock
        {
            return false;
        }
        if self.preset == "azure" {
            !secrets.api_key.trim().is_empty()
        } else {
            !self.model.trim().is_empty()
        }
    }
}

fn default_preset() -> String {
    "openai".into()
}

fn default_target_lang() -> String {
    "zh-Hans".into()
}

/// 常用目标语言白名单（PRD 约束：仅常用语言）
pub const COMMON_TARGET_LANGS: &[&str] = &[
    "zh-Hans", "en", "ja", "ko", "fr", "de", "es", "ru",
];

pub fn normalize_target_lang(code: &str) -> &'static str {
    let trimmed = code.trim();
    COMMON_TARGET_LANGS
        .iter()
        .copied()
        .find(|&lang| lang == trimmed)
        .unwrap_or("zh-Hans")
}

pub fn target_lang_prompt_name(code: &str) -> &'static str {
    match code {
        "zh-Hans" => "Simplified Chinese (zh-Hans)",
        "zh-Hant" => "Traditional Chinese (zh-Hant)",
        "en" => "English (en)",
        "ja" => "Japanese (ja)",
        "ko" => "Korean (ko)",
        "fr" => "French (fr)",
        "de" => "German (de)",
        "es" => "Spanish (es)",
        "ru" => "Russian (ru)",
        _ => "Simplified Chinese (zh-Hans)",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn translation_config_defaults_and_availability() {
        let mut cfg = TranslationConfig::default();
        let empty = TranslationSecrets::default();
        assert!(!cfg.is_available(&empty));

        cfg.enabled = true;
        cfg.last_test_ok = true;
        cfg.base_url = "https://api.openai.com/v1".into();
        cfg.model = "gpt-4o-mini".into();
        assert!(cfg.is_available(&empty));

        let with_key = TranslationSecrets {
            api_key: "sk-test".into(),
            extra_headers: vec![],
        };
        assert!(cfg.is_available(&with_key));

        // NeedsPassphraseUnlock blocks availability even if enabled
        cfg.sync_state = TranslationSyncState::NeedsPassphraseUnlock;
        assert!(!cfg.is_available(&with_key));
    }

    #[test]
    fn target_lang_normalization_falls_back_to_zh_hans() {
        assert_eq!(normalize_target_lang("ja"), "ja");
        // Traditional Chinese is no longer offered as a preset target language.
        assert_eq!(normalize_target_lang(" zh-Hant "), "zh-Hans");
        assert!(!COMMON_TARGET_LANGS.contains(&"zh-Hant"));
        assert_eq!(normalize_target_lang("unknown"), "zh-Hans");
        assert_eq!(target_lang_prompt_name("ja"), "Japanese (ja)");
    }
}
