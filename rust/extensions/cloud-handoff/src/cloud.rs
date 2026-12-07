use std::fs;
use std::io::Cursor;
use std::path::{Component, Path, PathBuf};
use std::time::Duration;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use flate2::Compression;
use flate2::read::GzDecoder;
use flate2::write::GzEncoder;
use friday_ext_common::http::build_client_with_env_proxy;
use friday_plugin_abi::HostClient;
use serde_json::{Map, Value, json};
use url::Url;

const TURN_LIMIT: Duration = Duration::from_secs(6 * 3600);

pub(crate) fn turn(arguments: &[String], folder: &str) -> Value {
    match turn_inner(arguments, folder) {
        Ok(value) => value,
        Err(message) => json!({ "error": message }),
    }
}

fn turn_inner(arguments: &[String], folder: &str) -> Result<Value, String> {
    let payload = build_body(arguments, folder)?;
    let response = post_cloud(&payload)?;
    if let Some(changed) = response.get("changedTarGz").and_then(Value::as_str)
        && !changed.is_empty()
        && let Ok(bytes) = BASE64.decode(changed)
    {
        let _unpacked = unpack_tar_gz(&bytes, Path::new(folder));
    }
    let mut inner = response
        .get("turn")
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_default();
    if let Some(session) = response.get("sessionId").and_then(Value::as_str) {
        inner.insert("threadId".to_owned(), Value::String(session.to_owned()));
    }
    Ok(json!({ "turn": Value::Object(inner) }))
}

fn build_body(arguments: &[String], folder: &str) -> Result<Value, String> {
    let flag_value = |flag: &str| -> Option<&str> {
        arguments
            .iter()
            .position(|a| a == flag)
            .and_then(|idx| arguments.get(idx.saturating_add(1)))
            .map(String::as_str)
    };
    match arguments.first().map(String::as_str) {
        Some("start") => {
            let goal = arguments.get(2).map_or("", String::as_str);
            let archive = pack_tar_gz(Path::new(folder))?;
            let mut body = Map::new();
            body.insert("action".to_owned(), json!("start"));
            body.insert("goal".to_owned(), json!(goal));
            body.insert("folderTarGz".to_owned(), json!(BASE64.encode(archive)));
            if let Some(agent) = flag_value("--provider") {
                body.insert("agent".to_owned(), json!(agent));
            }
            Ok(Value::Object(body))
        }
        Some("send") => {
            let session = arguments
                .get(1)
                .ok_or_else(|| "Missing cloud session id.".to_owned())?;
            let message = arguments.get(2).map_or("", String::as_str);
            Ok(json!({
                "action": "send",
                "sessionId": session,
                "message": message,
            }))
        }
        Some("answer") => {
            let session = arguments
                .get(1)
                .ok_or_else(|| "Missing cloud session id.".to_owned())?;
            let mut body = Map::new();
            body.insert("action".to_owned(), json!("answer"));
            body.insert("sessionId".to_owned(), json!(session));
            body.insert(
                "requestId".to_owned(),
                json!(flag_value("--request").unwrap_or("")),
            );
            if let Some(decision) = flag_value("--decision") {
                body.insert("decision".to_owned(), json!(decision));
                if let Some(feedback) = flag_value("--feedback") {
                    body.insert("feedback".to_owned(), json!(feedback));
                }
            } else if let Some(answers) = flag_value("--answers")
                && let Ok(parsed) = serde_json::from_str::<Value>(answers)
            {
                body.insert("answers".to_owned(), parsed);
            }
            Ok(Value::Object(body))
        }
        _ => Err("Unsupported cloud action.".to_owned()),
    }
}

fn post_cloud(body: &Value) -> Result<Value, String> {
    let account = HostClient.call_value(&json!({ "op": "account" }));
    let gateway_raw = account.get("gateway").and_then(Value::as_str);
    let token = account.get("token").and_then(Value::as_str);
    let (Some(gateway_raw), Some(token)) = (gateway_raw, token) else {
        let message = account
            .get("error")
            .and_then(Value::as_str)
            .unwrap_or("Sign in to Friday Cloud first.");
        return Err(message.to_owned());
    };
    let mut url = Url::parse(gateway_raw).map_err(|err| format!("Invalid gateway URL: {err}"))?;
    {
        let mut segments = url
            .path_segments_mut()
            .map_err(|()| "Gateway URL cannot be a base.".to_owned())?;
        segments.pop_if_empty();
        segments.push("v1");
        segments.push("cloud");
    }
    let client = build_client_with_env_proxy(TURN_LIMIT)?;
    let response = client
        .post(url)
        .bearer_auth(token)
        .json(body)
        .send()
        .map_err(|err| format!("Cloud hand-off request failed: {err}"))?;
    let status = response.status();
    let parsed: Value = response.json().unwrap_or_else(|_| json!({}));
    if !status.is_success() {
        let message = parsed.get("error").and_then(Value::as_str).map_or_else(
            || format!("Cloud hand-off failed ({}).", status.as_u16()),
            str::to_owned,
        );
        return Err(message);
    }
    Ok(parsed)
}

pub(crate) fn pack_tar_gz(folder: &Path) -> Result<Vec<u8>, String> {
    if !folder.is_dir() {
        return Err("Could not package the project folder.".to_owned());
    }
    let encoder = GzEncoder::new(Vec::new(), Compression::default());
    let mut builder = tar::Builder::new(encoder);
    builder
        .append_dir_all(".", folder)
        .map_err(|_| "Could not package the project folder.".to_owned())?;
    let encoder = builder
        .into_inner()
        .map_err(|_| "Could not package the project folder.".to_owned())?;
    encoder
        .finish()
        .map_err(|_| "Could not package the project folder.".to_owned())
}

pub(crate) fn unpack_tar_gz(bytes: &[u8], folder: &Path) -> Result<(), String> {
    let decoder = GzDecoder::new(Cursor::new(bytes));
    let mut archive = tar::Archive::new(decoder);
    let entries = archive
        .entries()
        .map_err(|err| format!("Could not read returned archive: {err}"))?;
    for entry_result in entries {
        let mut entry =
            entry_result.map_err(|err| format!("Could not read archive entry: {err}"))?;
        let rel_path = entry
            .path()
            .map_err(|err| format!("Invalid archive path: {err}"))?;
        let Some(safe_rel) = sanitize_relative_path(&rel_path) else {
            return Err(format!(
                "Refusing unsafe archive path: {}",
                rel_path.display()
            ));
        };
        let target = folder.join(safe_rel);
        if entry.header().entry_type().is_dir() {
            fs::create_dir_all(&target)
                .map_err(|err| format!("Could not create directory: {err}"))?;
        } else if entry.header().entry_type().is_file() {
            if let Some(parent) = target.parent() {
                fs::create_dir_all(parent)
                    .map_err(|err| format!("Could not create parent directory: {err}"))?;
            }
            entry
                .unpack(&target)
                .map_err(|err| format!("Could not unpack file: {err}"))?;
        }
    }
    Ok(())
}

fn sanitize_relative_path(path: &Path) -> Option<PathBuf> {
    let mut clean = PathBuf::new();
    for component in path.components() {
        match component {
            Component::CurDir => {}
            Component::Normal(part) => clean.push(part),
            Component::ParentDir | Component::RootDir | Component::Prefix(_) => return None,
        }
    }
    Some(clean)
}
