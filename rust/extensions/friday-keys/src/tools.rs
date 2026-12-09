use friday_plugin_abi::ToolSpec;
use serde_json::{Value, json};

use crate::dsp::{SoundBank, StereoRenderParams, render_stereo_clip};
use crate::profiles::{classify_key_name, spatial_pan_key};
use crate::settings::KeysSettings;

pub(crate) fn apply_setting_fields(settings: &mut KeysSettings, args: &Value) {
    if let Some(v) = args.get("enabled").and_then(Value::as_bool) {
        settings.enabled = v;
    }
    if let Some(v) = args.get("volume").and_then(Value::as_f64) {
        settings.volume = v.clamp(0.0, 1.2);
    }
    if let Some(v) = args.get("pitch_variation").and_then(Value::as_f64) {
        settings.pitch_variation = v.clamp(0.0, 1.0);
    }
    if let Some(v) = args.get("spatial_audio").and_then(Value::as_bool) {
        settings.spatial_audio = v;
    }
    if let Some(v) = args.get("mouse_clicks").and_then(Value::as_bool) {
        settings.mouse_clicks = v;
    }
    if let Some(v) = args.get("scroll_sounds").and_then(Value::as_bool) {
        settings.scroll_sounds = v;
    }
    if let Some(v) = args.get("scroll_haptics").and_then(Value::as_bool) {
        settings.scroll_haptics = v;
    }
    if let Some(v) = args.get("sleep_on_voice").and_then(Value::as_bool) {
        settings.sleep_on_voice = v;
    }
    if let Some(v) = args.get("sleep_on_mic").and_then(Value::as_bool) {
        settings.sleep_on_mic = v;
    }
    if let Some(v) = args.get("sleep_on_screen_share").and_then(Value::as_bool) {
        settings.sleep_on_screen_share = v;
    }
    if let Some(v) = args.get("sleep_on_focus").and_then(Value::as_bool) {
        settings.sleep_on_focus = v;
    }
    if let Some(v) = args.get("sleep_on_media").and_then(Value::as_bool) {
        settings.sleep_on_media = v;
    }
    if let Some(v) = args.get("output_device").and_then(Value::as_str) {
        v.clone_into(&mut settings.output_device);
    }
}

#[expect(
    clippy::cast_possible_truncation,
    reason = "settings volume/pitch are clamped to [0.0, 1.2] and fit cleanly in f32"
)]
pub(crate) fn render_preview_sequence(
    bank: &SoundBank,
    text: &str,
    settings: &KeysSettings,
) -> (usize, f32, u64) {
    let mut total_frames = 0_usize;
    let mut peak = 0.0_f32;
    let mut keystrokes = 0_u64;
    let mut seed: u64 = 0xD1B5_4A32_D192_ED03;

    for ch in text.chars().take(64) {
        let key_str = ch.to_string();
        let zone = classify_key_name(&key_str);
        let pan = if settings.spatial_audio {
            spatial_pan_key(&key_str)
        } else {
            0.0
        };
        for is_down in [true, false] {
            seed = seed.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1);
            if let Some(mono) = bank.clip_for(zone, is_down, seed) {
                let stereo = render_stereo_clip(
                    mono,
                    StereoRenderParams {
                        pan,
                        volume: settings.volume as f32,
                        pitch_variation: settings.pitch_variation as f32,
                        seed,
                    },
                );
                total_frames = total_frames.saturating_add(stereo.len());
                for frame in &stereo {
                    peak = peak.max(frame[0].abs()).max(frame[1].abs());
                }
            }
        }
        keystrokes = keystrokes.saturating_add(1);
    }
    (total_frames, peak, keystrokes)
}

pub(crate) fn tool_specs() -> Vec<ToolSpec> {
    vec![
        ToolSpec {
            name: "friday_keys_status".to_owned(),
            description: Some("Inspect Friday Keys active state, sleep status, settings, available switches, and typing stats.".to_owned()),
            parameters: Some(json!({ "type": "object", "properties": {} })),
            narrates: false,
            voice: false,
        },
        ToolSpec {
            name: "friday_keys_configure".to_owned(),
            description: Some("Update Friday Keys settings including active switch, volume, pitch variation, spatial audio, mouse/scroll sounds, and sleep triggers.".to_owned()),
            parameters: Some(json!({
                "type": "object",
                "properties": {
                    "enabled": { "type": "boolean" },
                    "switch": { "type": "string" },
                    "volume": { "type": "number" },
                    "pitch_variation": { "type": "number" },
                    "spatial_audio": { "type": "boolean" },
                    "mouse_clicks": { "type": "boolean" },
                    "scroll_sounds": { "type": "boolean" },
                    "scroll_haptics": { "type": "boolean" },
                    "sleep_on_voice": { "type": "boolean" },
                    "sleep_on_mic": { "type": "boolean" },
                    "sleep_on_screen_share": { "type": "boolean" },
                    "sleep_on_focus": { "type": "boolean" },
                    "sleep_on_media": { "type": "boolean" },
                    "output_device": { "type": "string" }
                }
            })),
            narrates: false,
            voice: false,
        },
        ToolSpec {
            name: "friday_keys_preview".to_owned(),
            description: Some("Render and preview a short mechanical typing sequence for the active or requested switch.".to_owned()),
            parameters: Some(json!({
                "type": "object",
                "properties": {
                    "switch": { "type": "string" },
                    "text": { "type": "string" }
                }
            })),
            narrates: false,
            voice: false,
        },
        ToolSpec {
            name: "friday_keys_stats".to_owned(),
            description: Some("Read or reset Friday Keys keystroke, click, and scroll statistics.".to_owned()),
            parameters: Some(json!({
                "type": "object",
                "properties": {
                    "reset": { "type": "boolean" }
                }
            })),
            narrates: false,
            voice: false,
        },
        ToolSpec {
            name: "friday_keys_packs".to_owned(),
            description: Some("List installed custom WAV sound packs or import a new pack folder.".to_owned()),
            parameters: Some(json!({
                "type": "object",
                "properties": {
                    "action": { "type": "string", "enum": ["list", "import"] },
                    "path": { "type": "string" },
                    "id": { "type": "string" }
                }
            })),
            narrates: false,
            voice: false,
        },
    ]
}
