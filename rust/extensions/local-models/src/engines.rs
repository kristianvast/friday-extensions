use std::fs::{self, File, OpenOptions};
use std::io::Write as _;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};

use crate::download::{ModelArtifacts, ensure_llama_assets};

const DEFAULT_TEXT_PORT: u16 = 8080;
const DEFAULT_VISION_PORT: u16 = 8081;
const OLLAMA_PORT: u16 = 18080;
const OLLAMA_TEXT_MODEL: &str = "qwen3:8b";
const OLLAMA_VISION_MODEL: &str = "qwen2.5vl:3b";

pub(crate) struct ReadyEndpoints {
    pub(crate) text_url: String,
    pub(crate) text_model: String,
    pub(crate) vision_url: Option<String>,
    pub(crate) vision_model: Option<String>,
}

pub(crate) fn start_llama_cpp<F: Fn(Child)>(
    runtime_dir: &Path,
    log_path: &Path,
    stop: &AtomicBool,
    push_child: F,
) -> Result<ReadyEndpoints, String> {
    let artifacts: ModelArtifacts = ensure_llama_assets(runtime_dir, stop, log_path)?;
    if stop.load(Ordering::SeqCst) {
        return Err("stopped".to_owned());
    }
    let text_port = parse_port("FRIDAY_LOCAL_PORT", DEFAULT_TEXT_PORT);
    let vision_port = parse_port("FRIDAY_LOCAL_VISION_PORT", DEFAULT_VISION_PORT);

    let text_child = spawn_logged(
        &artifacts.server_bin,
        &[
            "--host",
            "127.0.0.1",
            "--port",
            &text_port.to_string(),
            "-m",
            &artifacts.text_model_path.to_string_lossy(),
            "--alias",
            &artifacts.text_model_name,
            "-ngl",
            "99",
        ],
        &[],
        log_path,
    )?;
    push_child(text_child);

    let vision_child = spawn_logged(
        &artifacts.server_bin,
        &[
            "--host",
            "127.0.0.1",
            "--port",
            &vision_port.to_string(),
            "-m",
            &artifacts.vision_model_path.to_string_lossy(),
            "--mmproj",
            &artifacts.vision_mmproj_path.to_string_lossy(),
            "--alias",
            &artifacts.vision_model_name,
            "-ngl",
            "99",
        ],
        &[],
        log_path,
    )?;
    push_child(vision_child);

    Ok(ReadyEndpoints {
        text_url: format!("http://127.0.0.1:{text_port}/v1"),
        text_model: artifacts.text_model_name,
        vision_url: Some(format!("http://127.0.0.1:{vision_port}/v1")),
        vision_model: Some(artifacts.vision_model_name),
    })
}

pub(crate) fn start_ollama<F, W>(
    runtime_dir: &Path,
    log_path: &Path,
    stop: &AtomicBool,
    push_child: F,
    wait_models: W,
) -> Result<ReadyEndpoints, String>
where
    F: Fn(Child),
    W: Fn(&str) -> Result<(), String>,
{
    let port = parse_port("FRIDAY_LOCAL_PORT", OLLAMA_PORT);
    let host_addr = format!("127.0.0.1:{port}");
    let models_dir = runtime_dir.join("ollama");
    fs::create_dir_all(&models_dir)
        .map_err(|err| format!("Could not create Ollama models dir: {err}"))?;
    let models_str = models_dir.to_string_lossy().into_owned();
    let envs = [
        ("OLLAMA_HOST", host_addr.as_str()),
        ("OLLAMA_MODELS", models_str.as_str()),
    ];
    let server = spawn_logged(Path::new("ollama"), &["serve"], &envs, log_path)?;
    push_child(server);
    let text_model = env_or("FRIDAY_LOCAL_TEXT_MODEL", OLLAMA_TEXT_MODEL);
    let vision_model = env_or("FRIDAY_LOCAL_VISION_MODEL", OLLAMA_VISION_MODEL);
    let base_url = format!("http://{host_addr}/v1");
    wait_models(&base_url)?;
    for model in [&text_model, &vision_model] {
        if stop.load(Ordering::SeqCst) {
            return Err("stopped".to_owned());
        }
        let status = Command::new("ollama")
            .args(["pull", model])
            .env("OLLAMA_HOST", &host_addr)
            .env("OLLAMA_MODELS", &models_str)
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .map_err(|err| format!("Could not pull Ollama model {model}: {err}"))?;
        if !status.success() {
            return Err(format!("ollama pull {model} failed"));
        }
    }
    Ok(ReadyEndpoints {
        text_url: base_url.clone(),
        text_model,
        vision_url: Some(base_url),
        vision_model: Some(vision_model),
    })
}

pub(crate) fn resolve_runtime_dir() -> PathBuf {
    std::env::var("FRIDAY_LOCAL_RUNTIME")
        .ok()
        .filter(|v| !v.is_empty())
        .map_or_else(
            || {
                dirs::home_dir()
                    .unwrap_or_else(|| PathBuf::from("."))
                    .join(".friday-local")
            },
            PathBuf::from,
        )
}

pub(crate) fn env_or(key: &str, fallback: &str) -> String {
    std::env::var(key)
        .ok()
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| fallback.to_owned())
}

pub(crate) fn ready_message() -> &'static str {
    if cfg!(target_os = "windows") {
        "Local models ready. Friday is using this PC."
    } else if cfg!(target_os = "macos") {
        "Local models ready. Friday is using this Mac."
    } else {
        "Local models ready. Friday is using this machine."
    }
}

pub(crate) fn warm_endpoint(base_url: &str, model: &str) -> Result<(), String> {
    let warm = friday_ext_common::http::build_client(std::time::Duration::from_secs(180))?;
    let chat_url = format!("{}/chat/completions", base_url.trim_end_matches('/'));
    let resp = warm
        .post(&chat_url)
        .json(&serde_json::json!({
            "model": model,
            "messages": [{ "role": "user", "content": "Hi" }],
            "max_tokens": 1
        }))
        .send()
        .map_err(|err| format!("warmup failed for {model}: {err}"))?;
    if !resp.status().is_success() {
        return Err(format!("warmup returned {} for {model}", resp.status()));
    }
    Ok(())
}

pub(crate) fn append_log(path: &Path, line: &str) {
    if let Ok(mut file) = open_log(path) {
        let _written = writeln!(file, "{line}");
    }
}

fn parse_port(key: &str, fallback: u16) -> u16 {
    std::env::var(key)
        .ok()
        .and_then(|v| v.parse::<u16>().ok())
        .filter(|&p| p > 0)
        .unwrap_or(fallback)
}

fn spawn_logged(
    program: &Path,
    args: &[&str],
    envs: &[(&str, &str)],
    log_path: &Path,
) -> Result<Child, String> {
    let stdout = open_log(log_path)?;
    let stderr = stdout
        .try_clone()
        .map_err(|err| format!("Could not clone server log handle: {err}"))?;
    let mut cmd = Command::new(program);
    cmd.args(args)
        .stdout(Stdio::from(stdout))
        .stderr(Stdio::from(stderr));
    for (k, v) in envs {
        cmd.env(k, v);
    }
    cmd.spawn()
        .map_err(|err| format!("Could not start {}: {err}", program.display()))
}

fn open_log(path: &Path) -> Result<File, String> {
    OpenOptions::new()
        .create(true)
        .append(true)
        .open(path)
        .map_err(|err| format!("Could not open {}: {err}", path.display()))
}
