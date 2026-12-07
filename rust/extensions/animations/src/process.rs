use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, PoisonError};
use std::time::{Duration, Instant};

use uuid::Uuid;

pub(crate) const PRELUDE_PY: &str = r##"import os
import tempfile
import typst
from manimlib import *

Create = ShowCreation


def _compile_typst_svg(src: str, color=WHITE, height=None):
    svg_bytes = typst.compile(src.encode("utf-8"), format="svg")
    fd, path = tempfile.mkstemp(suffix=".svg")
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(svg_bytes)
        mob = SVGMobject(path)
        mob.set_color(color)
        if height is not None:
            mob.set_height(height)
        return mob
    finally:
        try:
            os.unlink(path)
        except OSError:
            pass


def MathTypst(expr: str, font_size: float = 52, color=WHITE, height=None, **kwargs):
    target_h = height if height is not None else max(0.32, float(font_size) / 88.0)
    return Typst(f"$ {expr} $", font_size=font_size, color=color, height=target_h)


def Typst(markup: str, font_size: float = 44, color=WHITE, height=None, **kwargs):
    pt = max(12.0, float(font_size) * 0.58)
    src = f"#set page(width: auto, height: auto, margin: 4pt, fill: none)\n#set text(fill: white, size: {pt}pt)\n{markup}"
    target_h = height if height is not None else max(0.30, float(font_size) / 96.0)
    return _compile_typst_svg(src, color=color, height=target_h)
"##;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ManimError {
    TimedOut(u64),
    Cancelled,
    Failed(String),
}

impl std::fmt::Display for ManimError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::TimedOut(secs) => write!(f, "ManimGL render timed out after {secs} seconds."),
            Self::Cancelled => write!(f, "Animation cancelled."),
            Self::Failed(detail) => write!(f, "{detail}"),
        }
    }
}

pub(crate) struct CmdSpec<'a> {
    pub(crate) program: &'a str,
    pub(crate) args: &'a [&'a str],
    pub(crate) envs: &'a [(&'a str, &'a str)],
    pub(crate) timeout: Duration,
}

pub(crate) fn run_cmd(
    scratch: &Path,
    cancelled: &AtomicBool,
    active_child: &Mutex<Option<Child>>,
    spec: &CmdSpec<'_>,
) -> Result<(i32, String), ManimError> {
    if cancelled.load(Ordering::SeqCst) {
        return Err(ManimError::Cancelled);
    }
    let log_path = scratch.join(format!("cmd-{}.log", Uuid::new_v4()));
    let log_file = fs::File::create(&log_path)
        .map_err(|err| ManimError::Failed(format!("Could not open command log: {err}")))?;
    let stderr_file = log_file
        .try_clone()
        .map_err(|err| ManimError::Failed(format!("Could not clone log handle: {err}")))?;

    let mut cmd = Command::new(spec.program);
    cmd.args(spec.args)
        .stdout(Stdio::from(log_file))
        .stderr(Stdio::from(stderr_file));
    for (k, v) in spec.envs {
        cmd.env(k, v);
    }
    let child = cmd
        .spawn()
        .map_err(|err| ManimError::Failed(format!("Could not launch {}: {err}", spec.program)))?;
    {
        let mut guard = active_child.lock().unwrap_or_else(PoisonError::into_inner);
        if cancelled.load(Ordering::SeqCst) {
            let mut dead = child;
            let _killed = dead.kill();
            let _waited = dead.wait();
            return Err(ManimError::Cancelled);
        }
        *guard = Some(child);
    }

    let deadline = Instant::now() + spec.timeout;
    let status_code = loop {
        let poll = {
            let mut guard = active_child.lock().unwrap_or_else(PoisonError::into_inner);
            match guard.as_mut() {
                Some(child) => child.try_wait().ok().flatten(),
                None => break -1,
            }
        };
        if let Some(status) = poll {
            let mut guard = active_child.lock().unwrap_or_else(PoisonError::into_inner);
            *guard = None;
            break status.code().unwrap_or(-1);
        }
        if cancelled.load(Ordering::SeqCst) || Instant::now() >= deadline {
            let mut guard = active_child.lock().unwrap_or_else(PoisonError::into_inner);
            if let Some(mut child) = guard.take() {
                let _killed = child.kill();
                let _waited = child.wait();
            }
            if cancelled.load(Ordering::SeqCst) {
                return Err(ManimError::Cancelled);
            }
            return Err(ManimError::TimedOut(spec.timeout.as_secs()));
        }
        std::thread::sleep(Duration::from_millis(50));
    };
    if cancelled.load(Ordering::SeqCst) {
        return Err(ManimError::Cancelled);
    }
    let output = fs::read_to_string(&log_path).unwrap_or_default();
    Ok((status_code, output))
}

pub(crate) fn check_host_deps() -> Result<(), ManimError> {
    let mut missing = Vec::new();
    if !has_command("uv") {
        missing.push("uv");
    }
    if !has_command("ffmpeg") {
        missing.push("ffmpeg");
    }
    if missing.is_empty() {
        return Ok(());
    }
    Err(ManimError::Failed(format!(
        "Missing required tools: {}. Install them and make sure they are on PATH.",
        missing.join(", ")
    )))
}

pub(crate) fn has_command(name: &str) -> bool {
    let check_arg = if name == "ffmpeg" {
        "-version"
    } else {
        "--version"
    };
    Command::new(name)
        .arg(check_arg)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|s| s.success())
}

pub(crate) fn find_first_mov(dir: &Path) -> Option<PathBuf> {
    for entry in fs::read_dir(dir).ok()?.flatten() {
        let path = entry.path();
        if path.is_dir() {
            if let Some(found) = find_first_mov(&path) {
                return Some(found);
            }
        } else if path.extension().and_then(|e| e.to_str()) == Some("mov") {
            return Some(path);
        }
    }
    None
}
