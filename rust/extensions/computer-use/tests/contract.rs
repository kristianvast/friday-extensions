use std::path::Path;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, PoisonError};

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use computer_use::ComputerUsePlugin;
use friday_ext_common::manifest::{
    load_index_entry, load_manifest, verify_matches_manifest, verify_tools_match_index,
};
use friday_ext_common::test_host::install_test_host;
use friday_plugin_abi::Plugin;
use image::codecs::jpeg::JpegEncoder;
use image::{Rgb, RgbImage};
use serde_json::{Value, json};

type TestResult = Result<(), Box<dyn std::error::Error>>;

fn repo_root() -> Result<&'static Path, Box<dyn std::error::Error>> {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .ancestors()
        .nth(3)
        .ok_or_else(|| "missing workspace root".into())
}

fn tiny_jpeg_b64() -> Result<String, Box<dyn std::error::Error>> {
    let img = RgbImage::from_pixel(64, 48, Rgb([32, 160, 128]));
    let mut bytes = Vec::new();
    JpegEncoder::new_with_quality(&mut bytes, 80).encode_image(&img)?;
    Ok(BASE64.encode(bytes))
}

#[test]
fn describe_matches_manifest_and_index_tools() -> TestResult {
    let manifest = load_manifest(repo_root()?, "computer-use")?;
    let described = ComputerUsePlugin::new().describe(1);
    verify_matches_manifest(&described, &manifest)?;
    let index = load_index_entry(repo_root()?, "computer-use")?
        .ok_or("computer-use missing from index.json")?;
    verify_tools_match_index(&described, &index)?;
    let tool = described.tools.first().ok_or("missing computer-use tool")?;
    assert!(tool.narrates);
    assert!(!tool.voice);
    Ok(())
}

#[test]
fn empty_goal_and_missing_provider_refuse_cleanly() {
    let plugin = ComputerUsePlugin::new();
    let empty = plugin.call("computer_use_drive", json!({ "goal": "   " }), true);
    assert!(empty.get("error").is_some());

    let _host = install_test_host(|req| match req.get("op").and_then(Value::as_str) {
        Some("provider") => json!({ "available": false, "local": true, "openAI": false }),
        _ => json!({}),
    });
    let local = plugin.call("computer_use_drive", json!({ "goal": "Open notes" }), true);
    assert_eq!(
        local.get("error"),
        Some(&json!("Screen control is not available in local mode."))
    );
}

#[test]
fn driver_executes_zoom_act_and_finish_loop() -> TestResult {
    let jpeg = tiny_jpeg_b64()?;
    let turn_num = Arc::new(AtomicUsize::new(0));
    let turn_num_cb = Arc::clone(&turn_num);
    let actions: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
    let actions_cb = Arc::clone(&actions);

    let _host = install_test_host(move |req| match req.get("op").and_then(Value::as_str) {
        Some("provider") => json!({ "available": true, "local": false, "openAI": false }),
        Some("capture") => json!({ "jpeg": jpeg }),
        Some("settle" | "say" | "status" | "log" | "cancel") => json!({}),
        Some("act") => {
            let name = req.get("name").and_then(Value::as_str).unwrap_or("");
            actions_cb
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .push(name.to_owned());
            json!({ "ok": true })
        }
        Some("generate") => {
            let step = turn_num_cb.fetch_add(1, Ordering::SeqCst);
            match step {
                0 => json!({
                    "turn": {
                        "role": "model",
                        "parts": [
                            { "text": "Zooming in on the button." },
                            { "functionCall": { "name": "zoom", "args": { "x1": 100, "y1": 100, "x2": 500, "y2": 500 } } }
                        ]
                    }
                }),
                1 => json!({
                    "turn": {
                        "role": "model",
                        "parts": [
                            { "text": "Clicking the button." },
                            { "functionCall": { "name": "click", "args": { "x": 300, "y": 250, "intent": "Click Start" } } }
                        ]
                    }
                }),
                _ => json!({
                    "turn": {
                        "role": "model",
                        "parts": [
                            { "functionCall": { "name": "finish", "args": { "summary": "Clicked Start.", "reached": true } } }
                        ]
                    }
                }),
            }
        }
        _ => json!({ "error": "unexpected op" }),
    });

    let plugin = ComputerUsePlugin::new();
    let result = plugin.call("computer_use_drive", json!({ "goal": "Click Start" }), true);
    assert_eq!(result.get("ok"), Some(&json!(true)));
    assert_eq!(result.get("reached"), Some(&json!(true)));
    assert_eq!(result.get("actions"), Some(&json!(1)));
    assert_eq!(result.get("summary"), Some(&json!("Clicked Start.")));
    assert_eq!(
        *actions.lock().unwrap_or_else(PoisonError::into_inner),
        vec!["click"]
    );
    Ok(())
}
