use std::f32::consts::TAU;
use std::fs;
use std::path::Path;
use std::sync::Mutex;

use friday_ext_common::manifest::{load_manifest, verify_matches_manifest};
use friday_ext_keys::KeysPlugin;
use friday_ext_keys::dsp::{
    SAMPLE_RATE_F32, StereoRenderParams, load_embedded_bank, render_stereo_clip,
    spectral_centroid_hz,
};
use friday_ext_keys::packs::{PackError, parse_wav_mono_48k};
use friday_ext_keys::profiles::{
    BUILT_IN, DEFAULT_SLUG, KeyZone, resolve_switch, spatial_pan_key,
};
use friday_plugin_abi::Plugin;
use serde_json::{Value, json};
use tempfile::TempDir;

type TestResult = Result<(), Box<dyn std::error::Error>>;

static ENV_LOCK: Mutex<()> = Mutex::new(());

fn repo_root() -> Result<&'static Path, Box<dyn std::error::Error>> {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .ancestors()
        .nth(3)
        .ok_or_else(|| "missing workspace root".into())
}

fn peak_abs(samples: &[f32]) -> f32 {
    samples.iter().fold(0.0_f32, |acc, &v| acc.max(v.abs()))
}

fn make_pcm16_wav(sample_rate: u32, channels: u16, freq_hz: f32, frames: usize) -> Vec<u8> {
    let mut pcm = Vec::with_capacity(frames * usize::from(channels) * 2);
    for i in 0..frames {
        #[expect(clippy::cast_precision_loss, reason = "test fixture frame index")]
        let t = i as f32 / sample_rate as f32;
        #[expect(
            clippy::cast_possible_truncation,
            reason = "clamped sine amplitude fits in i16"
        )]
        let sample = ((TAU * freq_hz * t).sin() * 0.5 * 32_767.0) as i16;
        for _ in 0..channels {
            pcm.extend_from_slice(&sample.to_le_bytes());
        }
    }
    let data_len = u32::try_from(pcm.len()).unwrap_or(0);
    let riff_size = 36_u32.saturating_add(data_len);
    let block_align = channels.saturating_mul(2);
    let byte_rate = sample_rate.saturating_mul(u32::from(block_align));

    let mut wav = Vec::with_capacity(44 + pcm.len());
    wav.extend_from_slice(b"RIFF");
    wav.extend_from_slice(&riff_size.to_le_bytes());
    wav.extend_from_slice(b"WAVE");
    wav.extend_from_slice(b"fmt ");
    wav.extend_from_slice(&16_u32.to_le_bytes());
    wav.extend_from_slice(&1_u16.to_le_bytes());
    wav.extend_from_slice(&channels.to_le_bytes());
    wav.extend_from_slice(&sample_rate.to_le_bytes());
    wav.extend_from_slice(&byte_rate.to_le_bytes());
    wav.extend_from_slice(&block_align.to_le_bytes());
    wav.extend_from_slice(&16_u16.to_le_bytes());
    wav.extend_from_slice(b"data");
    wav.extend_from_slice(&data_len.to_le_bytes());
    wav.extend_from_slice(&pcm);
    wav
}

#[test]
fn describe_matches_manifest() -> TestResult {
    let manifest = load_manifest(repo_root()?, "friday-keys")?;
    let plugin = KeysPlugin::with_home(TempDir::new()?.path().to_path_buf());
    let described = plugin.describe(1);
    verify_matches_manifest(&described, &manifest)?;
    Ok(())
}

#[test]
fn all_seven_embedded_klk1_packs_decode_distinct_audio() -> TestResult {
    assert_eq!(BUILT_IN.len(), 7);
    assert_eq!(DEFAULT_SLUG, "eg-oreo");
    let mut alpha_centroids = std::collections::BTreeMap::new();

    for profile in &BUILT_IN {
        let bank = load_embedded_bank(profile)?;
        assert_eq!(bank.switch_id, profile.slug);
        assert!(!bank.custom);

        for zone in KeyZone::ALL {
            let down = bank
                .clip_for(zone, true, 0)
                .ok_or("missing zone down clip")?;
            let up = bank
                .clip_for(zone, false, 0)
                .ok_or("missing zone up clip")?;
            assert!(
                down.len() >= 1_000,
                "{} {} down clip too short: {}",
                profile.slug,
                zone.as_str(),
                down.len()
            );
            assert!(
                up.len() >= 1_000,
                "{} {} up clip too short: {}",
                profile.slug,
                zone.as_str(),
                up.len()
            );
            assert!(
                peak_abs(down) > 0.005,
                "{} {} down clip is silent",
                profile.slug,
                zone.as_str()
            );
            assert!(
                peak_abs(up) > 0.005,
                "{} {} up clip is silent",
                profile.slug,
                zone.as_str()
            );
        }

        let mouse_down = bank.mouse_down_clip().ok_or("missing mouse down clip")?;
        let mouse_up = bank.mouse_up_clip().ok_or("missing mouse up clip")?;
        let scroll = bank.scroll_tick_clip().ok_or("missing scroll tick clip")?;
        assert!(peak_abs(mouse_down) > 0.1, "mouse down clip silent");
        assert!(peak_abs(mouse_up) > 0.1, "mouse up clip silent");
        assert!(peak_abs(scroll) > 0.1, "scroll tick clip silent");

        let alpha = bank
            .clip_for(KeyZone::Alpha, true, 0)
            .ok_or("missing alpha clip")?;
        alpha_centroids.insert(profile.slug, spectral_centroid_hz(alpha, SAMPLE_RATE_F32));
    }

    let blue = *alpha_centroids
        .get("cherrymx-blue-pbt")
        .ok_or("missing cherrymx-blue-pbt")?;
    let topre = *alpha_centroids
        .get("topre-purple-hybrid-pbt")
        .ok_or("missing topre-purple-hybrid-pbt")?;
    assert!(
        blue > topre,
        "expected cherrymx-blue-pbt ({blue}) brighter than topre-purple-hybrid-pbt ({topre})"
    );
    Ok(())
}

#[test]
fn custom_wav_pack_import_switch_preview_and_malformed_rejection() -> TestResult {
    assert!(matches!(
        parse_wav_mono_48k(b"not a wav"),
        Err(PackError::InvalidWav(_))
    ));
    assert!(matches!(
        parse_wav_mono_48k(b"RIFF\x24\x00\x00\x00WAVEfmt "),
        Err(PackError::InvalidWav(_))
    ));

    let home = TempDir::new()?;
    let src_pack = TempDir::new()?;
    let down_wav = make_pcm16_wav(44_100, 2, 1_200.0, 800);
    let up_wav = make_pcm16_wav(48_000, 1, 2_400.0, 600);
    fs::write(src_pack.path().join("down.wav"), &down_wav)?;
    fs::write(src_pack.path().join("up.wav"), &up_wav)?;

    let plugin = KeysPlugin::with_home(home.path().to_path_buf());
    let imported = plugin.call(
        "friday_keys_packs",
        json!({
            "action": "import",
            "path": src_pack.path().to_string_lossy(),
            "id": "my-custom"
        }),
        false,
    );
    assert_eq!(imported.get("ok"), Some(&json!(true)));
    assert_eq!(
        imported.pointer("/pack/slug").and_then(Value::as_str),
        Some("my-custom")
    );

    let cfg = plugin.call("friday_keys_configure", json!({ "switch": "my-custom" }), false);
    assert_eq!(cfg.get("ok"), Some(&json!(true)));
    assert_eq!(cfg.get("active_switch"), Some(&json!("my-custom")));

    let preview = plugin.call("friday_keys_preview", json!({ "text": "ab" }), false);
    assert_eq!(preview.get("ok"), Some(&json!(true)));
    assert_eq!(preview.get("switch"), Some(&json!("my-custom")));
    assert_eq!(preview.get("custom"), Some(&json!(true)));
    assert!(preview.get("frames").and_then(Value::as_u64).unwrap_or(0) > 0);
    assert!(preview.get("peak").and_then(Value::as_f64).unwrap_or(0.0) > 0.05);
    Ok(())
}

#[test]
fn spatial_pan_maps_left_center_right_and_balances_stereo() -> TestResult {
    let left_pan = spatial_pan_key("q");
    let center_pan = spatial_pan_key("space");
    let right_pan = spatial_pan_key("p");
    assert!(left_pan < -0.3, "left pan={left_pan}");
    assert!(center_pan.abs() < 0.05, "center pan={center_pan}");
    assert!(right_pan > 0.3, "right pan={right_pan}");

    let profile = resolve_switch("eg-oreo").ok_or("missing default switch")?;
    let bank = load_embedded_bank(profile)?;
    let mono = bank
        .clip_for(KeyZone::Alpha, true, 0)
        .ok_or("missing clip")?;

    let left_stereo = render_stereo_clip(
        mono,
        StereoRenderParams {
            pan: left_pan,
            volume: 0.8,
            pitch_variation: 0.0,
            seed: 42,
        },
    );
    let right_stereo = render_stereo_clip(
        mono,
        StereoRenderParams {
            pan: right_pan,
            volume: 0.8,
            pitch_variation: 0.0,
            seed: 42,
        },
    );

    let left_l: f32 = left_stereo.iter().map(|f| f[0].abs()).sum();
    let left_r: f32 = left_stereo.iter().map(|f| f[1].abs()).sum();
    let right_l: f32 = right_stereo.iter().map(|f| f[0].abs()).sum();
    let right_r: f32 = right_stereo.iter().map(|f| f[1].abs()).sum();
    assert!(
        left_l > left_r,
        "left pan should favor L ({left_l} vs {left_r})"
    );
    assert!(
        right_r > right_l,
        "right pan should favor R ({right_r} vs {right_l})"
    );
    Ok(())
}

#[test]
fn legacy_slugs_resolve_and_migrate_persisted_settings() -> TestResult {
    let legacy_map = [
        ("japanese-black", "cherrymx-black-pbt"),
        ("crystal-purple", "eg-crystal-purple"),
        ("oreo", "eg-oreo"),
        ("super-red", "cherrymx-red-abs"),
        ("cardboard", "cherrymx-brown-pbt"),
        ("milky-yellow", "topre-purple-hybrid-pbt"),
        ("cream", "topre-purple-hybrid-pbt"),
    ];
    for (legacy, canonical) in legacy_map {
        let resolved = resolve_switch(legacy).ok_or("missing legacy switch")?;
        assert_eq!(resolved.slug, canonical, "legacy '{legacy}' mismatch");
    }

    let home = TempDir::new()?;
    fs::write(
        home.path().join("settings.json"),
        serde_json::to_string_pretty(&json!({ "switch": "japanese-black", "volume": 0.5 }))?,
    )?;
    let plugin = KeysPlugin::with_home(home.path().to_path_buf());
    assert_eq!(plugin.load("lease-legacy"), json!({ "ok": true }));
    let status = plugin.call("friday_keys_status", json!({}), false);
    assert_eq!(
        status.pointer("/settings/switch"),
        Some(&json!("cherrymx-black-pbt"))
    );
    Ok(())
}

struct KeysHomeGuard {
    prev: Option<std::ffi::OsString>,
}

impl KeysHomeGuard {
    fn set(path: &Path) -> Self {
        let prev = std::env::var_os("FRIDAY_KEYS_HOME");
        // SAFETY: Caller holds `ENV_LOCK` for the lifetime of this guard.
        unsafe { std::env::set_var("FRIDAY_KEYS_HOME", path) };
        Self { prev }
    }
}

impl Drop for KeysHomeGuard {
    fn drop(&mut self) {
        match self.prev.take() {
            // SAFETY: Caller holds `ENV_LOCK` until after this guard drops.
            Some(val) => unsafe { std::env::set_var("FRIDAY_KEYS_HOME", val) },
            // SAFETY: Caller holds `ENV_LOCK` until after this guard drops.
            None => unsafe { std::env::remove_var("FRIDAY_KEYS_HOME") },
        }
    }
}

#[test]
fn lifecycle_voice_sleep_persistence_unknown_switch_and_stats_reset() -> TestResult {
    let _guard = match ENV_LOCK.lock() {
        Ok(g) => g,
        Err(poisoned) => poisoned.into_inner(),
    };
    let home = TempDir::new()?;
    let _env = KeysHomeGuard::set(home.path());

    let plugin = KeysPlugin::new();
    assert_eq!(plugin.load("lease-1"), json!({ "ok": true }));

    let sleeping = plugin.event("voice_state", json!({ "active": true }));
    assert_eq!(sleeping.get("sleeping"), Some(&json!(true)));
    assert_eq!(
        sleeping.get("sleep_reason"),
        Some(&json!("Friday voice active"))
    );

    let awake = plugin.event("voice_state", json!({ "active": false }));
    assert_eq!(awake.get("sleeping"), Some(&json!(false)));
    assert_eq!(awake.get("sleep_reason"), Some(&Value::Null));

    let bad = plugin.call(
        "friday_keys_configure",
        json!({ "switch": "nonexistent-switch" }),
        false,
    );
    assert!(bad.get("error").is_some());

    let configured = plugin.call(
        "friday_keys_configure",
        json!({ "switch": "oreo", "volume": 0.6, "spatial_audio": false }),
        false,
    );
    assert_eq!(configured.get("ok"), Some(&json!(true)));
    assert_eq!(configured.get("active_switch"), Some(&json!("eg-oreo")));
    let _ = plugin.call("friday_keys_preview", json!({ "text": "abc" }), false);
    assert_eq!(plugin.unload(), json!({}));

    let reloaded = KeysPlugin::new();
    assert_eq!(reloaded.load("lease-2"), json!({ "ok": true }));
    let status = reloaded.call("friday_keys_status", json!({}), false);
    assert_eq!(status.pointer("/settings/switch"), Some(&json!("eg-oreo")));
    assert_eq!(status.pointer("/settings/volume"), Some(&json!(0.6)));
    assert_eq!(
        status.pointer("/settings/spatial_audio"),
        Some(&json!(false))
    );
    assert_eq!(status.pointer("/stats/total_keystrokes"), Some(&json!(3)));

    let reset = reloaded.call("friday_keys_stats", json!({ "reset": true }), false);
    assert_eq!(reset.get("total_keystrokes"), Some(&json!(0)));
    assert_eq!(reset.get("today_keystrokes"), Some(&json!(0)));
    Ok(())
}
