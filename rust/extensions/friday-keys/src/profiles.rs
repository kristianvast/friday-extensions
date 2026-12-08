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

    pub const fn from_u8(id: u8) -> Option<Self> {
        match id {
            0 => Some(Self::Alpha),
            1 => Some(Self::Space),
            2 => Some(Self::Enter),
            3 => Some(Self::Backspace),
            4 => Some(Self::Modifier),
            5 => Some(Self::Numpad),
            6 => Some(Self::Function),
            _ => None,
        }
    }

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
pub struct SwitchProfile {
    pub slug: &'static str,
    pub brand: &'static str,
    pub name: &'static str,
    pub description: &'static str,
    pub colors: [&'static str; 2],
    pub is_new: bool,
    pub is_tactile: bool,
    pub aliases: &'static [&'static str],
}

impl SwitchProfile {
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

pub fn resolve_switch(query: &str) -> Option<&'static SwitchProfile> {
    let norm = normalize_slug(query);
    if norm.is_empty() {
        return None;
    }
    BUILT_IN.iter().find(|profile| {
        let norm_name = normalize_slug(profile.name);
        let norm_full = normalize_slug(&profile.full_name());
        profile.slug == norm
            || norm_name == norm
            || norm_full == norm
            || profile.aliases.contains(&norm.as_str())
            || (norm.len() >= 3 && (norm_name.contains(&norm) || norm_full.contains(&norm)))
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
