use std::fs::{self, File};
use std::io::{Read as _, Write as _};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use friday_ext_common::http::build_client_with_env_proxy;
use serde_json::Value;

use crate::archive::{extract_tar_gz, extract_zip, find_file_recursive};

const LLAMA_RELEASE_API: &str = "https://api.github.com/repos/ggml-org/llama.cpp/releases/latest";
const DEFAULT_TEXT_NAME: &str = "Qwen3-8B-Q4_K_M";
const DEFAULT_TEXT_FILE: &str = "Qwen3-8B-Q4_K_M.gguf";
const DEFAULT_TEXT_URL: &str =
    "https://huggingface.co/Qwen/Qwen3-8B-GGUF/resolve/main/Qwen3-8B-Q4_K_M.gguf";
const DEFAULT_VISION_NAME: &str = "Qwen2.5-VL-3B-Instruct-Q4_K_M";
const DEFAULT_VISION_FILE: &str = "Qwen2.5-VL-3B-Instruct-Q4_K_M.gguf";
const DEFAULT_VISION_URL: &str = "https://huggingface.co/ggml-org/Qwen2.5-VL-3B-Instruct-GGUF/resolve/main/Qwen2.5-VL-3B-Instruct-Q4_K_M.gguf";
const DEFAULT_MMPROJ_FILE: &str = "mmproj-Qwen2.5-VL-3B-Instruct-Q8_0.gguf";
const DEFAULT_MMPROJ_URL: &str = "https://huggingface.co/ggml-org/Qwen2.5-VL-3B-Instruct-GGUF/resolve/main/mmproj-Qwen2.5-VL-3B-Instruct-Q8_0.gguf";

pub(crate) struct ModelArtifacts {
    pub(crate) server_bin: PathBuf,
    pub(crate) text_model_path: PathBuf,
    pub(crate) text_model_name: String,
    pub(crate) vision_model_path: PathBuf,
    pub(crate) vision_mmproj_path: PathBuf,
    pub(crate) vision_model_name: String,
}

pub(crate) fn ensure_llama_assets(
    runtime_dir: &Path,
    stop: &AtomicBool,
    log_path: &Path,
) -> Result<ModelArtifacts, String> {
    let bin_dir = runtime_dir.join("bin");
    let models_dir = runtime_dir.join("models");
    fs::create_dir_all(&bin_dir)
        .map_err(|err| format!("Could not create {}: {err}", bin_dir.display()))?;
    fs::create_dir_all(&models_dir)
        .map_err(|err| format!("Could not create {}: {err}", models_dir.display()))?;

    let server_bin = ensure_llama_server(&bin_dir, stop, log_path)?;
    let text_url = env_or("FRIDAY_LOCAL_MODEL_URL", DEFAULT_TEXT_URL);
    let vision_url = env_or("FRIDAY_LOCAL_VISION_URL_GGUF", DEFAULT_VISION_URL);
    let mmproj_url = env_or("FRIDAY_LOCAL_MMPROJ_URL", DEFAULT_MMPROJ_URL);
    let text_model_path = models_dir.join(DEFAULT_TEXT_FILE);
    let vision_model_path = models_dir.join(DEFAULT_VISION_FILE);
    let vision_mmproj_path = models_dir.join(DEFAULT_MMPROJ_FILE);

    ensure_file(&text_url, &text_model_path, stop)?;
    ensure_file(&vision_url, &vision_model_path, stop)?;
    ensure_file(&mmproj_url, &vision_mmproj_path, stop)?;

    Ok(ModelArtifacts {
        server_bin,
        text_model_path,
        text_model_name: env_or("FRIDAY_LOCAL_TEXT_MODEL", DEFAULT_TEXT_NAME),
        vision_model_path,
        vision_mmproj_path,
        vision_model_name: env_or("FRIDAY_LOCAL_VISION_MODEL", DEFAULT_VISION_NAME),
    })
}

fn ensure_llama_server(
    bin_dir: &Path,
    stop: &AtomicBool,
    log_path: &Path,
) -> Result<PathBuf, String> {
    if let Ok(explicit) = std::env::var("FRIDAY_LOCAL_LLAMA_SERVER")
        && !explicit.is_empty()
    {
        return Ok(PathBuf::from(explicit));
    }
    let exe_name = if cfg!(windows) {
        "llama-server.exe"
    } else {
        "llama-server"
    };
    if let Some(found) = find_file_recursive(bin_dir, exe_name) {
        return Ok(found);
    }
    if std::process::Command::new(exe_name)
        .arg("--version")
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .status()
        .is_ok_and(|s| s.success())
    {
        return Ok(PathBuf::from(exe_name));
    }

    let client = build_client_with_env_proxy(Duration::from_secs(60))?;
    let release: Value = client
        .get(LLAMA_RELEASE_API)
        .header("User-Agent", "friday-local-models")
        .send()
        .map_err(|err| format!("Could not query llama.cpp releases: {err}"))?
        .json()
        .map_err(|err| format!("Invalid llama.cpp release JSON: {err}"))?;
    let assets = release
        .get("assets")
        .and_then(Value::as_array)
        .ok_or_else(|| "No assets listed in llama.cpp latest release.".to_owned())?;
    let (asset_name, download_url) = pick_release_asset(assets)?;
    let archive_path = bin_dir.join(&asset_name);
    ensure_file(&download_url, &archive_path, stop)?;
    if Path::new(&asset_name)
        .extension()
        .is_some_and(|ext| ext.eq_ignore_ascii_case("zip"))
    {
        extract_zip(&archive_path, bin_dir)?;
    } else {
        extract_tar_gz(&archive_path, bin_dir)?;
    }
    let _removed = fs::remove_file(&archive_path);
    let _logged = fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(log_path)
        .and_then(|mut f| writeln!(f, "installed llama.cpp archive {asset_name}"));
    find_file_recursive(bin_dir, exe_name)
        .ok_or_else(|| format!("{exe_name} was not found after extracting {asset_name}."))
}

fn pick_release_asset(assets: &[Value]) -> Result<(String, String), String> {
    let patterns: &[&str] = if cfg!(all(target_os = "windows", target_arch = "x86_64")) {
        &["bin-win-vulkan-x64.zip", "bin-win-cpu-x64.zip"]
    } else if cfg!(all(target_os = "linux", target_arch = "x86_64")) {
        &["bin-ubuntu-vulkan-x64.tar.gz", "bin-ubuntu-x64.tar.gz"]
    } else if cfg!(all(target_os = "macos", target_arch = "aarch64")) {
        &["bin-macos-arm64.tar.gz"]
    } else {
        return Err("Unsupported OS/architecture for automatic llama.cpp download.".to_owned());
    };
    for suffix in patterns {
        for asset in assets {
            let Some(name) = asset.get("name").and_then(Value::as_str) else {
                continue;
            };
            let Some(url) = asset.get("browser_download_url").and_then(Value::as_str) else {
                continue;
            };
            if name.ends_with(suffix) {
                return Ok((name.to_owned(), url.to_owned()));
            }
        }
    }
    Err("No matching llama.cpp prebuilt archive found in latest release.".to_owned())
}

fn ensure_file(url: &str, dest: &Path, stop: &AtomicBool) -> Result<(), String> {
    if dest.is_file() {
        return Ok(());
    }
    if stop.load(Ordering::SeqCst) {
        return Err("cancelled".to_owned());
    }
    let client = build_client_with_env_proxy(Duration::from_secs(3600))?;
    let mut response = client
        .get(url)
        .header("User-Agent", "friday-local-models")
        .send()
        .map_err(|err| format!("Download failed for {url}: {err}"))?;
    if !response.status().is_success() {
        return Err(format!("Download returned {} for {url}", response.status()));
    }
    let tmp = dest.with_extension("part");
    let mut out =
        File::create(&tmp).map_err(|err| format!("Could not create {}: {err}", tmp.display()))?;
    let mut buf = vec![0u8; 65536].into_boxed_slice();
    loop {
        if stop.load(Ordering::SeqCst) {
            drop(out);
            let _removed = fs::remove_file(&tmp);
            return Err("cancelled".to_owned());
        }
        let read = response
            .read(&mut buf)
            .map_err(|err| format!("Read failed while downloading {url}: {err}"))?;
        if read == 0 {
            break;
        }
        if let Some(chunk) = buf.get(..read) {
            out.write_all(chunk)
                .map_err(|err| format!("Write failed for {}: {err}", tmp.display()))?;
        }
    }
    out.flush()
        .map_err(|err| format!("Flush failed for {}: {err}", tmp.display()))?;
    drop(out);
    fs::rename(&tmp, dest).map_err(|err| format!("Could not finalize {}: {err}", dest.display()))
}

fn env_or(key: &str, fallback: &str) -> String {
    std::env::var(key)
        .ok()
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| fallback.to_owned())
}
