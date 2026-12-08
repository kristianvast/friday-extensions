use std::fmt;

use serde_json::Value;

use crate::config::{PointerStyle, PokeyConfig, SoundPreset};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ConfigError {
    InvalidStyle(String),
    InvalidColor(String),
    InvalidSize(String),
    InvalidMood(String),
    InvalidSound(String),
    InvalidHotkey(String),
}

impl fmt::Display for ConfigError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidStyle(v) => write!(
                f,
                "Unknown pointer style '{v}'. Choose hand, paw, middle, arrow, or friday."
            ),
            Self::InvalidColor(v) => write!(
                f,
                "Invalid color '{v}'. Use a #RRGGBB hex code or preset like peach, mint, pink, white, black, or gold."
            ),
            Self::InvalidSize(v) => {
                write!(
                    f,
                    "Unknown size '{v}'. Use 0.5-2.5 or shy, normal, large, loud."
                )
            }
            Self::InvalidMood(v) => write!(
                f,
                "Unknown mood '{v}'. Use 0.0-1.0 or shy, polite, playful, chaotic, in_your_face."
            ),
            Self::InvalidSound(v) => write!(
                f,
                "Unknown sound '{v}'. Choose none, knock, tap, pop, slap, boop, or an existing audio file path."
            ),
            Self::InvalidHotkey(v) => write!(f, "Invalid hotkey '{v}'. Example: ctrl+option+p"),
        }
    }
}

impl std::error::Error for ConfigError {}

pub(crate) fn apply_config_args(cfg: &mut PokeyConfig, args: &Value) -> Result<(), ConfigError> {
    if let Some(raw) = args.get("style").and_then(Value::as_str) {
        cfg.style =
            PointerStyle::parse(raw).ok_or_else(|| ConfigError::InvalidStyle(raw.to_owned()))?;
    }
    if let Some(raw) = args.get("color").and_then(Value::as_str) {
        cfg.color_hex = PokeyConfig::parse_color(raw)
            .ok_or_else(|| ConfigError::InvalidColor(raw.to_owned()))?;
    }
    if let Some(num) = args.get("size").and_then(Value::as_f64) {
        cfg.size = num.clamp(0.5, 2.5);
    } else if let Some(raw) = args.get("size").and_then(Value::as_str) {
        cfg.size =
            PokeyConfig::parse_size(raw).ok_or_else(|| ConfigError::InvalidSize(raw.to_owned()))?;
    }
    if let Some(num) = args.get("mood").and_then(Value::as_f64) {
        cfg.mood = num.clamp(0.0, 1.0);
    } else if let Some(raw) = args.get("mood").and_then(Value::as_str) {
        cfg.mood =
            PokeyConfig::parse_mood(raw).ok_or_else(|| ConfigError::InvalidMood(raw.to_owned()))?;
    }
    if let Some(flashes) = args.get("flashes").and_then(Value::as_bool) {
        cfg.flashes_enabled = flashes;
    }
    if let Some(raw) = args.get("sound").and_then(Value::as_str) {
        let (preset, custom) =
            SoundPreset::parse(raw).ok_or_else(|| ConfigError::InvalidSound(raw.to_owned()))?;
        cfg.sound = preset;
        cfg.custom_sound_path = custom;
        if preset == SoundPreset::None {
            cfg.muted = true;
        }
    }
    if let Some(vol) = args.get("volume").and_then(Value::as_f64) {
        cfg.volume = vol.clamp(0.0, 1.0);
    }
    if let Some(muted) = args.get("muted").and_then(Value::as_bool) {
        cfg.muted = muted;
    }
    if let Some(hk) = args.get("hotkey").and_then(Value::as_str) {
        if !PokeyConfig::valid_hotkey(hk) {
            return Err(ConfigError::InvalidHotkey(hk.to_owned()));
        }
        cfg.toggle_hotkey = hk.to_ascii_lowercase();
    }
    if let Some(phk) = args.get("presentation_hotkey").and_then(Value::as_str) {
        if !PokeyConfig::valid_hotkey(phk) {
            return Err(ConfigError::InvalidHotkey(phk.to_owned()));
        }
        cfg.presentation_hotkey = phk.to_ascii_lowercase();
    }
    Ok(())
}
