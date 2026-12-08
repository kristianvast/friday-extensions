use std::fs;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum PointerStyle {
    Hand,
    Paw,
    Middle,
    Arrow,
    Friday,
}

impl PointerStyle {
    pub const ALL: [Self; 5] = [
        Self::Hand,
        Self::Paw,
        Self::Middle,
        Self::Arrow,
        Self::Friday,
    ];

    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Hand => "hand",
            Self::Paw => "paw",
            Self::Middle => "middle",
            Self::Arrow => "arrow",
            Self::Friday => "friday",
        }
    }

    #[must_use]
    pub fn parse(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "hand" | "tiny_hand" | "tiny-hand" | "finger" => Some(Self::Hand),
            "paw" | "cat_paw" | "cat-paw" | "cat" => Some(Self::Paw),
            "middle" | "middle_child" | "middle-child" | "bird" => Some(Self::Middle),
            "arrow" | "classic" | "classic_arrow" | "classic-arrow" | "cursor" => Some(Self::Arrow),
            "friday" | "eyes" | "friday_face" => Some(Self::Friday),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum SoundPreset {
    None,
    Knock,
    Tap,
    Pop,
    Slap,
    Boop,
    Custom,
}

impl SoundPreset {
    pub const BUILTIN: [Self; 6] = [
        Self::None,
        Self::Knock,
        Self::Tap,
        Self::Pop,
        Self::Slap,
        Self::Boop,
    ];

    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::None => "none",
            Self::Knock => "knock",
            Self::Tap => "tap",
            Self::Pop => "pop",
            Self::Slap => "slap",
            Self::Boop => "boop",
            Self::Custom => "custom",
        }
    }

    #[must_use]
    pub fn parse(raw: &str) -> Option<(Self, Option<String>)> {
        let trimmed = raw.trim();
        match trimmed.to_ascii_lowercase().as_str() {
            "none" | "off" | "silent" | "mute" => Some((Self::None, None)),
            "knock" | "wood" => Some((Self::Knock, None)),
            "tap" | "click" => Some((Self::Tap, None)),
            "pop" | "bubble" => Some((Self::Pop, None)),
            "slap" | "smack" => Some((Self::Slap, None)),
            "boop" | "friday" | "synth" => Some((Self::Boop, None)),
            _ => {
                let path = Path::new(trimmed);
                if path.is_file() {
                    Some((Self::Custom, Some(trimmed.to_owned())))
                } else {
                    None
                }
            }
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PokeyConfig {
    pub style: PointerStyle,
    pub color_hex: String,
    pub size: f64,
    pub mood: f64,
    pub flashes_enabled: bool,
    pub sound: SoundPreset,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub custom_sound_path: Option<String>,
    pub volume: f64,
    pub muted: bool,
    pub toggle_hotkey: String,
    pub presentation_hotkey: String,
}

impl Default for PokeyConfig {
    fn default() -> Self {
        Self {
            style: PointerStyle::Hand,
            color_hex: "#F7C6A3".to_owned(),
            size: 1.0,
            mood: 0.45,
            flashes_enabled: true,
            sound: SoundPreset::Knock,
            custom_sound_path: None,
            volume: 0.75,
            muted: false,
            toggle_hotkey: "ctrl+option+p".to_owned(),
            presentation_hotkey: "ctrl+option+t".to_owned(),
        }
    }
}

impl PokeyConfig {
    #[must_use]
    pub fn storage_path() -> PathBuf {
        if let Ok(override_path) = std::env::var("FRIDAY_POKEY_CONFIG")
            && !override_path.is_empty()
        {
            return PathBuf::from(override_path);
        }
        dirs::home_dir()
            .unwrap_or_else(|| PathBuf::from("."))
            .join(".friday")
            .join("pokey.json")
    }

    #[must_use]
    pub fn load_from(path: &Path) -> Self {
        fs::read_to_string(path)
            .ok()
            .and_then(|raw| serde_json::from_str(&raw).ok())
            .unwrap_or_default()
    }

    #[must_use]
    pub fn load() -> Self {
        Self::load_from(&Self::storage_path())
    }

    pub fn save_to(&self, path: &Path) -> Result<(), std::io::Error> {
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent)?;
        }
        let body = serde_json::to_string_pretty(self).map_err(std::io::Error::other)?;
        fs::write(path, body)
    }

    pub fn save(&self) -> Result<(), std::io::Error> {
        self.save_to(&Self::storage_path())
    }

    #[must_use]
    pub fn parse_color(raw: &str) -> Option<String> {
        let key = raw.trim().to_ascii_lowercase();
        let named = match key.as_str() {
            "peach" => Some("#F7C6A3"),
            "warm" => Some("#E8B088"),
            "tan" => Some("#C98D63"),
            "brown" => Some("#8E5A3C"),
            "espresso" => Some("#593524"),
            "mint" => Some("#34D399"),
            "pink" => Some("#F9A8D4"),
            "white" => Some("#F8FAFC"),
            "black" => Some("#1E293B"),
            "gold" => Some("#FACC15"),
            _ => None,
        };
        if let Some(hex) = named {
            return Some(hex.to_owned());
        }
        let hex = key.strip_prefix('#').unwrap_or(&key);
        if hex.len() == 6 && hex.bytes().all(|b| b.is_ascii_hexdigit()) {
            Some(format!("#{}", hex.to_ascii_uppercase()))
        } else {
            None
        }
    }

    #[must_use]
    pub fn parse_mood(raw: &str) -> Option<f64> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "shy" | "shy_finger" | "shy-finger" => Some(0.1),
            "polite" | "presentation" => Some(0.3),
            "playful" | "normal" => Some(0.55),
            "chaotic" | "loud" => Some(0.8),
            "in_your_face" | "in-your-face" | "wild" | "max" => Some(1.0),
            _ => None,
        }
    }

    #[must_use]
    pub fn parse_size(raw: &str) -> Option<f64> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "shy" | "tiny" | "small" => Some(0.7),
            "normal" | "medium" => Some(1.0),
            "large" | "big" => Some(1.5),
            "loud" | "huge" | "in_your_face" | "in-your-face" => Some(2.1),
            _ => None,
        }
    }

    #[must_use]
    pub fn valid_hotkey(spec: &str) -> bool {
        let parts: Vec<String> = spec
            .split('+')
            .map(|p| p.trim().to_ascii_lowercase())
            .filter(|p| !p.is_empty())
            .collect();
        let Some((key, mods)) = parts.split_last() else {
            return false;
        };
        let key_ok =
            key.len() == 1 && key.bytes().all(|b| b.is_ascii_alphanumeric()) || key == "space";
        let mods_ok = mods.iter().all(|m| {
            matches!(
                m.as_str(),
                "ctrl"
                    | "control"
                    | "opt"
                    | "option"
                    | "alt"
                    | "cmd"
                    | "command"
                    | "meta"
                    | "shift"
            )
        });
        key_ok && mods_ok
    }

    #[must_use]
    pub fn to_json(&self) -> Value {
        let mut obj = json!({
            "style": self.style.as_str(),
            "color": self.color_hex,
            "size": (self.size * 100.0).round() / 100.0,
            "mood": (self.mood * 100.0).round() / 100.0,
            "flashes": self.flashes_enabled,
            "sound": self.sound.as_str(),
            "volume": (self.volume * 100.0).round() / 100.0,
            "muted": self.muted,
            "toggle_hotkey": self.toggle_hotkey,
            "presentation_hotkey": self.presentation_hotkey,
        });
        if let Some(path) = &self.custom_sound_path
            && let Some(map) = obj.as_object_mut()
        {
            map.insert("custom_sound_path".to_owned(), json!(path));
        }
        obj
    }
}
