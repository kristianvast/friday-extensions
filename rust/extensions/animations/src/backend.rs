use std::fs;
use std::path::{Path, PathBuf};
use std::process::Child;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, PoisonError};
use std::time::Duration;

use uuid::Uuid;

pub(crate) use crate::process::ManimError;
use crate::process::{CmdSpec, PRELUDE_PY, check_host_deps, find_first_mov, has_command, run_cmd};
use crate::spec::clean_error;

#[derive(Debug)]
pub(crate) struct LocalManimBackend {
    runtime: PathBuf,
    scratch: PathBuf,
    cancelled: AtomicBool,
    active_child: Mutex<Option<Child>>,
}

impl LocalManimBackend {
    pub(crate) fn new() -> Self {
        let runtime = std::env::var("FRIDAY_MANIM_RUNTIME")
            .ok()
            .filter(|v| !v.is_empty())
            .map_or_else(
                || {
                    dirs::home_dir()
                        .unwrap_or_else(|| PathBuf::from("."))
                        .join(".friday-manim")
                },
                PathBuf::from,
            );
        let scratch = std::env::temp_dir().join(format!("friday-animations-{}", Uuid::new_v4()));
        Self {
            runtime,
            scratch,
            cancelled: AtomicBool::new(false),
            active_child: Mutex::new(None),
        }
    }

    pub(crate) fn is_cancelled(&self) -> bool {
        self.cancelled.load(Ordering::SeqCst)
    }

    pub(crate) fn check_cancelled(&self) -> Result<(), ManimError> {
        if self.is_cancelled() {
            Err(ManimError::Cancelled)
        } else {
            Ok(())
        }
    }

    pub(crate) fn cancel(&self) {
        self.cancelled.store(true, Ordering::SeqCst);
        let mut guard = self
            .active_child
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        if let Some(child) = guard.as_mut() {
            let _killed = child.kill();
        }
    }

    fn venv_python(&self) -> PathBuf {
        if cfg!(windows) {
            self.runtime
                .join(".venv")
                .join("Scripts")
                .join("python.exe")
        } else {
            self.runtime.join(".venv").join("bin").join("python")
        }
    }

    fn exec(
        &self,
        program: &str,
        args: &[&str],
        envs: &[(&str, &str)],
        timeout: Duration,
    ) -> Result<(i32, String), ManimError> {
        run_cmd(
            &self.scratch,
            &self.cancelled,
            &self.active_child,
            &CmdSpec {
                program,
                args,
                envs,
                timeout,
            },
        )
    }

    pub(crate) fn prepare<F: FnOnce()>(&self, installing: F) -> Result<(), ManimError> {
        fs::create_dir_all(&self.scratch)
            .map_err(|err| ManimError::Failed(format!("Could not create scratch dir: {err}")))?;
        let python = self.venv_python();
        if python.is_file() && has_command("ffmpeg") {
            let py_str = python.to_string_lossy().into_owned();
            let (code, _) = self.exec(
                &py_str,
                &["-W", "ignore", "-c", "import manimlib, typst"],
                &[],
                Duration::from_secs(15),
            )?;
            if code == 0 {
                return Ok(());
            }
        }
        check_host_deps()?;
        self.check_cancelled()?;
        installing();
        fs::create_dir_all(&self.runtime)
            .map_err(|err| ManimError::Failed(format!("Could not create runtime dir: {err}")))?;
        if !python.is_file() {
            let venv_str = self.runtime.join(".venv").to_string_lossy().into_owned();
            let (code, out) = self.exec(
                "uv",
                &["venv", "--python", "3.12", &venv_str],
                &[],
                Duration::from_secs(300),
            )?;
            if code != 0 {
                return Err(ManimError::Failed(format!(
                    "Could not install the Animations engine (~200 MB): {}",
                    clean_error(&out)
                )));
            }
        }
        let py_str = python.to_string_lossy().into_owned();
        let (code, out) = self.exec(
            "uv",
            &[
                "pip",
                "install",
                "--python",
                &py_str,
                "manimgl",
                "typst",
                "setuptools<81",
            ],
            &[],
            Duration::from_secs(300),
        )?;
        if code != 0 {
            return Err(ManimError::Failed(format!(
                "Could not install the Animations engine (~200 MB): {}",
                clean_error(&out)
            )));
        }
        Ok(())
    }

    pub(crate) fn render(&self, code: &str) -> Result<PathBuf, ManimError> {
        let python = self.venv_python();
        if !python.is_file() {
            return Err(ManimError::Failed(format!(
                "ManimGL runtime is not installed in {}. Retry the Animations extension to install it.",
                self.runtime.display()
            )));
        }
        if !has_command("ffmpeg") {
            return Err(ManimError::Failed(
                "ffmpeg is required to render animations.".to_owned(),
            ));
        }
        let work_dir = self.scratch.join(format!("work-{}", Uuid::new_v4()));
        let out_dir = work_dir.join("out");
        fs::create_dir_all(&out_dir)
            .map_err(|err| ManimError::Failed(format!("Could not create render dir: {err}")))?;
        fs::write(work_dir.join("friday_manim.py"), PRELUDE_PY)
            .map_err(|err| ManimError::Failed(format!("Could not write prelude: {err}")))?;

        let wrapped = format!(
            "from manimlib import *\nfrom friday_manim import *\n{}",
            code.replace("from manim import *", "from manimlib import *")
        );
        let scene_path = work_dir.join("scene_run.py");
        fs::write(&scene_path, wrapped)
            .map_err(|err| ManimError::Failed(format!("Could not write scene: {err}")))?;

        let existing_py = std::env::var("PYTHONPATH").unwrap_or_default();
        let sep = if cfg!(windows) { ";" } else { ":" };
        let pythonpath = if existing_py.is_empty() {
            work_dir.to_string_lossy().into_owned()
        } else {
            format!("{}{sep}{existing_py}", work_dir.display())
        };
        let scene_str = scene_path.to_string_lossy().into_owned();
        let out_str = out_dir.to_string_lossy().into_owned();
        let py_str = python.to_string_lossy().into_owned();
        let (status, output) = self.exec(
            &py_str,
            &[
                "-W",
                "ignore",
                "-m",
                "manimlib",
                &scene_str,
                "FridayScene",
                "-w",
                "-t",
                "-m",
                "--video_dir",
                &out_str,
            ],
            &[("PYTHONPATH", &pythonpath)],
            Duration::from_secs(35),
        )?;
        let Some(raw_mov) = find_first_mov(&out_dir) else {
            let detail = clean_error(&output);
            return Err(ManimError::Failed(if detail.is_empty() {
                format!("ManimGL render failed (exit {status}).")
            } else {
                detail
            }));
        };
        if status != 0 {
            let detail = clean_error(&output);
            return Err(ManimError::Failed(if detail.is_empty() {
                format!("ManimGL render failed (exit {status}).")
            } else {
                detail
            }));
        }

        let clips = self.runtime.join("clips");
        fs::create_dir_all(&clips)
            .map_err(|err| ManimError::Failed(format!("Could not create clips dir: {err}")))?;
        let ext = if cfg!(target_os = "macos") {
            "mov"
        } else {
            "webm"
        };
        let saved = clips.join(format!("{}.{ext}", Uuid::new_v4()));
        if self.encode_transparent(&raw_mov, &saved)? {
            return Ok(saved);
        }
        let fallback = clips.join(format!("{}.mov", Uuid::new_v4()));
        fs::copy(&raw_mov, &fallback)
            .map_err(|err| ManimError::Failed(format!("Could not save rendered clip: {err}")))?;
        Ok(fallback)
    }

    fn encode_transparent(&self, input: &Path, output: &Path) -> Result<bool, ManimError> {
        let in_str = input.to_string_lossy().into_owned();
        let out_str = output.to_string_lossy().into_owned();
        let args: Vec<&str> = if cfg!(target_os = "macos") {
            vec![
                "-y",
                "-v",
                "error",
                "-i",
                &in_str,
                "-c:v",
                "hevc_videotoolbox",
                "-alpha_quality",
                "0.80",
                "-vtag",
                "hvc1",
                "-pix_fmt",
                "bgra",
                &out_str,
            ]
        } else {
            vec![
                "-y",
                "-v",
                "error",
                "-i",
                &in_str,
                "-c:v",
                "libvpx-vp9",
                "-pix_fmt",
                "yuva420p",
                "-auto-alt-ref",
                "0",
                "-b:v",
                "2M",
                &out_str,
            ]
        };
        let (code, _) = self.exec("ffmpeg", &args, &[], Duration::from_secs(60))?;
        Ok(code == 0 && output.is_file())
    }
}

impl Drop for LocalManimBackend {
    fn drop(&mut self) {
        let _removed = fs::remove_dir_all(&self.scratch);
    }
}
