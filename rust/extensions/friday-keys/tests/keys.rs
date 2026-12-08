use std::f32::consts::TAU;
use std::fs;
use std::path::Path;
use std::sync::Mutex;

use friday_ext_common::manifest::{load_manifest, verify_matches_manifest};
use friday_ext_keys::KeysPlugin;
use friday_ext_keys::dsp::{
    SAMPLE_RATE_F32, StereoRenderParams, render_stereo_clip, spectral_centroid_hz, synthesize_bank,
};
use friday_ext_keys::packs::{PackError, parse_wav_mono_48k};
use friday_ext_keys::profiles::{BUILT_IN, KeyZone, resolve_builtin, spatial_pan_key};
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
fn all_seven_switches_synthesize_distinct_audio() -> TestResult {
    assert_eq!(BUILT_IN.len(), 7);
    let mut alpha_centroids = std::collections::BTreeMap::new();
    let mut space_centroids = std::collections::BTreeMap::new();

    for spec in &BUILT_IN {
        let bank = synthesize_bank(spec);
        let alpha = bank
            .clip_for(KeyZone::Alpha, true, 1)
            .ok_or("missing alpha clip")?;
        let space = bank
            .clip_for(KeyZone::Space, true, 1)
            .ok_or("missing space clip")?;
        let alpha_peak = alpha.iter().fold(0.0_f32, |acc, &v| acc.max(v.abs()));
        let space_peak = space.iter().fold(0.0_f32, |acc, &v| acc.max(v.abs()));
        assert!(alpha_peak > 0.1, "{} alpha clip is silent", spec.slug);
        assert!(space_peak > 0.1, "{} space clip is silent", spec.slug);
        alpha_centroids.insert(spec.slug, spectral_centroid_hz(alpha, SAMPLE_RATE_F32));
        space_centroids.insert(spec.slug, spectral_centroid_hz(space, SAMPLE_RATE_F32));
    }

    let jb = *alpha_centroids.get("japanese-black").ok_or("missing jb")?;
    let sr = *alpha_centroids.get("super-red").ok_or("missing sr")?;
    let my = *alpha_centroids.get("milky-yellow").ok_or("missing my")?;
    assert!(jb > sr, "expected japanese-black ({jb}) > super-red ({sr})");
    assert!(
        jb > my,
        "expected japanese-black ({jb}) > milky-yellow ({my})"
    );

    for slug in ["cardboard", "super-red"] {
        let alpha_c = *alpha_centroids.get(slug).ok_or("missing alpha centroid")?;
        let space_c = *space_centroids.get(slug).ok_or("missing space centroid")?;
        assert!(
            space_c < alpha_c,
            "expected {slug} space ({space_c}) deeper than alpha ({alpha_c})"
        );
    }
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
        "keys_packs",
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

    let cfg = plugin.call("keys_configure", json!({ "switch": "my-custom" }), false);
    assert_eq!(cfg.get("ok"), Some(&json!(true)));
    assert_eq!(cfg.get("active_switch"), Some(&json!("my-custom")));

    let preview = plugin.call("keys_preview", json!({ "text": "ab" }), false);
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

    let spec = resolve_builtin("japanese-black").ok_or("missing default switch")?;
    let bank = synthesize_bank(spec);
    let mono = bank
        .clip_for(KeyZone::Alpha, true, 1)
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
        "keys_configure",
        json!({ "switch": "nonexistent-switch" }),
        false,
    );
    assert!(bad.get("error").is_some());

    let configured = plugin.call(
        "keys_configure",
        json!({ "switch": "oreo", "volume": 0.6, "spatial_audio": false }),
        false,
    );
    assert_eq!(configured.get("ok"), Some(&json!(true)));
    let _ = plugin.call("keys_preview", json!({ "text": "abc" }), false);
    assert_eq!(plugin.unload(), json!({}));

    let reloaded = KeysPlugin::new();
    assert_eq!(reloaded.load("lease-2"), json!({ "ok": true }));
    let status = reloaded.call("keys_status", json!({}), false);
    assert_eq!(status.pointer("/settings/switch"), Some(&json!("oreo")));
    assert_eq!(status.pointer("/settings/volume"), Some(&json!(0.6)));
    assert_eq!(
        status.pointer("/settings/spatial_audio"),
        Some(&json!(false))
    );
    assert_eq!(status.pointer("/stats/total_keystrokes"), Some(&json!(3)));

    let reset = reloaded.call("keys_stats", json!({ "reset": true }), false);
    assert_eq!(reset.get("total_keystrokes"), Some(&json!(0)));
    assert_eq!(reset.get("today_keystrokes"), Some(&json!(0)));
    Ok(())
}
