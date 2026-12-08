use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::packs::{CustomPackInfo, PackError, import_pack, list_custom_packs};
use crate::profiles::{DEFAULT_SLUG, resolve_switch};

const fn default_true() -> bool {
    true
}

const fn default_volume() -> f64 {
    0.75
}

const fn default_pitch_variation() -> f64 {
    0.35
}

fn default_switch() -> String {
    DEFAULT_SLUG.to_owned()
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[expect(
    clippy::struct_excessive_bools,
    reason = "persisted user settings schema mirrors Friday Keys extension preferences"
)]
pub struct KeysSettings {
    #[serde(default = "default_true")]
    pub enabled: bool,
    #[serde(rename = "switch", default = "default_switch")]
    pub active_switch: String,
    #[serde(default = "default_volume")]
    pub volume: f64,
    #[serde(default = "default_pitch_variation")]
    pub pitch_variation: f64,
    #[serde(default = "default_true")]
    pub spatial_audio: bool,
    #[serde(default = "default_true")]
    pub mouse_clicks: bool,
    #[serde(default = "default_true")]
    pub scroll_sounds: bool,
    #[serde(default = "default_true")]
    pub scroll_haptics: bool,
    #[serde(default = "default_true")]
    pub sleep_on_voice: bool,
    #[serde(default = "default_true")]
    pub sleep_on_mic: bool,
    #[serde(default = "default_true")]
    pub sleep_on_screen_share: bool,
    #[serde(default)]
    pub sleep_on_focus: bool,
    #[serde(default)]
    pub sleep_on_media: bool,
    #[serde(default)]
    pub output_device: String,
}

impl Default for KeysSettings {
    fn default() -> Self {
        Self {
            enabled: true,
            active_switch: DEFAULT_SLUG.to_owned(),
            volume: 0.75,
            pitch_variation: 0.35,
            spatial_audio: true,
            mouse_clicks: true,
            scroll_sounds: true,
            scroll_haptics: true,
            sleep_on_voice: true,
            sleep_on_mic: true,
            sleep_on_screen_share: true,
            sleep_on_focus: false,
            sleep_on_media: false,
            output_device: String::new(),
        }
    }
}

impl KeysSettings {
    pub fn migrate_legacy_switch(&mut self) {
        if let Some(profile) = resolve_switch(&self.active_switch)
            && self.active_switch != profile.slug
        {
            self.active_switch = profile.slug.to_owned();
        }
    }

    pub fn to_json(&self) -> Value {
        serde_json::to_value(self).unwrap_or_else(|_| json!({}))
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct KeysStats {
    #[serde(default = "today_utc_key")]
    pub day: String,
    #[serde(default)]
    pub today_keystrokes: u64,
    #[serde(default)]
    pub total_keystrokes: u64,
    #[serde(default)]
    pub today_clicks: u64,
    #[serde(default)]
    pub total_clicks: u64,
    #[serde(default)]
    pub today_scrolls: u64,
    #[serde(default)]
    pub total_scrolls: u64,
    #[serde(default)]
    pub per_switch: BTreeMap<String, u64>,
}

impl Default for KeysStats {
    fn default() -> Self {
        Self {
            day: today_utc_key(),
            today_keystrokes: 0,
            total_keystrokes: 0,
            today_clicks: 0,
            total_clicks: 0,
            today_scrolls: 0,
            total_scrolls: 0,
            per_switch: BTreeMap::new(),
        }
    }
}

impl KeysStats {
    pub fn rollover_if_needed(&mut self) {
        let today = today_utc_key();
        if self.day != today {
            self.day = today;
            self.today_keystrokes = 0;
            self.today_clicks = 0;
            self.today_scrolls = 0;
        }
    }

    pub fn favorite_switch(&self) -> &str {
        self.per_switch
            .iter()
            .max_by_key(|(_, count)| *count)
            .map_or(DEFAULT_SLUG, |(slug, _)| slug.as_str())
    }

    pub fn to_json(&self) -> Value {
        let mut val = serde_json::to_value(self).unwrap_or_else(|_| json!({}));
        if let Some(map) = val.as_object_mut() {
            map.insert(
                "favorite_switch".to_owned(),
                Value::String(self.favorite_switch().to_owned()),
            );
        }
        val
    }
}

#[derive(Debug)]
pub struct SettingsStore {
    pub root_dir: PathBuf,
    pub packs_dir: PathBuf,
    settings_path: PathBuf,
    stats_path: PathBuf,
    pub settings: KeysSettings,
    pub stats: KeysStats,
}

impl SettingsStore {
    pub fn open() -> Self {
        Self::open_at(resolve_home_dir())
    }

    pub fn open_at(root_dir: PathBuf) -> Self {
        let packs_dir = root_dir.join("packs");
        let settings_path = root_dir.join("settings.json");
        let stats_path = root_dir.join("stats.json");
        if let Err(err) = fs::create_dir_all(&packs_dir) {
            eprintln!("friday-keys: failed to create {}: {err}", packs_dir.display());
        }
        let mut settings = read_json::<KeysSettings>(&settings_path).unwrap_or_default();
        settings.migrate_legacy_switch();
        let mut stats = read_json::<KeysStats>(&stats_path).unwrap_or_default();
        stats.rollover_if_needed();
        Self {
            root_dir,
            packs_dir,
            settings_path,
            stats_path,
            settings,
            stats,
        }
    }

    pub fn reload(&mut self) {
        if let Some(mut loaded) = read_json::<KeysSettings>(&self.settings_path) {
            loaded.migrate_legacy_switch();
            self.settings = loaded;
        }
        if let Some(mut loaded) = read_json::<KeysStats>(&self.stats_path) {
            loaded.rollover_if_needed();
            self.stats = loaded;
        }
    }

    pub fn save_settings(&self) -> Result<(), String> {
        write_json(&self.settings_path, &self.settings)
    }

    pub fn flush_stats(&self) -> Result<(), String> {
        write_json(&self.stats_path, &self.stats)
    }

    pub fn record_keystrokes(&mut self, switch_id: &str, count: u64) {
        self.stats.rollover_if_needed();
        self.stats.today_keystrokes = self.stats.today_keystrokes.saturating_add(count);
        self.stats.total_keystrokes = self.stats.total_keystrokes.saturating_add(count);
        let entry = self
            .stats
            .per_switch
            .entry(switch_id.to_owned())
            .or_insert(0);
        *entry = entry.saturating_add(count);
    }

    pub fn reset_stats(&mut self) -> Result<KeysStats, String> {
        self.stats = KeysStats::default();
        self.flush_stats()?;
        Ok(self.stats.clone())
    }

    pub fn list_custom_packs(&self) -> Vec<CustomPackInfo> {
        list_custom_packs(&self.packs_dir)
    }

    pub fn import_pack(
        &self,
        source_dir: &Path,
        requested_id: Option<&str>,
    ) -> Result<CustomPackInfo, PackError> {
        import_pack(&self.packs_dir, source_dir, requested_id)
    }
}

pub fn resolve_home_dir() -> PathBuf {
    if let Some(env_dir) = std::env::var_os("FRIDAY_KEYS_HOME")
        && !env_dir.is_empty()
    {
        return PathBuf::from(env_dir);
    }
    dirs::home_dir()
        .unwrap_or_else(|| PathBuf::from("."))
        .join(".friday")
        .join("friday-keys")
}

fn read_json<T: for<'de> Deserialize<'de>>(path: &Path) -> Option<T> {
    let raw = fs::read_to_string(path).ok()?;
    serde_json::from_str(&raw).ok()
}

fn write_json<T: Serialize>(path: &Path, value: &T) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|e| format!("mkdir {}: {e}", parent.display()))?;
    }
    let body = serde_json::to_string_pretty(value).map_err(|e| format!("serialize: {e}"))?;
    fs::write(path, body).map_err(|e| format!("write {}: {e}", path.display()))
}

pub fn today_utc_key() -> String {
    let secs = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs());
    let days = i64::try_from(secs / 86_400).unwrap_or(0);
    let (year, month, day) = civil_from_days(days);
    format!("{year:04}-{month:02}-{day:02}")
}

fn civil_from_days(z: i64) -> (i64, u32, u32) {
    let z = z + 719_468;
    let era = z.div_euclid(146_097);
    let doe = u64::try_from(z - era * 146_097).unwrap_or(0);
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
    let y = i64::try_from(yoe).unwrap_or(0) + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = y + i64::from(m <= 2);
    (
        year,
        u32::try_from(m).unwrap_or(1),
        u32::try_from(d).unwrap_or(1),
    )
}
