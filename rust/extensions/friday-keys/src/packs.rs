use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};

use serde_json::{Value, json};

use crate::dsp::{MouseClips, SoundBank, SoundClip, load_embedded_mouse_clips};
use crate::profiles::{KeyZone, normalize_slug, resolve_switch};
pub use crate::wav::{PackError, parse_wav_mono_48k};

#[derive(Debug, Clone)]
pub struct CustomPackInfo {
    pub id: String,
    pub name: String,
    pub directory: PathBuf,
    pub wav_count: usize,
    pub format: String,
}

impl CustomPackInfo {
    pub fn to_json(&self) -> Value {
        json!({
            "slug": self.id,
            "brand": "Custom",
            "name": self.name,
            "full_name": self.name,
            "description": format!(
                "Custom WAV sound pack ({} audio files, {}).",
                self.wav_count, self.format
            ),
            "colors": ["#a7f3d0", "#34d399"],
            "is_new": false,
            "tactile": false,
            "custom": true,
            "path": self.directory.to_string_lossy(),
            "wav_count": self.wav_count
        })
    }
}

pub fn list_custom_packs(packs_dir: &Path) -> Vec<CustomPackInfo> {
    let Ok(entries) = fs::read_dir(packs_dir) else {
        return Vec::new();
    };
    let mut packs = Vec::new();
    for entry in entries.flatten() {
        let path = entry.path();
        if !path.is_dir() {
            continue;
        }
        let wav_count = collect_wav_files(&path).len();
        if wav_count == 0 {
            continue;
        }
        let dir_name = entry.file_name().to_string_lossy().into_owned();
        let (name, format) = inspect_pack_metadata(&path, &dir_name);
        packs.push(CustomPackInfo {
            id: normalize_slug(&dir_name),
            name,
            directory: path,
            wav_count,
            format,
        });
    }
    packs.sort_by(|a, b| a.id.cmp(&b.id));
    packs
}

pub fn import_pack(
    packs_dir: &Path,
    source_dir: &Path,
    requested_id: Option<&str>,
) -> Result<CustomPackInfo, PackError> {
    if !source_dir.is_dir() {
        return Err(PackError::NotFound(format!(
            "Pack folder not found at {}.",
            source_dir.display()
        )));
    }
    let wavs = collect_wav_files(source_dir);
    if wavs.is_empty() {
        return Err(PackError::NoAudioFiles(format!(
            "No .wav files found in {}.",
            source_dir.display()
        )));
    }
    for wav in &wavs {
        let raw =
            fs::read(wav).map_err(|e| PackError::Io(format!("read {}: {e}", wav.display())))?;
        let _ = parse_wav_mono_48k(&raw)?;
    }

    let fallback_name = source_dir
        .file_name()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_default();
    let chosen = requested_id
        .filter(|s| !s.trim().is_empty())
        .unwrap_or(&fallback_name);
    let pack_id = normalize_slug(chosen);
    if pack_id.is_empty() || resolve_switch(&pack_id).is_some() {
        return Err(PackError::InvalidId(format!(
            "Pack id '{pack_id}' is empty or collides with a built-in switch."
        )));
    }

    let dest = packs_dir.join(&pack_id);
    if dest.exists() {
        fs::remove_dir_all(&dest)
            .map_err(|e| PackError::Io(format!("remove {}: {e}", dest.display())))?;
    }
    fs::create_dir_all(&dest)
        .map_err(|e| PackError::Io(format!("mkdir {}: {e}", dest.display())))?;
    for entry in fs::read_dir(source_dir)
        .map_err(|e| PackError::Io(format!("readdir {}: {e}", source_dir.display())))?
        .flatten()
    {
        let src = entry.path();
        if src.is_file() {
            let target = dest.join(entry.file_name());
            fs::copy(&src, &target)
                .map_err(|e| PackError::Io(format!("copy {}: {e}", src.display())))?;
        }
    }
    list_custom_packs(packs_dir)
        .into_iter()
        .find(|pack| pack.id == pack_id)
        .ok_or_else(|| PackError::Io("Imported pack could not be verified.".to_owned()))
}

pub fn load_custom_pack_bank(pack: &CustomPackInfo) -> Result<SoundBank, PackError> {
    let mut named: BTreeMap<String, Vec<f32>> = BTreeMap::new();
    for path in collect_wav_files(&pack.directory) {
        let raw =
            fs::read(&path).map_err(|e| PackError::Io(format!("read {}: {e}", path.display())))?;
        let pcm = parse_wav_mono_48k(&raw)?;
        if let Some(stem) = path
            .file_stem()
            .map(|s| s.to_string_lossy().to_ascii_lowercase())
        {
            named.insert(stem, pcm);
        }
    }
    let fallback_down = named
        .get("down")
        .or_else(|| named.get("alpha"))
        .or_else(|| named.values().next())
        .cloned()
        .ok_or_else(|| {
            PackError::NoAudioFiles("custom pack has no decodable WAV files".to_owned())
        })?;
    let fallback_up = named
        .get("up")
        .cloned()
        .unwrap_or_else(|| attenuate_upstroke(&fallback_down));

    let mut clips = Vec::new();
    let mut zone_down = std::array::from_fn(|_| 0..0);
    let mut zone_up = std::array::from_fn(|_| 0..0);

    for (idx, zone) in KeyZone::ALL.into_iter().enumerate() {
        let z = zone.as_str();
        let down = named
            .get(&format!("{z}-down"))
            .or_else(|| named.get(&format!("{z}_down")))
            .or_else(|| named.get(z))
            .cloned()
            .unwrap_or_else(|| fallback_down.clone());
        let up = named
            .get(&format!("{z}-up"))
            .or_else(|| named.get(&format!("{z}_up")))
            .cloned()
            .unwrap_or_else(|| fallback_up.clone());

        let d_start = clips.len();
        clips.push(SoundClip { samples: down });
        if let Some(slot) = zone_down.get_mut(idx) {
            *slot = d_start..clips.len();
        }
        let u_start = clips.len();
        clips.push(SoundClip { samples: up });
        if let Some(slot) = zone_up.get_mut(idx) {
            *slot = u_start..clips.len();
        }
    }

    let mouse = load_embedded_mouse_clips().unwrap_or(MouseClips {
        down: Vec::new(),
        up: Vec::new(),
        scroll: Vec::new(),
    });

    let mouse_down_index = clips.len();
    clips.push(SoundClip {
        samples: named
            .get("mouse-down")
            .or_else(|| named.get("mouse"))
            .cloned()
            .unwrap_or(mouse.down),
    });
    let mouse_up_index = clips.len();
    clips.push(SoundClip {
        samples: named.get("mouse-up").cloned().unwrap_or(mouse.up),
    });
    let scroll_tick_index = clips.len();
    clips.push(SoundClip {
        samples: named.get("scroll").cloned().unwrap_or(mouse.scroll),
    });

    Ok(SoundBank {
        switch_id: pack.id.clone(),
        custom: true,
        clips,
        zone_down,
        zone_up,
        mouse_down_index,
        mouse_up_index,
        scroll_tick_index,
    })
}

fn collect_wav_files(dir: &Path) -> Vec<PathBuf> {
    let Ok(entries) = fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut files: Vec<PathBuf> = entries
        .flatten()
        .map(|entry| entry.path())
        .filter(|path| {
            path.is_file()
                && path
                    .extension()
                    .and_then(|ext| ext.to_str())
                    .is_some_and(|ext| ext.eq_ignore_ascii_case("wav"))
        })
        .collect();
    files.sort();
    files
}

fn inspect_pack_metadata(dir: &Path, fallback_name: &str) -> (String, String) {
    let config_path = dir.join("config.json");
    if let Ok(raw) = fs::read_to_string(&config_path)
        && let Ok(val) = serde_json::from_str::<Value>(&raw)
    {
        let name = val
            .get("name")
            .and_then(Value::as_str)
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(fallback_name)
            .to_owned();
        return (name, "mechvibes".to_owned());
    }
    (fallback_name.to_owned(), "wav-folder".to_owned())
}

fn attenuate_upstroke(samples: &[f32]) -> Vec<f32> {
    let mut out = Vec::with_capacity(samples.len());
    let mut prev = 0.0_f32;
    for &sample in samples {
        let hp = sample - 0.55 * prev;
        prev = sample;
        out.push(hp * 0.62);
    }
    out
}
