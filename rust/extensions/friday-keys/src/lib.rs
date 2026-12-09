mod catalog;
pub mod dsp;
mod mixer;
pub mod packs;
pub mod profiles;
mod runtime;
pub mod settings;
mod tools;
mod wav;

use std::path::PathBuf;
use std::sync::Mutex;

use friday_ext_common::{arg_bool, arg_str};
use friday_plugin_abi::{DescribeReply, Plugin, export_plugin};
use serde_json::{Value, json};

use crate::dsp::SAMPLE_RATE_F32;
use crate::profiles::BUILT_IN;
use crate::runtime::{KeysRuntime, build_bank};
use crate::settings::SettingsStore;
use crate::tools::{apply_setting_fields, render_preview_sequence, tool_specs};

const INSTRUCTIONS: &str = "When the user wants to turn mechanical keyboard sounds on or off, switch between mechanical switches (Everglide Oreo, Everglide Crystal Purple, CherryMX Black PBT, CherryMX Red ABS, CherryMX Brown PBT, CherryMX Blue PBT, Topre Purple Hybrid PBT, or custom WAV packs), adjust typing volume, toggle mouse clicks, scroll haptics, spatial audio, or sleep triggers, preview a switch sound, or check typing stats, call the friday_keys_* tools. Use friday_keys_configure to change settings, friday_keys_preview to play a short typing sample, friday_keys_packs to list or import custom WAV packs, friday_keys_stats for keystroke counts, and friday_keys_status to inspect current state.";

#[derive(Debug)]
pub struct KeysPlugin {
    runtime: Mutex<KeysRuntime>,
}

impl Default for KeysPlugin {
    fn default() -> Self {
        Self::new()
    }
}

impl KeysPlugin {
    pub fn new() -> Self {
        Self {
            runtime: Mutex::new(KeysRuntime::new(SettingsStore::open())),
        }
    }

    pub fn with_home(home: PathBuf) -> Self {
        Self {
            runtime: Mutex::new(KeysRuntime::new(SettingsStore::open_at(home))),
        }
    }

    fn lock_runtime(&self) -> std::sync::MutexGuard<'_, KeysRuntime> {
        match self.runtime.lock() {
            Ok(guard) => guard,
            Err(poisoned) => poisoned.into_inner(),
        }
    }
}

impl Plugin for KeysPlugin {
    fn describe(&self, _friday_version: u32) -> DescribeReply {
        DescribeReply {
            tools: tool_specs(),
            instructions: Some(INSTRUCTIONS.to_owned()),
            tick: None,
            uses: Vec::new(),
        }
    }

    fn load(&self, _lease: &str) -> Value {
        let mut rt = self.lock_runtime();
        rt.store.reload();
        rt.bank = build_bank(&rt.store, &rt.store.settings.active_switch);
        rt.active = true;
        json!({ "ok": true })
    }

    fn unload(&self) -> Value {
        let mut rt = self.lock_runtime();
        if let Err(err) = rt.store.flush_stats() {
            eprintln!("friday-keys: failed to flush stats on unload: {err}");
        }
        rt.active = false;
        json!({})
    }

    fn event(&self, name: &str, payload: Value) -> Value {
        let mut rt = self.lock_runtime();
        match name {
            "voice_state" => {
                if let Some(active) = payload.get("active").and_then(Value::as_bool) {
                    rt.sleep.voice_active = active;
                }
            }
            "sleep_signal" => {
                if let Some(v) = payload.get("voice").and_then(Value::as_bool) {
                    rt.sleep.voice_active = v;
                }
                if let Some(v) = payload.get("mic").and_then(Value::as_bool) {
                    rt.sleep.mic_active = v;
                }
                if let Some(v) = payload.get("screen_share").and_then(Value::as_bool) {
                    rt.sleep.screen_share_active = v;
                }
                if let Some(v) = payload.get("focus").and_then(Value::as_bool) {
                    rt.sleep.focus_active = v;
                }
                if let Some(v) = payload.get("media").and_then(Value::as_bool) {
                    rt.sleep.media_active = v;
                }
            }
            _ => {}
        }
        let reason = rt.sleep_reason();
        json!({ "sleeping": reason.is_some(), "sleep_reason": reason })
    }

    fn call(&self, tool: &str, arguments: Value, _spoken: bool) -> Value {
        match tool {
            "friday_keys_status" => self.handle_status(),
            "friday_keys_configure" => self.handle_configure(&arguments),
            "friday_keys_preview" => self.handle_preview(&arguments),
            "friday_keys_stats" => self.handle_stats(&arguments),
            "friday_keys_packs" => self.handle_packs(&arguments),
            _ => json!({ "error": format!("unknown tool: {tool}") }),
        }
    }
}

impl KeysPlugin {
    fn handle_status(&self) -> Value {
        let rt = self.lock_runtime();
        let mut switches: Vec<Value> = BUILT_IN
            .iter()
            .map(profiles::SwitchProfile::to_json)
            .collect();
        for pack in rt.store.list_custom_packs() {
            switches.push(pack.to_json());
        }
        let reason = rt.sleep_reason();
        json!({
            "active": rt.active,
            "sleeping": reason.is_some(),
            "sleep_reason": reason,
            "settings": rt.store.settings.to_json(),
            "switches": switches,
            "stats": rt.store.stats.to_json()
        })
    }

    fn handle_configure(&self, args: &Value) -> Value {
        let mut rt = self.lock_runtime();
        if let Some(raw_switch) = args.get("switch").and_then(Value::as_str) {
            match rt.resolve_switch_bank(raw_switch) {
                Ok(bank) => {
                    rt.store.settings.active_switch.clone_from(&bank.switch_id);
                    rt.bank = bank;
                }
                Err(error) => return json!({ "error": error }),
            }
        }
        apply_setting_fields(&mut rt.store.settings, args);
        if let Err(error) = rt.store.save_settings() {
            return json!({ "error": error });
        }
        json!({
            "ok": true,
            "active_switch": rt.store.settings.active_switch,
            "settings": rt.store.settings.to_json()
        })
    }

    fn handle_preview(&self, args: &Value) -> Value {
        let mut rt = self.lock_runtime();
        let bank = if let Some(query) = args.get("switch").and_then(Value::as_str) {
            match rt.resolve_switch_bank(query) {
                Ok(b) => b,
                Err(error) => return json!({ "error": error }),
            }
        } else {
            rt.bank.clone()
        };
        let text = args
            .get("text")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .unwrap_or("hello world");

        let settings = rt.store.settings.clone();
        let (frames, peak, keystrokes) = render_preview_sequence(&bank, text, &settings);
        rt.store.record_keystrokes(&bank.switch_id, keystrokes);
        if let Err(err) = rt.store.flush_stats() {
            eprintln!("friday-keys: failed to flush preview stats: {err}");
        }

        #[expect(
            clippy::cast_precision_loss,
            reason = "preview frame count is small and fits accurately in f64"
        )]
        let duration_ms = (frames as f64 / f64::from(SAMPLE_RATE_F32)) * 1000.0;
        json!({
            "ok": true,
            "switch": bank.switch_id,
            "custom": bank.custom,
            "keystrokes": keystrokes,
            "frames": frames,
            "duration_ms": (duration_ms * 10.0).round() / 10.0,
            "peak": peak,
            "played": false
        })
    }

    fn handle_stats(&self, args: &Value) -> Value {
        let mut rt = self.lock_runtime();
        if arg_bool(args, "reset") {
            return match rt.store.reset_stats() {
                Ok(stats) => stats.to_json(),
                Err(error) => json!({ "error": error }),
            };
        }
        rt.store.stats.rollover_if_needed();
        rt.store.stats.to_json()
    }

    fn handle_packs(&self, args: &Value) -> Value {
        let rt = self.lock_runtime();
        let raw_action = arg_str(args, "action");
        let action = if raw_action.is_empty() {
            "list"
        } else {
            raw_action
        };
        match action {
            "list" => {
                let packs: Vec<Value> = rt
                    .store
                    .list_custom_packs()
                    .iter()
                    .map(packs::CustomPackInfo::to_json)
                    .collect();
                json!({ "packs": packs, "packs_dir": rt.store.packs_dir.to_string_lossy() })
            }
            "import" => {
                let Some(path) = args.get("path").and_then(Value::as_str) else {
                    return json!({ "error": "Missing required 'path' argument for import." });
                };
                match rt
                    .store
                    .import_pack(&PathBuf::from(path), args.get("id").and_then(Value::as_str))
                {
                    Ok(pack) => json!({ "ok": true, "pack": pack.to_json() }),
                    Err(error) => json!({ "error": error.to_string() }),
                }
            }
            other => {
                json!({ "error": format!("Unsupported action '{other}'. Use 'list' or 'import'.") })
            }
        }
    }
}

export_plugin!(KeysPlugin, KeysPlugin::new);
