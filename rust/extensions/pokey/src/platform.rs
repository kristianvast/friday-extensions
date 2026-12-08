use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};

use crate::config::{PokeyConfig, SoundPreset};
use crate::physics::TapLevel;
use crate::sound::synthesize_wav;

#[derive(Debug, Default)]
pub struct PlatformDriver {
    overlay: Option<Child>,
    overlay_active: bool,
}

impl PlatformDriver {
    #[must_use]
    pub const fn overlay_active(&self) -> bool {
        self.overlay_active
    }

    #[must_use]
    pub fn platform_name() -> &'static str {
        std::env::consts::OS
    }

    #[must_use]
    pub fn is_headless() -> bool {
        let forced = std::env::var("FRIDAY_POKEY_HEADLESS").as_deref() == Ok("1");
        #[cfg(target_os = "linux")]
        {
            forced
                || (std::env::var_os("DISPLAY").is_none()
                    && std::env::var_os("WAYLAND_DISPLAY").is_none())
        }
        #[cfg(not(target_os = "linux"))]
        {
            forced
        }
    }

    pub fn sync_overlay(&mut self, enabled: bool, presentation_mode: bool, config: &PokeyConfig) {
        if !enabled || Self::is_headless() {
            self.stop_overlay();
            return;
        }
        let state_path = runtime_dir().join("state.json");
        if let Some(parent) = state_path.parent()
            && fs::create_dir_all(parent).is_err()
        {
            return;
        }
        let payload = serde_json::json!({
            "enabled": enabled,
            "presentation_mode": presentation_mode,
            "config": config.to_json(),
        });
        if let Ok(text) = serde_json::to_string(&payload)
            && fs::write(&state_path, text).is_err()
        {
            return;
        }

        if let Some(child) = self.overlay.as_mut() {
            if matches!(child.try_wait(), Ok(None)) {
                self.overlay_active = true;
                return;
            }
            self.overlay = None;
            self.overlay_active = false;
        }

        if let Some(child) = spawn_native_overlay(&state_path) {
            self.overlay = Some(child);
            self.overlay_active = true;
        }
    }

    pub fn stop_overlay(&mut self) {
        if let Some(mut child) = self.overlay.take() {
            drop(child.kill());
            drop(child.wait());
        }
        self.overlay_active = false;
    }

    pub fn play_tap(&self, config: &PokeyConfig, level: TapLevel) {
        if config.muted || config.sound == SoundPreset::None || Self::is_headless() {
            return;
        }
        let path = if config.sound == SoundPreset::Custom {
            let Some(custom) = &config.custom_sound_path else {
                return;
            };
            PathBuf::from(custom)
        } else {
            let wav = synthesize_wav(config.sound, level, config.volume);
            if wav.is_empty() {
                return;
            }
            let dir = runtime_dir();
            if fs::create_dir_all(&dir).is_err() {
                return;
            }
            let file = dir.join(format!(
                "tap-{}-{}.wav",
                config.sound.as_str(),
                level.as_str()
            ));
            if fs::write(&file, wav).is_err() {
                return;
            }
            file
        };
        spawn_audio_player(&path, config.volume);
    }
}

impl Drop for PlatformDriver {
    fn drop(&mut self) {
        self.stop_overlay();
    }
}

fn runtime_dir() -> PathBuf {
    std::env::temp_dir().join("friday-pokey")
}

fn spawn_audio_player(path: &Path, volume: f64) {
    #[cfg(target_os = "windows")]
    {
        let escaped = path.to_string_lossy().replace('\'', "''");
        let cmd = format!("(New-Object Media.SoundPlayer '{escaped}').PlaySync()");
        drop(
            Command::new("powershell.exe")
                .args([
                    "-NoProfile",
                    "-NonInteractive",
                    "-WindowStyle",
                    "Hidden",
                    "-Command",
                    &cmd,
                ])
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn(),
        );
        let _ = volume;
    }
    #[cfg(target_os = "linux")]
    {
        let _ = volume;
        for bin in ["pw-play", "paplay", "aplay"] {
            if Command::new(bin)
                .arg(path)
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn()
                .is_ok()
            {
                break;
            }
        }
    }
    #[cfg(target_os = "macos")]
    {
        let vol = format!("{:.2}", volume.clamp(0.05, 1.0));
        drop(
            Command::new("afplay")
                .args(["-v", &vol])
                .arg(path)
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn(),
        );
    }
}

#[cfg(target_os = "windows")]
fn spawn_native_overlay(state_path: &Path) -> Option<Child> {
    let dir = runtime_dir();
    fs::create_dir_all(&dir).ok()?;
    let script_path = dir.join("pokey-overlay.ps1");
    fs::write(&script_path, crate::overlay_scripts::WINDOWS_OVERLAY_PS1).ok()?;
    Command::new("powershell.exe")
        .args([
            "-NoProfile",
            "-NonInteractive",
            "-WindowStyle",
            "Hidden",
            "-ExecutionPolicy",
            "Bypass",
            "-File",
        ])
        .arg(&script_path)
        .arg(state_path)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .ok()
}

#[cfg(target_os = "linux")]
fn spawn_native_overlay(state_path: &Path) -> Option<Child> {
    let dir = runtime_dir();
    fs::create_dir_all(&dir).ok()?;
    let script_path = dir.join("pokey-overlay.py");
    fs::write(&script_path, crate::overlay_scripts::LINUX_OVERLAY_PY).ok()?;
    Command::new("python3")
        .arg(&script_path)
        .arg(state_path)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .ok()
}

#[cfg(not(any(target_os = "windows", target_os = "linux")))]
fn spawn_native_overlay(_state_path: &Path) -> Option<Child> {
    None
}
