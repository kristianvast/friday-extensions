pub mod config;
mod overlay_scripts;
pub mod patch;
pub mod physics;
pub mod platform;
mod schema;
pub mod sound;

use std::path::PathBuf;
use std::sync::{Mutex, PoisonError};
use std::time::Instant;

use friday_plugin_abi::{DescribeReply, Plugin, export_plugin};
use serde_json::{Value, json};

use crate::config::{PointerStyle, PokeyConfig, SoundPreset};
use crate::patch::apply_config_args;
use crate::physics::{TapLevel, TapPhysics};
use crate::platform::PlatformDriver;

#[derive(Debug)]
struct EngineState {
    config_path: PathBuf,
    config: PokeyConfig,
    enabled: bool,
    presentation_mode: bool,
    physics: TapPhysics,
    driver: PlatformDriver,
    started_at: Instant,
}

impl Default for EngineState {
    fn default() -> Self {
        let config_path = PokeyConfig::storage_path();
        let config = PokeyConfig::load_from(&config_path);
        Self {
            config_path,
            config,
            enabled: false,
            presentation_mode: false,
            physics: TapPhysics::default(),
            driver: PlatformDriver::default(),
            started_at: Instant::now(),
        }
    }
}

#[derive(Debug, Default)]
pub struct PokeyPlugin {
    state: Mutex<EngineState>,
}

impl PokeyPlugin {
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    #[must_use]
    pub fn with_config_path(config_path: PathBuf) -> Self {
        let config = PokeyConfig::load_from(&config_path);
        Self {
            state: Mutex::new(EngineState {
                config_path,
                config,
                enabled: false,
                presentation_mode: false,
                physics: TapPhysics::default(),
                driver: PlatformDriver::default(),
                started_at: Instant::now(),
            }),
        }
    }

    fn status_json(st: &EngineState) -> Value {
        json!({
            "ok": true,
            "enabled": st.enabled,
            "presentation_mode": st.presentation_mode,
            "streak": st.physics.streak(),
            "platform": PlatformDriver::platform_name(),
            "overlay_active": st.driver.overlay_active(),
            "config": st.config.to_json(),
            "styles": PointerStyle::ALL.iter().map(|s| s.as_str()).collect::<Vec<_>>(),
            "sounds": SoundPreset::BUILTIN.iter().map(|s| s.as_str()).collect::<Vec<_>>(),
            "levels": TapLevel::ALL.iter().map(|l| l.as_str()).collect::<Vec<_>>(),
        })
    }

    fn toggle(&self, args: &Value) -> Value {
        let mut st = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        let req_enabled = args.get("enabled").and_then(Value::as_bool);
        let req_pres = args.get("presentation_mode").and_then(Value::as_bool);
        if let Some(flag) = req_enabled {
            st.enabled = flag;
        } else if req_pres.is_none() {
            st.enabled = !st.enabled;
        }
        if let Some(pres) = req_pres {
            st.presentation_mode = pres;
            if pres {
                st.enabled = true;
            }
        }
        if !st.enabled {
            st.presentation_mode = false;
            st.physics.reset();
        }
        let cfg = st.config.clone();
        let enabled = st.enabled;
        let pres = st.presentation_mode;
        st.driver.sync_overlay(enabled, pres, &cfg);
        Self::status_json(&st)
    }

    fn configure(&self, args: &Value) -> Value {
        let mut st = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        let mut updated = st.config.clone();
        if let Err(err) = apply_config_args(&mut updated, args) {
            return json!({ "error": err.to_string() });
        }
        let save_err = updated.save_to(&st.config_path).err();
        st.config = updated;
        let cfg = st.config.clone();
        let enabled = st.enabled;
        let pres = st.presentation_mode;
        st.driver.sync_overlay(enabled, pres, &cfg);
        let mut out = Self::status_json(&st);
        if let Some(err) = save_err
            && let Some(map) = out.as_object_mut()
        {
            map.insert(
                "warning".to_owned(),
                json!(format!("Could not save config: {err}")),
            );
        }
        out
    }

    fn poke(&self, args: &Value) -> Value {
        let mut st = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        let forced = match args.get("intensity").and_then(Value::as_str) {
            Some(raw) if !raw.is_empty() => match TapLevel::parse(raw) {
                Some(level) => Some(level),
                None => {
                    return json!({
                        "error": format!("Unknown intensity '{raw}'. Choose gentle, medium, strong, jab, or mega.")
                    });
                }
            },
            _ => None,
        };
        let count = usize::try_from(
            args.get("count")
                .and_then(Value::as_i64)
                .unwrap_or(1)
                .clamp(1, 6),
        )
        .unwrap_or(1);
        let x = args.get("x").and_then(Value::as_f64).unwrap_or(0.0);
        let y = args.get("y").and_then(Value::as_f64).unwrap_or(0.0);

        if !st.enabled {
            st.enabled = true;
        }
        let base_now = st.started_at.elapsed().as_secs_f64();
        let mood = st.config.mood;
        let mut last_level = TapLevel::Gentle;
        for idx in 0..count {
            let offset = f64::from(u8::try_from(idx).unwrap_or(0)) * 0.08;
            last_level = st.physics.trigger_click(base_now + offset, mood, forced);
        }
        let cfg = st.config.clone();
        let enabled = st.enabled;
        let pres = st.presentation_mode;
        st.driver.sync_overlay(enabled, pres, &cfg);
        st.driver.play_tap(&cfg, last_level);
        json!({
            "ok": true,
            "level": last_level.as_str(),
            "streak": st.physics.streak(),
            "count": count,
            "style": cfg.style.as_str(),
            "x": x,
            "y": y,
        })
    }
}

impl Plugin for PokeyPlugin {
    fn describe(&self, _friday_version: u32) -> DescribeReply {
        schema::describe_reply()
    }

    fn load(&self, _lease: &str) -> Value {
        let st = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        Self::status_json(&st)
    }

    fn call(&self, _tool: &str, _arguments: Value, _spoken: bool) -> Value {
        json!({ "error": "Pokey exposes no LLM tools; control it through Friday's UI or events." })
    }

    fn event(&self, name: &str, payload: Value) -> Value {
        match name {
            "pokey_toggle" => self.toggle(&payload),
            "pokey_configure" => self.configure(&payload),
            "pokey_poke" => self.poke(&payload),
            "pokey_status" => {
                let st = self.state.lock().unwrap_or_else(PoisonError::into_inner);
                Self::status_json(&st)
            }
            _ => json!({}),
        }
    }

    fn stop(&self, _reason: &str) -> Value {
        self.unload()
    }

    fn unload(&self) -> Value {
        let mut st = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        st.enabled = false;
        st.presentation_mode = false;
        st.physics.reset();
        st.driver.stop_overlay();
        json!({})
    }
}

export_plugin!(PokeyPlugin, PokeyPlugin::new);
