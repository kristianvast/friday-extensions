use serde_json::{Value, json};

pub use crate::catalog::{BUILT_IN, DEFAULT_SLUG};

pub const ZONE_COUNT: usize = 7;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum KeyZone {
    Alpha,
    Space,
    Enter,
    Backspace,
    Modifier,
    Numpad,
    Function,
}

impl KeyZone {
    pub const ALL: [Self; ZONE_COUNT] = [
        Self::Alpha,
        Self::Space,
        Self::Enter,
        Self::Backspace,
        Self::Modifier,
        Self::Numpad,
        Self::Function,
    ];

    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Alpha => "alpha",
            Self::Space => "space",
            Self::Enter => "enter",
            Self::Backspace => "backspace",
            Self::Modifier => "modifier",
            Self::Numpad => "numpad",
            Self::Function => "function",
        }
    }

    pub const fn index(self) -> usize {
        match self {
            Self::Alpha => 0,
            Self::Space => 1,
            Self::Enter => 2,
            Self::Backspace => 3,
            Self::Modifier => 4,
            Self::Numpad => 5,
            Self::Function => 6,
        }
    }
}

#[derive(Debug, Clone, Copy)]
pub struct SwitchAcousticSpec {
    pub slug: &'static str,
    pub brand: &'static str,
    pub name: &'static str,
    pub description: &'static str,
    pub colors: [&'static str; 2],
    pub is_new: bool,
    pub is_tactile: bool,
    pub sub_hz: f64,
    pub sub_gain: f64,
    pub body_hz: f64,
    pub body_q: f64,
    pub body_gain: f64,
    pub presence_hz: f64,
    pub presence_q: f64,
    pub presence_gain: f64,
    pub air_hz: f64,
    pub air_gain: f64,
    pub down_decay_ms: f64,
    pub up_decay_ms: f64,
    pub up_centroid_ratio: f64,
    pub up_gain_ratio: f64,
    pub click_burst_ms: f64,
    pub transient_sharpness: f64,
    pub space_resonance_hz: f64,
    pub enter_decay_scale: f64,
}

impl SwitchAcousticSpec {
    pub fn full_name(&self) -> String {
        format!("{} {}", self.brand, self.name)
    }

    pub fn to_json(&self) -> Value {
        json!({
            "slug": self.slug,
            "brand": self.brand,
            "name": self.name,
            "full_name": self.full_name(),
            "description": self.description,
            "colors": self.colors,
            "is_new": self.is_new,
            "tactile": self.is_tactile,
            "custom": false
        })
    }
}

pub fn normalize_slug(raw: &str) -> String {
    raw.trim().to_ascii_lowercase().replace(['_', ' '], "-")
}

pub fn resolve_builtin(query: &str) -> Option<&'static SwitchAcousticSpec> {
    let norm = normalize_slug(query);
    if norm.is_empty() {
        return None;
    }
    BUILT_IN.iter().find(|spec| {
        spec.slug == norm
            || normalize_slug(spec.name) == norm
            || normalize_slug(&spec.full_name()) == norm
            || (norm.len() >= 3 && normalize_slug(spec.name).contains(&norm))
    })
}

pub fn classify_key_name(key: &str) -> KeyZone {
    match normalize_slug(key).as_str() {
        "space" | " " => KeyZone::Space,
        "enter" | "return" | "\n" | "\r" => KeyZone::Enter,
        "backspace" | "delete" | "del" => KeyZone::Backspace,
        "shift" | "lshift" | "rshift" | "ctrl" | "control" | "alt" | "option" | "cmd"
        | "command" | "meta" | "super" | "tab" | "caps" | "capslock" | "esc" | "escape" => {
            KeyZone::Modifier
        }
        k if k.starts_with("num") || k.starts_with("kp-") => KeyZone::Numpad,
        k if k.starts_with('f')
            && k.len() >= 2
            && k.get(1..)
                .is_some_and(|rest| rest.chars().all(|c| c.is_ascii_digit())) =>
        {
            KeyZone::Function
        }
        _ => KeyZone::Alpha,
    }
}

pub const fn classify_keycode(key_code: i64) -> KeyZone {
    match key_code {
        49 => KeyZone::Space,
        36 | 76 => KeyZone::Enter,
        51 | 117 => KeyZone::Backspace,
        48 | 53..=63 => KeyZone::Modifier,
        65 | 67 | 69 | 71 | 75 | 78 | 81..=89 | 91 | 92 => KeyZone::Numpad,
        96..=101 | 103 | 105 | 107 | 109 | 111 | 113 | 118 | 120 | 122 => KeyZone::Function,
        _ => KeyZone::Alpha,
    }
}

pub fn spatial_pan_column(col: f32) -> f32 {
    (col.clamp(0.0, 1.0) * 2.0 - 1.0) * 0.65
}

pub fn spatial_pan_key(key: &str) -> f32 {
    let col = match normalize_slug(key).as_str() {
        "esc" | "escape" | "`" | "~" | "tab" | "caps" | "capslock" | "lshift" | "shift"
        | "ctrl" | "control" | "1" | "q" | "a" | "z" => 0.0,
        "2" | "w" | "s" | "x" | "alt" | "option" => 0.14,
        "3" | "e" | "d" | "c" | "cmd" | "command" => 0.25,
        "4" | "r" | "f" | "v" => 0.35,
        "5" | "t" | "g" | "b" => 0.44,
        "6" | "y" | "h" | "n" | "space" | " " => 0.50,
        "7" | "u" | "j" | "m" => 0.58,
        "8" | "i" | "k" | "," => 0.67,
        "9" | "o" | "l" | "." => 0.76,
        "0" | "p" | ";" | "/" => 0.85,
        "-" | "=" | "[" | "]" | "\\" | "'" | "enter" | "return" | "backspace" | "rshift"
        | "delete" | "del" => 0.94,
        k if k.starts_with("num") || k.starts_with("kp-") || k == "right" => 1.0,
        _ => 0.50,
    };
    spatial_pan_column(col)
}
