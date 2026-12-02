use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum DeviceFormFactor {
    Phone,
    Tablet,
}

impl DeviceFormFactor {
    pub fn global_scope(self) -> &'static str {
        match self {
            Self::Phone => "global:phone",
            Self::Tablet => "global:tablet",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum ColorMode {
    #[default]
    System,
    Light,
    Dark,
}

impl<'de> Deserialize<'de> for ColorMode {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        let raw = String::deserialize(deserializer)?;
        Ok(match raw.to_ascii_lowercase().as_str() {
            "light" => Self::Light,
            "dark" | "oled" => Self::Dark,
            _ => Self::System,
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ThemePreset {
    #[default]
    White,
    Sepia,
    Grass,
    Gray,
    DarkGray,
    OledBlack,
    Custom,
}

fn default_dark_theme_preset() -> ThemePreset {
    ThemePreset::DarkGray
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct CustomThemePalette {
    pub id: String,
    pub name: String,
    pub background_hex: String,
    pub text_hex: String,
    pub accent_hex: String,
    pub is_dark: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ReadingFlow {
    #[default]
    Paginated,
    Scrolled,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum PageTurnAnimation {
    #[default]
    Push,
    Slide,
    Curl,
    None,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ColumnMode {
    #[default]
    Auto,
    Single,
    Double,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum WritingMode {
    #[default]
    Auto,
    HorizontalTb,
    VerticalRl,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum TextAlignment {
    #[default]
    Justify,
    Left,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ChineseConversionMode {
    #[default]
    None,
    T2S,
    S2T,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum TapZoneMode {
    #[default]
    ThreeZone,
    FullScreenNext,
    Swapped,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ScreenOrientationLock {
    #[default]
    Auto,
    Portrait,
    Landscape,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ProgressDisplayStyle {
    #[default]
    Percentage,
    Fraction,
    RemainingPages,
}

/// Complete TXT & EPUB personalization profile (global or per-book).
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ViewSettings {
    // Typography
    pub font_family: String,
    pub cjk_font_family: String,
    pub custom_font_id: Option<String>,
    pub font_size_sp: f32,
    pub font_weight: u16,
    pub line_height: f32,
    pub paragraph_spacing_em: f32,
    pub text_indent_em: u8,
    pub letter_spacing_px: f32,
    pub text_alignment: TextAlignment,
    pub hyphenation: bool,
    pub override_book_font: bool,
    pub override_book_layout: bool,
    pub override_book_color: bool,
    pub chinese_conversion: ChineseConversionMode,

    // Theme & Eye Protection
    #[serde(default)]
    pub color_mode: ColorMode,
    #[serde(default)]
    pub theme_preset: ThemePreset,
    #[serde(default)]
    pub active_custom_theme_id: Option<String>,
    #[serde(default)]
    pub light_theme_preset: ThemePreset,
    #[serde(default)]
    pub light_custom_theme_id: Option<String>,
    #[serde(default = "default_dark_theme_preset")]
    pub dark_theme_preset: ThemePreset,
    #[serde(default)]
    pub dark_custom_theme_id: Option<String>,
    #[serde(default)]
    pub custom_themes: Vec<CustomThemePalette>,
    pub dim_images_in_dark: bool,
    pub invert_transparent_images_in_dark: bool,
    pub background_texture_id: String,
    pub background_texture_opacity: f32,

    // Layout & Page Geometry
    pub margin_top_dp: u16,
    pub margin_bottom_dp: u16,
    pub margin_left_dp: u16,
    pub margin_right_dp: u16,
    pub reading_flow: ReadingFlow,
    pub page_turn_animation: PageTurnAnimation,
    pub column_mode: ColumnMode,
    pub column_gap_dp: u16,
    pub max_line_width_dp: u16,
    pub writing_mode: WritingMode,

    // Header / Footer Chrome
    pub show_header: bool,
    pub show_footer: bool,
    pub progress_display_style: ProgressDisplayStyle,
    pub show_clock: bool,
    pub show_battery: bool,
    pub header_footer_font_size_sp: f32,

    // Controls & Ergonomics
    pub tap_zone_mode: TapZoneMode,
    pub volume_keys_to_flip: bool,
    pub left_edge_brightness_gesture: bool,
    pub keep_screen_on: bool,
    pub orientation_lock: ScreenOrientationLock,
}

impl ViewSettings {
    pub fn default_for(form_factor: DeviceFormFactor) -> Self {
        match form_factor {
            DeviceFormFactor::Phone => Self::default_for_phone(),
            DeviceFormFactor::Tablet => Self::default_for_tablet(),
        }
    }

    pub fn default_for_phone() -> Self {
        Self {
            font_family: "lxgw-wenkai".to_string(),
            cjk_font_family: "Noto Serif CJK".to_string(),
            custom_font_id: None,
            font_size_sp: 24.0,
            font_weight: 500,
            line_height: 1.55,
            paragraph_spacing_em: 0.6,
            text_indent_em: 2,
            letter_spacing_px: 0.2,
            text_alignment: TextAlignment::Justify,
            hyphenation: true,
            override_book_font: true,
            override_book_layout: true,
            override_book_color: false,
            chinese_conversion: ChineseConversionMode::None,

            color_mode: ColorMode::System,
            theme_preset: ThemePreset::White,
            active_custom_theme_id: None,
            light_theme_preset: ThemePreset::White,
            light_custom_theme_id: None,
            dark_theme_preset: ThemePreset::DarkGray,
            dark_custom_theme_id: None,
            custom_themes: Vec::new(),
            dim_images_in_dark: true,
            invert_transparent_images_in_dark: false,
            background_texture_id: "none".to_string(),
            background_texture_opacity: 0.35,

            margin_top_dp: 12,
            margin_bottom_dp: 12,
            margin_left_dp: 18,
            margin_right_dp: 18,
            reading_flow: ReadingFlow::Paginated,
            page_turn_animation: PageTurnAnimation::Push,
            column_mode: ColumnMode::Single,
            column_gap_dp: 24,
            max_line_width_dp: 680,
            writing_mode: WritingMode::Auto,

            show_header: true,
            show_footer: true,
            progress_display_style: ProgressDisplayStyle::Percentage,
            show_clock: true,
            show_battery: true,
            header_footer_font_size_sp: 12.0,

            tap_zone_mode: TapZoneMode::ThreeZone,
            volume_keys_to_flip: false,
            left_edge_brightness_gesture: true,
            keep_screen_on: false,
            orientation_lock: ScreenOrientationLock::Auto,
        }
    }

    pub fn default_for_tablet() -> Self {
        let mut s = Self::default_for_phone();
        s.font_size_sp = 24.0;
        s.margin_top_dp = 16;
        s.margin_bottom_dp = 16;
        s.margin_left_dp = 28;
        s.margin_right_dp = 28;
        s.column_mode = ColumnMode::Auto;
        s.column_gap_dp = 44;
        s.max_line_width_dp = 680;
        s
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn phone_and_tablet_defaults_differ_on_layout() {
        let phone = ViewSettings::default_for(DeviceFormFactor::Phone);
        let tablet = ViewSettings::default_for(DeviceFormFactor::Tablet);
        assert_eq!(phone.column_mode, ColumnMode::Single);
        assert_eq!(tablet.column_mode, ColumnMode::Auto);
        assert!(tablet.margin_left_dp > phone.margin_left_dp);
        assert!(tablet.column_gap_dp > phone.column_gap_dp);
    }

    #[test]
    fn settings_json_roundtrip() {
        let orig = ViewSettings::default_for_tablet();
        let json = serde_json::to_string(&orig).unwrap();
        let decoded: ViewSettings = serde_json::from_str(&json).unwrap();
        assert_eq!(orig, decoded);
    }

    #[test]
    fn legacy_oled_color_mode_deserializes_to_dark() {
        let mut orig = ViewSettings::default_for_phone();
        let mut value = serde_json::to_value(&orig).unwrap();
        value["colorMode"] = serde_json::Value::String("oled".to_string());
        let decoded: ViewSettings = serde_json::from_value(value).unwrap();
        orig.color_mode = ColorMode::Dark;
        assert_eq!(decoded.color_mode, ColorMode::Dark);
        assert_eq!(decoded.light_theme_preset, ThemePreset::White);
        assert_eq!(decoded.dark_theme_preset, ThemePreset::DarkGray);
        assert_eq!(decoded, orig);
    }
}
