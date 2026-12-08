use std::path::Path;

use friday_ext_common::manifest::{load_manifest, verify_matches_manifest};
use friday_plugin_abi::Plugin;
use pokey::PokeyPlugin;
use pokey::config::{PointerStyle, PokeyConfig, SoundPreset};
use pokey::physics::{TapLevel, TapPhysics};
use pokey::sound::synthesize_wav;
use serde_json::json;

type TestResult = Result<(), Box<dyn std::error::Error>>;

fn repo_root() -> Result<&'static Path, Box<dyn std::error::Error>> {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .ancestors()
        .nth(3)
        .ok_or_else(|| "missing workspace root".into())
}

#[test]
fn describe_matches_manifest() -> TestResult {
    let manifest = load_manifest(repo_root()?, "pokey")?;
    let described = PokeyPlugin::new().describe(1);
    verify_matches_manifest(&described, &manifest)?;
    assert_eq!(described.tools.len(), 0);
    assert_eq!(described.instructions, None);
    assert_eq!(described.uses, Vec::<String>::new());
    Ok(())
}

#[test]
fn rapid_click_streak_escalates_and_resets_after_gap() {
    let mut physics = TapPhysics::default();
    let mood = 0.45;
    let first = physics.trigger_click(1.0, mood, None);
    let second = physics.trigger_click(1.1, mood, None);
    let third = physics.trigger_click(1.2, mood, None);
    let fourth = physics.trigger_click(1.3, mood, None);
    let fifth = physics.trigger_click(1.4, mood, None);
    assert_eq!(first, TapLevel::Gentle);
    assert_eq!(second, TapLevel::Medium);
    assert_eq!(third, TapLevel::Strong);
    assert_eq!(fourth, TapLevel::Jab);
    assert_eq!(fifth, TapLevel::Mega);
    assert_eq!(physics.streak(), 5);

    let after_gap = physics.trigger_click(2.0, mood, None);
    assert_eq!(after_gap, TapLevel::Gentle);
    assert_eq!(physics.streak(), 1);
}

#[test]
fn mood_slider_scales_effective_tap_level() {
    let mut shy = TapPhysics::default();
    assert_eq!(shy.trigger_click(1.0, 0.1, None), TapLevel::Gentle);
    assert_eq!(shy.trigger_click(1.1, 0.1, None), TapLevel::Gentle);

    let mut loud = TapPhysics::default();
    assert_eq!(loud.trigger_click(1.0, 0.95, None), TapLevel::Strong);
    assert_eq!(loud.trigger_click(1.1, 0.95, None), TapLevel::Jab);
}

#[test]
fn wav_synthesis_produces_valid_non_silent_riff_for_each_sound() {
    for preset in [
        SoundPreset::Knock,
        SoundPreset::Tap,
        SoundPreset::Pop,
        SoundPreset::Slap,
        SoundPreset::Boop,
    ] {
        let wav = synthesize_wav(preset, TapLevel::Strong, 0.8);
        assert!(wav.len() > 2000, "wav too short for {preset:?}");
        assert_eq!(wav.get(0..4), Some(b"RIFF".as_slice()));
        assert_eq!(wav.get(8..12), Some(b"WAVE".as_slice()));
        let pcm = wav.get(44..).unwrap_or(&[]);
        assert!(pcm.iter().any(|&b| b != 0), "wav PCM silent for {preset:?}");
    }
    assert_eq!(
        synthesize_wav(SoundPreset::None, TapLevel::Strong, 0.8),
        Vec::<u8>::new()
    );
    assert_eq!(
        synthesize_wav(SoundPreset::Knock, TapLevel::Strong, 0.0),
        Vec::<u8>::new()
    );
}

#[test]
fn config_presets_and_validation_work() {
    assert_eq!(PointerStyle::parse("cat_paw"), Some(PointerStyle::Paw));
    assert_eq!(
        PointerStyle::parse("middle-child"),
        Some(PointerStyle::Middle)
    );
    assert_eq!(PointerStyle::parse("friday"), Some(PointerStyle::Friday));
    assert_eq!(PointerStyle::parse("laser"), None);
    assert_eq!(PokeyConfig::parse_color("mint"), Some("#34D399".to_owned()));
    assert_eq!(
        PokeyConfig::parse_color("#abc123"),
        Some("#ABC123".to_owned())
    );
    assert_eq!(PokeyConfig::parse_color("zzz"), None);
    assert!(PokeyConfig::valid_hotkey("ctrl+option+p"));
    assert!(!PokeyConfig::valid_hotkey("ctrl+nonexistent"));
}

#[test]
fn plugin_event_lifecycle_and_error_handling() {
    let config_path =
        std::env::temp_dir().join(format!("friday-pokey-contract-{}.json", std::process::id()));
    let plugin = PokeyPlugin::with_config_path(config_path.clone());

    let loaded = plugin.load("test-lease");
    assert_eq!(loaded.get("ok"), Some(&json!(true)));
    assert_eq!(loaded.get("enabled"), Some(&json!(false)));

    let status = plugin.event("pokey_status", json!({}));
    assert_eq!(status.get("enabled"), Some(&json!(false)));

    let on = plugin.event(
        "pokey_toggle",
        json!({ "enabled": true, "presentation_mode": true }),
    );
    assert_eq!(on.get("enabled"), Some(&json!(true)));
    assert_eq!(on.get("presentation_mode"), Some(&json!(true)));

    let bad_style = plugin.event("pokey_configure", json!({ "style": "invalid" }));
    assert!(bad_style.get("error").is_some());

    let configured = plugin.event(
        "pokey_configure",
        json!({ "style": "paw", "color": "pink", "size": "large", "mood": "playful", "sound": "pop", "muted": true }),
    );
    let cfg = configured.get("config").and_then(|v| v.as_object());
    assert_eq!(cfg.and_then(|m| m.get("style")), Some(&json!("paw")));
    assert_eq!(cfg.and_then(|m| m.get("color")), Some(&json!("#F9A8D4")));
    assert_eq!(cfg.and_then(|m| m.get("sound")), Some(&json!("pop")));
    assert!(config_path.is_file());

    let reloaded = PokeyPlugin::with_config_path(config_path.clone());
    let reloaded_status = reloaded.event("pokey_status", json!({}));
    assert_eq!(
        reloaded_status.get("config").and_then(|v| v.get("style")),
        Some(&json!("paw"))
    );

    let burst = plugin.event("pokey_poke", json!({ "count": 4, "x": 320, "y": 240 }));
    assert_eq!(burst.get("ok"), Some(&json!(true)));
    assert_eq!(burst.get("count"), Some(&json!(4)));

    let bad_intensity = plugin.event("pokey_poke", json!({ "intensity": "nuclear" }));
    assert!(bad_intensity.get("error").is_some());

    let ignored = plugin.event("voice_state", json!({ "active": true }));
    assert_eq!(ignored, json!({}));

    let _unloaded = plugin.unload();
    let after = plugin.event("pokey_status", json!({}));
    assert_eq!(after.get("enabled"), Some(&json!(false)));
    assert_eq!(after.get("presentation_mode"), Some(&json!(false)));

    let _removed = std::fs::remove_file(&config_path);
}
