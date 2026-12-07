use std::fs;
use std::path::Path;
use std::process::Child;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, PoisonError};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use friday_ext_common::http::build_client;
use friday_plugin_abi::HostClient;
use serde_json::{Value, json};

use crate::engines::{
    ReadyEndpoints, append_log, env_or, ready_message, resolve_runtime_dir, start_llama_cpp,
    start_ollama, warm_endpoint,
};

#[derive(Debug)]
pub(crate) struct ManagedRuntime {
    lease: String,
    stop: AtomicBool,
    wake: (Mutex<bool>, Condvar),
    children: Mutex<Vec<Child>>,
    worker: Mutex<Option<JoinHandle<()>>>,
}

impl ManagedRuntime {
    pub(crate) fn start(lease: String) -> Result<Arc<Self>, String> {
        let runtime_dir = resolve_runtime_dir();
        fs::create_dir_all(&runtime_dir)
            .map_err(|err| format!("Could not create {}: {err}", runtime_dir.display()))?;
        let log_path = runtime_dir.join("server.log");
        let handle = Arc::new(Self {
            lease,
            stop: AtomicBool::new(false),
            wake: (Mutex::new(false), Condvar::new()),
            children: Mutex::new(Vec::new()),
            worker: Mutex::new(None),
        });
        let worker_ref = Arc::clone(&handle);
        let join = thread::Builder::new()
            .name("friday-local-models".to_owned())
            .spawn(move || worker_ref.run_loop(&runtime_dir, &log_path))
            .map_err(|err| format!("Could not spawn local models worker: {err}"))?;
        {
            let mut guard = handle.worker.lock().unwrap_or_else(PoisonError::into_inner);
            *guard = Some(join);
        }
        Ok(handle)
    }

    pub(crate) fn lease(&self) -> &str {
        &self.lease
    }

    pub(crate) fn shutdown(&self) {
        self.stop.store(true, Ordering::SeqCst);
        {
            let mut flag = self.wake.0.lock().unwrap_or_else(PoisonError::into_inner);
            *flag = true;
            self.wake.1.notify_all();
        }
        self.kill_children();
        let join = {
            let mut guard = self.worker.lock().unwrap_or_else(PoisonError::into_inner);
            guard.take()
        };
        if let Some(handle) = join {
            let _joined = handle.join();
        }
    }

    fn is_stopped(&self) -> bool {
        self.stop.load(Ordering::SeqCst)
    }

    fn wait_interval(&self, duration: Duration) -> bool {
        let guard = self.wake.0.lock().unwrap_or_else(PoisonError::into_inner);
        if *guard {
            return true;
        }
        let (after, _) = self
            .wake
            .1
            .wait_timeout(guard, duration)
            .unwrap_or_else(PoisonError::into_inner);
        *after
    }

    fn kill_children(&self) {
        let mut guard = self.children.lock().unwrap_or_else(PoisonError::into_inner);
        for child in guard.iter_mut() {
            let _killed = child.kill();
            let _waited = child.wait();
        }
        guard.clear();
    }

    fn push_child(&self, child: Child) {
        let mut guard = self.children.lock().unwrap_or_else(PoisonError::into_inner);
        if self.is_stopped() {
            let mut dead = child;
            let _killed = dead.kill();
            let _waited = dead.wait();
            return;
        }
        guard.push(child);
    }

    fn children_alive(&self) -> bool {
        let mut guard = self.children.lock().unwrap_or_else(PoisonError::into_inner);
        for child in guard.iter_mut() {
            match child.try_wait() {
                Ok(Some(_)) | Err(_) => return false,
                Ok(None) => {}
            }
        }
        true
    }

    fn run_loop(&self, runtime_dir: &Path, log_path: &Path) {
        if let Err(err) = self.prepare_and_register(runtime_dir, log_path) {
            append_log(log_path, &format!("local-models error: {err}"));
            if !self.is_stopped() {
                set_status(
                    &self.lease,
                    &format!("Local models stopped. See {}.", log_path.display()),
                );
            }
            self.kill_children();
            return;
        }

        while !self.is_stopped() {
            if !self.children_alive() {
                append_log(log_path, "local-models child exited unexpectedly");
                let _cleared = HostClient.call_value(&json!({
                    "op": "model",
                    "lease": self.lease
                }));
                set_status(
                    &self.lease,
                    &format!("Local models stopped. See {}.", log_path.display()),
                );
                break;
            }
            if self.wait_interval(Duration::from_secs(1)) {
                break;
            }
        }
        self.kill_children();
    }

    fn prepare_and_register(&self, runtime_dir: &Path, log_path: &Path) -> Result<(), String> {
        let endpoints = self.resolve_endpoints(runtime_dir, log_path)?;
        if self.is_stopped() {
            return Ok(());
        }
        set_status(&self.lease, "Warming local models...");
        self.wait_and_warm(&endpoints.text_url, &endpoints.text_model)?;
        if let (Some(v_url), Some(v_model)) = (&endpoints.vision_url, &endpoints.vision_model) {
            self.wait_and_warm(v_url, v_model)?;
        }
        if self.is_stopped() {
            return Ok(());
        }
        let mut req = json!({
            "op": "model",
            "lease": self.lease,
            "url": endpoints.text_url,
            "model": endpoints.text_model,
        });
        if let (Some(v_url), Some(v_model)) = (endpoints.vision_url, endpoints.vision_model)
            && let Some(obj) = req.as_object_mut()
        {
            obj.insert("visionURL".to_owned(), Value::String(v_url));
            obj.insert("visionModel".to_owned(), Value::String(v_model));
        }
        let reply = HostClient.call_value(&req);
        if let Some(error) = reply.get("error").and_then(Value::as_str) {
            set_status(&self.lease, error);
            return Err(error.to_owned());
        }
        set_status(&self.lease, ready_message());
        Ok(())
    }

    fn resolve_endpoints(
        &self,
        runtime_dir: &Path,
        log_path: &Path,
    ) -> Result<ReadyEndpoints, String> {
        if let Ok(text_url) = std::env::var("FRIDAY_LOCAL_TEXT_URL")
            && !text_url.is_empty()
        {
            return Ok(ReadyEndpoints {
                text_url,
                text_model: env_or("FRIDAY_LOCAL_TEXT_MODEL", "local-text"),
                vision_url: std::env::var("FRIDAY_LOCAL_VISION_URL")
                    .ok()
                    .filter(|v| !v.is_empty()),
                vision_model: std::env::var("FRIDAY_LOCAL_VISION_MODEL")
                    .ok()
                    .filter(|v| !v.is_empty()),
            });
        }
        if std::env::var("FRIDAY_LOCAL_ENGINE").ok().as_deref() == Some("ollama") {
            return start_ollama(
                runtime_dir,
                log_path,
                &self.stop,
                |c| self.push_child(c),
                |u| self.wait_models_endpoint(u),
            );
        }
        start_llama_cpp(runtime_dir, log_path, &self.stop, |c| self.push_child(c))
    }

    fn wait_models_endpoint(&self, base_url: &str) -> Result<(), String> {
        let probe = build_client(Duration::from_secs(2))?;
        let models_url = format!("{}/models", base_url.trim_end_matches('/'));
        let deadline = Instant::now() + Duration::from_secs(600);
        loop {
            if self.is_stopped() {
                return Err("stopped".to_owned());
            }
            if !self.children_alive() {
                return Err("local server exited before becoming ready".to_owned());
            }
            if probe
                .get(&models_url)
                .send()
                .is_ok_and(|r| r.status().is_success())
            {
                return Ok(());
            }
            if Instant::now() >= deadline {
                return Err(format!("timed out waiting for {models_url}"));
            }
            if self.wait_interval(Duration::from_millis(500)) {
                return Err("stopped".to_owned());
            }
        }
    }

    fn wait_and_warm(&self, base_url: &str, model: &str) -> Result<(), String> {
        self.wait_models_endpoint(base_url)?;
        warm_endpoint(base_url, model)
    }
}

fn set_status(lease: &str, text: &str) {
    let _reply = HostClient.call_value(&json!({
        "op": "status",
        "lease": lease,
        "text": text
    }));
}
