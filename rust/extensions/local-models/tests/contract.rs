use std::io::{Read, Write};
use std::net::TcpListener;
use std::path::Path;
use std::sync::{Arc, Condvar, Mutex, PoisonError};
use std::thread;
use std::time::Duration;

use friday_ext_common::manifest::{
    load_index_entry, load_manifest, verify_matches_manifest, verify_tools_match_index,
};
use friday_ext_common::test_host::install_test_host;
use friday_plugin_abi::Plugin;
use local_models::LocalModelsPlugin;
use serde_json::{Value, json};
use tempfile::TempDir;

type TestResult = Result<(), Box<dyn std::error::Error>>;

fn repo_root() -> Result<&'static Path, Box<dyn std::error::Error>> {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .ancestors()
        .nth(3)
        .ok_or_else(|| "missing workspace root".into())
}

#[test]
fn describe_matches_manifest_and_index() -> TestResult {
    let manifest = load_manifest(repo_root()?, "local-models")?;
    let described = LocalModelsPlugin::new().describe(1);
    verify_matches_manifest(&described, &manifest)?;
    let index = load_index_entry(repo_root()?, "local-models")?
        .ok_or("local-models missing from index.json")?;
    verify_tools_match_index(&described, &index)?;
    assert_eq!(described.tools.len(), 0);
    Ok(())
}

#[test]
fn load_warms_endpoint_registers_lease_and_unload_clears_it() -> TestResult {
    let listener = TcpListener::bind("127.0.0.1:0")?;
    let port = listener.local_addr()?.port();
    let server = thread::spawn(move || -> Result<(), String> {
        for expected_path in ["/v1/models", "/v1/chat/completions"] {
            let (mut stream, _) = listener.accept().map_err(|e| e.to_string())?;
            let mut buf = [0u8; 4096];
            let n = stream.read(&mut buf).map_err(|e| e.to_string())?;
            let req = String::from_utf8_lossy(buf.get(..n).unwrap_or(&[]));
            assert!(
                req.contains(expected_path),
                "expected {expected_path} in {req}"
            );
            let body = if expected_path == "/v1/models" {
                json!({ "data": [{ "id": "mock-qwen" }] }).to_string()
            } else {
                json!({ "choices": [{ "message": { "content": "Hi" } }] }).to_string()
            };
            let response = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                body.len(),
                body
            );
            stream
                .write_all(response.as_bytes())
                .map_err(|e| e.to_string())?;
        }
        Ok(())
    });

    let registered = Arc::new((Mutex::new(Vec::<Value>::new()), Condvar::new()));
    let reg_cb = Arc::clone(&registered);
    let _host = install_test_host(move |req| {
        if req.get("op").and_then(Value::as_str) == Some("model") {
            let mut list = reg_cb.0.lock().unwrap_or_else(PoisonError::into_inner);
            list.push(req.clone());
            reg_cb.1.notify_all();
        }
        json!({})
    });

    let tmp = TempDir::new()?;
    let text_url = format!("http://127.0.0.1:{port}/v1");
    set_env("FRIDAY_LOCAL_RUNTIME", &tmp.path().to_string_lossy());
    set_env("FRIDAY_LOCAL_TEXT_URL", &text_url);
    set_env("FRIDAY_LOCAL_TEXT_MODEL", "mock-qwen");

    let plugin = LocalModelsPlugin::new();
    let note = plugin.load("lease-abc");
    assert!(note.get("note").is_some());

    let guard = registered.0.lock().unwrap_or_else(PoisonError::into_inner);
    let (guard, timeout) = registered
        .1
        .wait_timeout_while(guard, Duration::from_secs(10), |items| items.is_empty())
        .unwrap_or_else(PoisonError::into_inner);
    assert!(!timeout.timed_out(), "timed out waiting for op: model");
    let first = guard.first().ok_or("missing model registration")?;
    assert_eq!(first.get("lease"), Some(&json!("lease-abc")));
    assert_eq!(first.get("url"), Some(&json!(text_url)));
    assert_eq!(first.get("model"), Some(&json!("mock-qwen")));
    drop(guard);

    server
        .join()
        .map_err(|_| "server panicked")?
        .map_err(|e| format!("server error: {e}"))?;
    let _ = plugin.unload();

    let calls = registered.0.lock().unwrap_or_else(PoisonError::into_inner);
    assert!(calls.len() >= 2);
    assert_eq!(
        calls.get(1),
        Some(&json!({ "op": "model", "lease": "lease-abc" }))
    );

    remove_env("FRIDAY_LOCAL_RUNTIME");
    remove_env("FRIDAY_LOCAL_TEXT_URL");
    remove_env("FRIDAY_LOCAL_TEXT_MODEL");
    Ok(())
}

fn set_env(key: &str, value: &str) {
    // SAFETY: [Category 2 — Data Race] Caller holds `TEST_LOCK` via `install_test_host`.
    unsafe { std::env::set_var(key, value) };
}

fn remove_env(key: &str) {
    // SAFETY: [Category 2 — Data Race] Caller holds `TEST_LOCK` via `install_test_host`.
    unsafe { std::env::remove_var(key) };
}
