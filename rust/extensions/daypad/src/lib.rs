pub mod calendar;
pub mod friday_context;
pub mod render;

use std::collections::BTreeMap;
use std::fs;
use std::path::Path;
use std::sync::{Mutex, PoisonError};

use friday_plugin_abi::{DescribeReply, Plugin, ToolSpec, export_plugin};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::calendar::{CivilDate, info_for};
use crate::friday_context::{config_path, read_agenda};
use crate::render::{RenderOptions, render_svg, write_preview};

const INSTRUCTIONS: &str = "Use daypad_* tools when the user wants to show or hide their desktop Daypad paper calendar, flip to the next/previous day, jump to a date or back to today, tear off the page, customize paper theme (auto/light/dark), size (small/large), always-on-top, midnight auto-turn, sounds, or Friday agenda display, check today's events/reminders/brief on the pad, or jot a short red-pen note on a date.";

const SUPPORTED_LANGUAGES: &[&str] = &[
    "en", "nb", "no", "de", "fr", "es", "it", "pt", "nl", "ru", "ja", "zh", "bg",
];

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
#[expect(
    clippy::struct_excessive_bools,
    reason = "persisted daypad.json mirrors macOS Swift DaypadConfig schema"
)]
pub struct DaypadConfig {
    pub visible: bool,
    #[serde(rename = "shownDate")]
    pub shown_date: Option<String>,
    #[serde(rename = "showCover")]
    pub show_cover: bool,
    pub appearance: String,
    pub size: String,
    #[serde(rename = "alwaysOnTop")]
    pub always_on_top: bool,
    #[serde(rename = "autoTurnMidnight")]
    pub auto_turn_midnight: bool,
    #[serde(rename = "soundEnabled")]
    pub sound_enabled: bool,
    #[serde(rename = "showFridayAgenda")]
    pub show_friday_agenda: bool,
    #[serde(rename = "showSavedItem")]
    pub show_saved_item: bool,
    pub language: Option<String>,
    pub notes: BTreeMap<String, String>,
    #[serde(rename = "tornCount")]
    pub torn_count: u64,
    #[serde(rename = "lastAutoTurnDay")]
    pub last_auto_turn_day: Option<String>,
}

impl Default for DaypadConfig {
    fn default() -> Self {
        Self {
            visible: true,
            shown_date: None,
            show_cover: true,
            appearance: "auto".to_owned(),
            size: "large".to_owned(),
            always_on_top: false,
            auto_turn_midnight: false,
            sound_enabled: true,
            show_friday_agenda: true,
            show_saved_item: true,
            language: None,
            notes: BTreeMap::new(),
            torn_count: 0,
            last_auto_turn_day: None,
        }
    }
}

impl DaypadConfig {
    fn load() -> Self {
        let path = config_path();
        fs::read_to_string(&path)
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default()
    }

    fn save(&self) {
        let path = config_path();
        if let Some(parent) = path.parent()
            && fs::create_dir_all(parent).is_err()
        {
            return;
        }
        if let Ok(text) = serde_json::to_string_pretty(self) {
            drop(fs::write(&path, text));
        }
    }

    fn resolved_dark(&self) -> bool {
        self.appearance == "dark"
    }

    fn to_json(&self) -> Value {
        let mut map = serde_json::Map::new();
        map.insert("visible".to_owned(), json!(self.visible));
        map.insert("show_cover".to_owned(), json!(self.show_cover));
        map.insert("appearance".to_owned(), json!(self.appearance));
        map.insert("resolved_dark".to_owned(), json!(self.resolved_dark()));
        map.insert("size".to_owned(), json!(self.size));
        map.insert("always_on_top".to_owned(), json!(self.always_on_top));
        map.insert(
            "auto_turn_midnight".to_owned(),
            json!(self.auto_turn_midnight),
        );
        map.insert("sound".to_owned(), json!(self.sound_enabled));
        map.insert("show_agenda".to_owned(), json!(self.show_friday_agenda));
        map.insert("show_saved".to_owned(), json!(self.show_saved_item));
        map.insert("torn_count".to_owned(), json!(self.torn_count));
        map.insert("notes_count".to_owned(), json!(self.notes.len()));
        if let Some(ref d) = self.shown_date {
            map.insert("shown_date".to_owned(), json!(d));
        }
        if let Some(ref l) = self.language {
            map.insert("language".to_owned(), json!(l));
        }
        Value::Object(map)
    }
}

#[derive(Debug)]
struct EngineState {
    config: DaypadConfig,
    shown_date: CivilDate,
    last_observed_today: String,
    loaded: bool,
}

impl Default for EngineState {
    fn default() -> Self {
        let config = DaypadConfig::load();
        let today = CivilDate::today_utc();
        let shown_date = config
            .shown_date
            .as_deref()
            .and_then(CivilDate::parse)
            .unwrap_or(today);
        Self {
            config,
            shown_date,
            last_observed_today: today.format_key(),
            loaded: false,
        }
    }
}

#[derive(Debug, Default)]
pub struct DaypadPlugin {
    state: Mutex<EngineState>,
}

impl DaypadPlugin {
    pub fn new() -> Self {
        Self::default()
    }

    fn status_locked(state: &EngineState) -> Value {
        let info = info_for(state.shown_date);
        let today = CivilDate::today_utc();
        let today_key = today.format_key();
        let agenda = read_agenda(
            state.shown_date,
            state.config.notes.get(&info.day_key).cloned(),
            state.config.show_saved_item,
            false,
        );
        json!({
            "loaded": state.loaded,
            "date": info.day_key,
            "today": today_key,
            "is_today": info.day_key == today_key,
            "weekday": info.weekday_name,
            "month": info.month_name,
            "day": info.date.day,
            "year": info.date.year.to_string(),
            "day_of_year": info.day_of_year,
            "week_of_year": info.week_of_year,
            "moon_phase": info.moon_phase,
            "moon_fraction": info.moon_fraction,
            "config": state.config.to_json(),
            "agenda": agenda.to_json(),
        })
    }

    fn handle_show(&self, args: &Value) -> Value {
        if let Some(v) = args.get("visible")
            && !v.is_boolean()
        {
            return json!({ "error": "visible must be true or false." });
        }
        if let Some(c) = args.get("cover")
            && !c.is_boolean()
        {
            return json!({ "error": "cover must be true or false." });
        }

        let mut guard = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(v) = args.get("visible").and_then(Value::as_bool) {
            guard.config.visible = v;
        } else if args.get("render_preview_path").is_none() {
            guard.config.visible = true;
        }
        if let Some(c) = args.get("cover").and_then(Value::as_bool) {
            guard.config.show_cover = c;
        }
        guard.config.save();

        let mut out = Self::status_locked(&guard);
        if let Some(preview_path) = args
            .get("render_preview_path")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
        {
            let info = info_for(guard.shown_date);
            let is_today = guard.shown_date == CivilDate::today_utc();
            let dark = args
                .get("dark")
                .and_then(Value::as_bool)
                .unwrap_or_else(|| guard.config.resolved_dark());
            let show_cover = args
                .get("cover")
                .and_then(Value::as_bool)
                .unwrap_or(guard.config.show_cover);
            let agenda = read_agenda(
                guard.shown_date,
                guard.config.notes.get(&info.day_key).cloned(),
                guard.config.show_saved_item,
                false,
            );
            let svg = render_svg(
                &info,
                &agenda,
                RenderOptions {
                    is_today,
                    dark,
                    show_cover,
                    show_agenda: guard.config.show_friday_agenda,
                },
            );
            if let Err(err) = write_preview(Path::new(preview_path), &svg) {
                return json!({ "error": err });
            }
            if let Some(obj) = out.as_object_mut() {
                obj.insert("preview_path".to_owned(), json!(preview_path));
            }
        }
        out
    }

    fn handle_turn(&self, args: &Value) -> Value {
        let mut guard = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        let direction = args
            .get("direction")
            .and_then(Value::as_str)
            .map(|s| s.trim().to_ascii_lowercase());
        let date_arg = args
            .get("date")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty());
        let days_arg = args.get("days").and_then(Value::as_i64);

        let mut is_tear = false;
        let (action, target) = if let Some(raw_date) = date_arg {
            let Some(parsed) = CivilDate::parse(raw_date) else {
                return json!({ "error": format!("Invalid date '{raw_date}'. Use YYYY-MM-DD.") });
            };
            ("jump", parsed)
        } else if let Some(days) = days_arg {
            if days == 0 || days.abs() > 3650 {
                return json!({ "error": "days must be a non-zero integer between -3650 and 3650." });
            }
            (
                if days > 0 { "next" } else { "prev" },
                guard.shown_date.add_days(days),
            )
        } else {
            match direction.as_deref() {
                None | Some("" | "next" | "forward" | "up" | "tomorrow") => {
                    let target = if guard.config.show_cover {
                        guard.shown_date
                    } else {
                        guard.shown_date.add_days(1)
                    };
                    ("next", target)
                }
                Some("prev" | "previous" | "back" | "down" | "yesterday") => {
                    ("prev", guard.shown_date.add_days(-1))
                }
                Some("today" | "now" | "reset") => ("today", CivilDate::today_utc()),
                Some("tear" | "rip" | "tear_off" | "tear-off") => {
                    is_tear = true;
                    let target = if guard.config.show_cover {
                        guard.shown_date
                    } else {
                        guard.shown_date.add_days(1)
                    };
                    ("tear", target)
                }
                Some(other) => {
                    return json!({ "error": format!("Invalid direction '{other}'. Use next, prev, today, or tear.") });
                }
            }
        };

        guard.shown_date = target;
        guard.config.shown_date = Some(target.format_key());
        guard.config.show_cover = false;
        if is_tear {
            guard.config.torn_count += 1;
        }
        guard.config.save();

        let mut out = Self::status_locked(&guard);
        if let Some(obj) = out.as_object_mut() {
            obj.insert("action".to_owned(), json!(action));
            obj.insert("torn".to_owned(), json!(is_tear));
        }
        out
    }

    fn handle_configure(&self, args: &Value) -> Value {
        let mut guard = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        let mut next = guard.config.clone();

        if let Some(raw) = args.get("appearance").and_then(Value::as_str) {
            match raw.trim().to_ascii_lowercase().as_str() {
                "auto" | "system" | "match" => "auto".clone_into(&mut next.appearance),
                "light" | "cream" | "day" => "light".clone_into(&mut next.appearance),
                "dark" | "charcoal" | "night" => "dark".clone_into(&mut next.appearance),
                _ => {
                    return json!({ "error": format!("Invalid appearance '{raw}'. Use auto, light, or dark.") });
                }
            }
        }
        if let Some(raw) = args.get("size").and_then(Value::as_str) {
            match raw.trim().to_ascii_lowercase().as_str() {
                "small" | "sm" | "compact" | "laptop" => "small".clone_into(&mut next.size),
                "large" | "lg" | "big" | "desktop" | "normal" => "large".clone_into(&mut next.size),
                _ => {
                    return json!({ "error": format!("Invalid size '{raw}'. Use small or large.") });
                }
            }
        }
        if let Some(v) = args.get("always_on_top") {
            let Some(b) = v.as_bool() else {
                return json!({ "error": "always_on_top must be true or false." });
            };
            next.always_on_top = b;
        }
        if let Some(v) = args.get("auto_turn_midnight") {
            let Some(b) = v.as_bool() else {
                return json!({ "error": "auto_turn_midnight must be true or false." });
            };
            next.auto_turn_midnight = b;
        }
        if let Some(v) = args.get("sound") {
            let Some(b) = v.as_bool() else {
                return json!({ "error": "sound must be true or false." });
            };
            next.sound_enabled = b;
        }
        if let Some(v) = args.get("show_agenda") {
            let Some(b) = v.as_bool() else {
                return json!({ "error": "show_agenda must be true or false." });
            };
            next.show_friday_agenda = b;
        }
        if let Some(v) = args.get("show_saved") {
            let Some(b) = v.as_bool() else {
                return json!({ "error": "show_saved must be true or false." });
            };
            next.show_saved_item = b;
        }
        if let Some(raw) = args.get("language").and_then(Value::as_str) {
            let cleaned = raw.trim().to_ascii_lowercase();
            if cleaned.is_empty() || cleaned == "auto" || cleaned == "system" {
                next.language = None;
            } else if SUPPORTED_LANGUAGES.contains(&cleaned.as_str()) {
                next.language = Some(cleaned);
            } else {
                return json!({
                    "error": format!("Unsupported language '{raw}'. Supported: {}, or auto.", SUPPORTED_LANGUAGES.join(", "))
                });
            }
        }

        next.save();
        guard.config = next;
        Self::status_locked(&guard)
    }

    fn handle_agenda(&self, args: &Value) -> Value {
        let mut guard = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        let target = if let Some(raw) = args
            .get("date")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            let Some(parsed) = CivilDate::parse(raw) else {
                return json!({ "error": format!("Invalid date '{raw}'. Use YYYY-MM-DD.") });
            };
            parsed
        } else {
            guard.shown_date
        };

        let key = target.format_key();
        if args.get("clear_note").and_then(Value::as_bool) == Some(true) {
            guard.config.notes.remove(&key);
            guard.config.save();
        } else if let Some(note) = args.get("note").and_then(Value::as_str) {
            let trimmed = note.trim();
            if trimmed.is_empty() {
                guard.config.notes.remove(&key);
            } else {
                guard
                    .config
                    .notes
                    .insert(key.clone(), trimmed.chars().take(120).collect());
            }
            guard.config.save();
        }

        let fetch_calendar = args
            .get("refresh")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        let note_val = guard.config.notes.get(&key).cloned();
        let include_saved = guard.config.show_saved_item;
        drop(guard);

        read_agenda(target, note_val, include_saved, fetch_calendar).to_json()
    }
}

impl Plugin for DaypadPlugin {
    fn describe(&self, _friday_version: u32) -> DescribeReply {
        DescribeReply {
            tools: vec![
                ToolSpec {
                    name: "daypad_status".to_owned(),
                    description: Some("Read the Daypad desktop paper calendar's current date, moon phase, week/day-of-year, visual settings, and Friday agenda summary.".to_owned()),
                    parameters: Some(json!({ "type": "object", "properties": {} })),
                    narrates: false,
                    voice: false,
                },
                ToolSpec {
                    name: "daypad_show".to_owned(),
                    description: Some("Show or hide the Daypad desktop paper calendar, display its gesture instruction cover page, or render a preview.".to_owned()),
                    parameters: Some(json!({
                        "type": "object",
                        "properties": {
                            "visible": { "type": "boolean" },
                            "cover": { "type": "boolean" },
                            "render_preview_path": { "type": "string" },
                            "dark": { "type": "boolean" }
                        }
                    })),
                    narrates: false,
                    voice: false,
                },
                ToolSpec {
                    name: "daypad_turn".to_owned(),
                    description: Some("Flip or tear the Daypad calendar page: next day, previous day, jump back to today, tear the page off, jump to a YYYY-MM-DD date, or step by N days.".to_owned()),
                    parameters: Some(json!({
                        "type": "object",
                        "properties": {
                            "direction": { "type": "string" },
                            "date": { "type": "string" },
                            "days": { "type": "integer" }
                        }
                    })),
                    narrates: false,
                    voice: false,
                },
                ToolSpec {
                    name: "daypad_configure".to_owned(),
                    description: Some("Customize Daypad's paper theme (auto, light, dark), size (small, large), always-on-top, midnight auto-turn, paper sounds, Friday agenda strip, saved note resurfacing, or language.".to_owned()),
                    parameters: Some(json!({
                        "type": "object",
                        "properties": {
                            "appearance": { "type": "string" },
                            "size": { "type": "string" },
                            "always_on_top": { "type": "boolean" },
                            "auto_turn_midnight": { "type": "boolean" },
                            "sound": { "type": "boolean" },
                            "show_agenda": { "type": "boolean" },
                            "show_saved": { "type": "boolean" },
                            "language": { "type": "string" }
                        }
                    })),
                    narrates: false,
                    voice: false,
                },
                ToolSpec {
                    name: "daypad_agenda".to_owned(),
                    description: Some("Read or refresh the Friday Calendar events, reminders, morning brief, and resurfaced saved note for a day, or jot/clear a short red-pen note on that date.".to_owned()),
                    parameters: Some(json!({
                        "type": "object",
                        "properties": {
                            "date": { "type": "string" },
                            "note": { "type": "string" },
                            "clear_note": { "type": "boolean" },
                            "refresh": { "type": "boolean" }
                        }
                    })),
                    narrates: false,
                    voice: false,
                },
            ],
            instructions: Some(INSTRUCTIONS.to_owned()),
            tick: Some(60.0),
            uses: Vec::new(),
        }
    }

    fn load(&self, _lease: &str) -> Value {
        let mut guard = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        guard.config = DaypadConfig::load();
        if let Some(d) = guard
            .config
            .shown_date
            .as_deref()
            .and_then(CivilDate::parse)
        {
            guard.shown_date = d;
        }
        guard.loaded = true;
        Self::status_locked(&guard)
    }

    fn call(&self, tool: &str, arguments: Value, _spoken: bool) -> Value {
        match tool {
            "daypad_status" => {
                let guard = self.state.lock().unwrap_or_else(PoisonError::into_inner);
                Self::status_locked(&guard)
            }
            "daypad_show" => self.handle_show(&arguments),
            "daypad_turn" => self.handle_turn(&arguments),
            "daypad_configure" => self.handle_configure(&arguments),
            "daypad_agenda" => self.handle_agenda(&arguments),
            _ => json!({ "error": "Unknown daypad tool." }),
        }
    }

    fn tick(&self) -> Value {
        let mut guard = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        let today = CivilDate::today_utc();
        let today_key = today.format_key();
        let rolled = today_key != guard.last_observed_today;
        guard.last_observed_today.clone_from(&today_key);
        if guard.config.auto_turn_midnight
            && guard.config.shown_date.as_deref() != Some(today_key.as_str())
            && guard.config.last_auto_turn_day.as_deref() != Some(today_key.as_str())
        {
            guard.config.last_auto_turn_day = Some(today_key.clone());
            guard.config.shown_date = Some(today_key);
            guard.config.show_cover = false;
            guard.shown_date = today;
            guard.config.save();
            if rolled {
                let info = info_for(today);
                return json!({
                    "note": format!("Daypad turned the page to {}, {} {}.", info.weekday_name, info.date.day, info.month_name)
                });
            }
        }
        json!({})
    }

    fn event(&self, name: &str, _payload: Value) -> Value {
        json!({ "ok": true, "event": name, "handled": true })
    }

    fn unload(&self) -> Value {
        let mut guard = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        guard.loaded = false;
        json!({})
    }
}

export_plugin!(DaypadPlugin, DaypadPlugin::new);
