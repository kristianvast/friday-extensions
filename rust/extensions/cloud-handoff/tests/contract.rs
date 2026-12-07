use std::fs;
use std::io::{Read, Write};
use std::net::TcpListener;
use std::path::Path;
use std::thread;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use cloud_handoff::CloudHandoffPlugin;
use flate2::Compression;
use flate2::write::GzEncoder;
use friday_ext_common::manifest::{load_manifest, verify_matches_manifest};
use friday_ext_common::test_host::install_test_host;
use friday_plugin_abi::Plugin;
use serde_json::{Value, json};
use tempfile::TempDir;

type TestResult = Result<(), Box<dyn std::error::Error>>;

fn repo_root() -> Result<&'static Path, Box<dyn std::error::Error>> {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .ancestors()
        .nth(3)
        .ok_or_else(|| "missing workspace root".into())
}

fn build_returned_archive_b64() -> Result<String, Box<dyn std::error::Error>> {
    let mut returned = tar::Builder::new(GzEncoder::new(Vec::new(), Compression::default()));
    let payload = b"from-cloud";
    let mut header = tar::Header::new_gnu();
    header.set_size(u64::try_from(payload.len())?);
    header.set_mode(0o644);
    header.set_cksum();
    returned.append_data(&mut header, "b.txt", &payload[..])?;
    let bytes = returned.into_inner()?.finish()?;
    Ok(BASE64.encode(bytes))
}

fn read_http_json(stream: &mut std::net::TcpStream) -> Result<Value, String> {
    let mut req_buf = Vec::new();
    let mut chunk = [0u8; 4096];
    let mut content_len = 0usize;
    let mut header_end = None;
    loop {
        let n = stream.read(&mut chunk).map_err(|e| e.to_string())?;
        if n == 0 {
            break;
        }
        req_buf.extend_from_slice(chunk.get(..n).unwrap_or(&[]));
        if header_end.is_none()
            && let Some(pos) = req_buf.windows(4).position(|w| w == b"\r\n\r\n")
        {
            let headers = String::from_utf8_lossy(req_buf.get(..pos).unwrap_or(&[]));
            for line in headers.lines() {
                if let Some((k, v)) = line.split_once(':')
                    && k.eq_ignore_ascii_case("content-length")
                {
                    content_len = v.trim().parse().unwrap_or(0);
                }
            }
            header_end = Some(pos + 4);
        }
        if let Some(start) = header_end
            && req_buf.len() >= start + content_len
        {
            break;
        }
    }
    let body_start = header_end.ok_or("missing HTTP headers")?;
    let slice = req_buf
        .get(body_start..body_start + content_len)
        .ok_or("short HTTP body")?;
    serde_json::from_slice(slice).map_err(|e| e.to_string())
}

#[test]
fn describe_matches_manifest() -> TestResult {
    let manifest = load_manifest(repo_root()?, "cloud-handoff")?;
    let described = CloudHandoffPlugin.describe(1);
    verify_matches_manifest(&described, &manifest)?;
    Ok(())
}

#[test]
fn start_and_turn_upload_folder_and_extract_returned_changes() -> TestResult {
    let listener = TcpListener::bind("127.0.0.1:0")?;
    let port = listener.local_addr()?.port();
    let changed_b64 = build_returned_archive_b64()?;

    let server = thread::spawn(move || -> Result<(), String> {
        let (mut stream, _) = listener.accept().map_err(|e| e.to_string())?;
        let req_json = read_http_json(&mut stream)?;
        assert_eq!(req_json.get("action"), Some(&json!("start")));
        assert_eq!(req_json.get("goal"), Some(&json!("add b.txt")));
        assert_eq!(req_json.get("agent"), Some(&json!("omo")));
        assert!(
            req_json
                .get("folderTarGz")
                .and_then(Value::as_str)
                .is_some_and(|s| !s.is_empty())
        );
        let reply = json!({
            "sessionId": "selftest-session",
            "changedTarGz": changed_b64,
            "turn": { "status": "completed", "reply": "Added b.txt" }
        })
        .to_string();
        let response = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
            reply.len(),
            reply
        );
        stream
            .write_all(response.as_bytes())
            .map_err(|e| e.to_string())
    });

    let gateway = format!("http://127.0.0.1:{port}");
    let _host = install_test_host(move |req| match req.get("op").and_then(Value::as_str) {
        Some("account") => json!({ "gateway": gateway, "token": "test-tok" }),
        Some("handoff") => json!({ "started": true, "runner": req.get("runner") }),
        _ => json!({ "error": "unexpected op" }),
    });

    let tmp = TempDir::new()?;
    fs::write(tmp.path().join("a.txt"), "hello")?;

    let plugin = CloudHandoffPlugin;
    let started = plugin.call(
        "cloud_handoff_start",
        json!({ "goal": "add b.txt", "folder": tmp.path().to_string_lossy(), "agent": "omo" }),
        false,
    );
    assert_eq!(started.get("started"), Some(&json!(true)));
    assert_eq!(started.get("runner"), Some(&json!("cloud-handoff")));

    let start_args = vec![
        "start".to_owned(),
        "unused".to_owned(),
        "add b.txt".to_owned(),
        "--provider".to_owned(),
        "omo".to_owned(),
    ];
    let reply = plugin.turn(&start_args, &tmp.path().to_string_lossy());
    server
        .join()
        .map_err(|_| "server panicked")?
        .map_err(|e| format!("server error: {e}"))?;

    assert_eq!(
        reply.pointer("/turn/threadId"),
        Some(&json!("selftest-session"))
    );
    assert_eq!(reply.pointer("/turn/status"), Some(&json!("completed")));
    assert_eq!(fs::read_to_string(tmp.path().join("b.txt"))?, "from-cloud");
    Ok(())
}
