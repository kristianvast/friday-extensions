use std::io::{Read, Write};
use std::net::TcpListener;
use std::path::Path;
use std::thread;

use friday_ext_common::manifest::{load_manifest, verify_matches_manifest};
use friday_ext_common::test_host::install_test_host;
use friday_plugin_abi::Plugin;
use serde_json::{Value, json};
use text_friday::TextFridayPlugin;

type TestResult = Result<(), Box<dyn std::error::Error>>;

fn repo_root() -> Result<&'static Path, Box<dyn std::error::Error>> {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .ancestors()
        .nth(3)
        .ok_or_else(|| "missing workspace root".into())
}

#[test]
fn describe_matches_manifest() -> TestResult {
    let manifest = load_manifest(repo_root()?, "text-friday")?;
    let described = TextFridayPlugin.describe(1);
    verify_matches_manifest(&described, &manifest)?;
    Ok(())
}

#[test]
fn connect_links_imessage_through_gateway() -> TestResult {
    let listener = TcpListener::bind("127.0.0.1:0")?;
    let port = listener.local_addr()?.port();
    let server = thread::spawn(move || -> Result<(), String> {
        let (mut stream, _) = listener.accept().map_err(|e| e.to_string())?;
        let mut buf = [0u8; 4096];
        let n = stream.read(&mut buf).map_err(|e| e.to_string())?;
        let req = String::from_utf8_lossy(buf.get(..n).unwrap_or(&[]));
        assert!(req.starts_with("POST /v1/imessage/link "));
        assert!(
            req.contains("authorization: Bearer test-token")
                || req.contains("Authorization: Bearer test-token")
        );
        let body = json!({ "code": "482193", "address": "friday@vastveit.dev" }).to_string();
        let response = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
            body.len(),
            body
        );
        stream
            .write_all(response.as_bytes())
            .map_err(|e| e.to_string())
    });

    let gateway = format!("http://127.0.0.1:{port}");
    let _host = install_test_host(move |req| match req.get("op").and_then(Value::as_str) {
        Some("account") => json!({ "gateway": gateway, "token": "test-token" }),
        _ => json!({ "error": "unexpected" }),
    });

    let reply = TextFridayPlugin.call("text_friday_connect", json!({}), false);
    server
        .join()
        .map_err(|_| "server panicked")?
        .map_err(|e| format!("server error: {e}"))?;
    assert_eq!(reply.get("code"), Some(&json!("482193")));
    assert_eq!(reply.get("address"), Some(&json!("friday@vastveit.dev")));
    assert_eq!(reply.get("memory"), Some(&json!(false)));
    Ok(())
}
