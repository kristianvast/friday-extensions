use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use friday_ext_common::manifest::{load_manifest, verify_matches_manifest};
use friday_plugin_abi::Plugin;
use serde_json::json;

use daypad::DaypadPlugin;
use daypad::calendar::{CivilDate, info_for};

static ENV_LOCK: Mutex<()> = Mutex::new(());

fn repo_root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("..")
        .join("..")
        .join("..")
}

fn seed_friday_home(tmp: &Path) {
    let notes_dir = tmp.join("memory").join("notes");
    assert!(fs::create_dir_all(&notes_dir).is_ok());

    let proactive = json!({
        "reminders": [
            {
                "id": "rem-1",
                "text": "Send the signed lease to Sara",
                "at": "2026-12-08T14:30:00Z",
                "repeat": "none",
                "prompt": false
            },
            {
                "id": "rem-2",
                "text": "Review daily priorities",
                "at": "2026-12-01T09:00:00Z",
                "repeat": "daily",
                "prompt": false
            }
        ],
        "history": [
            {
                "at": "2026-12-08T08:45:00Z",
                "kind": "morning",
                "text": "Ship Daypad extension and review PRs."
            }
        ]
    });
    assert!(
        fs::write(
            tmp.join("proactive.json"),
            serde_json::to_string(&proactive).unwrap_or_default()
        )
        .is_ok()
    );

    let saved_note = "---\nkind: saved\ntitle: Kyoto tea house\ncollection: Travel\nsource: https://example.com/kyoto\n---\nQuiet matcha garden near Philosopher's Path.\n";
    assert!(fs::write(notes_dir.join("kyoto.md"), saved_note).is_ok());
}

#[test]
fn manifest_matches_describe() {
    let manifest = match load_manifest(&repo_root(), "daypad") {
        Ok(m) => m,
        Err(err) => {
            assert_eq!(err, "", "failed to load daypad manifest");
            return;
        }
    };
    let plugin = DaypadPlugin::new();
    let described = plugin.describe(1);
    let result = verify_matches_manifest(&described, &manifest);
    assert!(result.is_ok(), "manifest mismatch: {result:?}");
}

#[test]
fn calendar_math_and_moon_phase() {
    let d = CivilDate::parse("2026-12-08");
    assert_eq!(
        d,
        Some(CivilDate {
            year: 2026,
            month: 12,
            day: 8
        })
    );
    if let Some(date) = d {
        let info = info_for(date);
        assert_eq!(info.weekday_name, "TUESDAY");
        assert_eq!(info.month_name, "DECEMBER");
        assert_eq!(info.day_of_year, 342);
        assert_eq!(info.days_in_year, 365);
        assert_eq!(info.week_of_year, 50);
        assert!((0.0..=1.0).contains(&info.moon_fraction));
        assert_ne!(info.month_rows.len(), 0);
    }
    assert!(CivilDate::parse("2026-02-30").is_none());
    assert!(CivilDate::parse("not-a-date").is_none());
}

fn set_test_env(tmp: &Path, cfg_path: &Path) {
    // SAFETY: serialized by ENV_LOCK across tests in this integration binary
    unsafe {
        std::env::set_var("FRIDAY_HOME", tmp);
    }
    // SAFETY: serialized by ENV_LOCK across tests in this integration binary
    unsafe {
        std::env::set_var("FRIDAY_DAYPAD_CONFIG", cfg_path);
    }
    // SAFETY: serialized by ENV_LOCK across tests in this integration binary
    unsafe {
        std::env::set_var("FRIDAY_DAYPAD_OFFLINE", "1");
    }
}

fn assert_invalid_inputs(plugin: &DaypadPlugin) {
    assert!(
        plugin
            .call("daypad_turn", json!({ "direction": "sideways" }), false)
            .get("error")
            .is_some()
    );
    assert!(
        plugin
            .call("daypad_turn", json!({ "date": "2026-99-99" }), false)
            .get("error")
            .is_some()
    );
    assert!(
        plugin
            .call("daypad_configure", json!({ "appearance": "neon" }), false)
            .get("error")
            .is_some()
    );
}

#[test]
fn end_to_end_tools_and_friday_integration() {
    let _guard = ENV_LOCK
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    let tmp = std::env::temp_dir().join(format!("friday-daypad-rust-test-{}", std::process::id()));
    drop(fs::remove_dir_all(&tmp));
    seed_friday_home(&tmp);

    let cfg_path = tmp.join("daypad.json");
    let preview_path = tmp.join("preview.svg");
    set_test_env(&tmp, &cfg_path);

    let plugin = DaypadPlugin::new();
    let loaded = plugin.load("lease-1");
    assert_eq!(
        loaded.get("loaded").and_then(serde_json::Value::as_bool),
        Some(true)
    );

    let jumped = plugin.call("daypad_turn", json!({ "date": "2026-12-08" }), false);
    assert_eq!(
        jumped.get("date").and_then(serde_json::Value::as_str),
        Some("2026-12-08")
    );

    let agenda = plugin.call(
        "daypad_agenda",
        json!({ "date": "2026-12-08", "note": "Ship Daypad!" }),
        false,
    );
    assert_eq!(
        agenda.get("note").and_then(serde_json::Value::as_str),
        Some("Ship Daypad!")
    );
    assert_eq!(
        agenda
            .get("morning_brief")
            .and_then(serde_json::Value::as_str),
        Some("Ship Daypad extension and review PRs.")
    );
    assert_eq!(
        agenda
            .get("reminders")
            .and_then(serde_json::Value::as_array)
            .map(Vec::len),
        Some(2)
    );
    assert_eq!(
        agenda
            .get("saved_item")
            .and_then(|s| s.get("title"))
            .and_then(serde_json::Value::as_str),
        Some("Kyoto tea house")
    );

    let configured = plugin.call(
        "daypad_configure",
        json!({
            "appearance": "dark",
            "size": "small",
            "always_on_top": true,
            "auto_turn_midnight": true,
            "sound": false,
            "language": "nb"
        }),
        false,
    );
    assert_eq!(
        configured
            .get("config")
            .and_then(|c| c.get("appearance"))
            .and_then(serde_json::Value::as_str),
        Some("dark")
    );

    let torn = plugin.call("daypad_turn", json!({ "direction": "tear" }), false);
    assert_eq!(
        torn.get("torn").and_then(serde_json::Value::as_bool),
        Some(true)
    );
    assert_eq!(
        torn.get("date").and_then(serde_json::Value::as_str),
        Some("2026-12-09")
    );

    let shown = plugin.call(
        "daypad_show",
        json!({ "render_preview_path": preview_path.to_string_lossy(), "dark": true }),
        false,
    );
    assert!(shown.get("preview_path").is_some());
    let svg = fs::read_to_string(&preview_path).unwrap_or_default();
    assert!(svg.contains("<svg") && svg.contains("DECEMBER"));

    assert_invalid_inputs(&plugin);
    drop(plugin.unload());
    drop(fs::remove_dir_all(&tmp));
}
