mod backend;
mod process;
mod spec;

use std::sync::{Arc, Mutex, PoisonError};

use friday_ext_common::{arg_bool, arg_str};
use friday_plugin_abi::{DescribeReply, HostClient, Plugin, ToolSpec, export_plugin};
use serde_json::{Value, json};

use crate::backend::{LocalManimBackend, ManimError};
use crate::spec::ManimSceneSpec;

const INSTRUCTIONS: &str = "For an animated math, graph, algorithm, physics, or 3Blue1Brown-style explanation, call animations_animate instead of draw. Keep draw for quick illustrations, holograms, and pointing at the UI. By voice say a brief intro and stop; the narration to speak arrives when the animation plays.";

#[derive(Debug, Default)]
struct ActiveState {
    backend: Option<Arc<LocalManimBackend>>,
    generating: bool,
}

#[derive(Debug, Default)]
pub struct AnimationsPlugin {
    state: Mutex<ActiveState>,
}

impl AnimationsPlugin {
    pub fn new() -> Self {
        Self::default()
    }

    fn run(&self, raw_request: &str, spoken: bool) -> Value {
        let request = raw_request.trim();
        if request.is_empty() {
            return json!({ "error": "Say what you want to animate." });
        }
        let backend = Arc::new(LocalManimBackend::new());
        {
            let mut guard = self.state.lock().unwrap_or_else(PoisonError::into_inner);
            if guard.backend.is_some() {
                return json!({ "error": "An animation is already in progress." });
            }
            guard.backend = Some(Arc::clone(&backend));
        }
        let outcome = self.run_inner(request, spoken, &backend);
        set_status("");
        {
            let mut guard = self.state.lock().unwrap_or_else(PoisonError::into_inner);
            guard.backend = None;
            guard.generating = false;
        }
        match outcome {
            Ok(value) => value,
            Err(err) => {
                let message = if backend.is_cancelled() {
                    ManimError::Cancelled.to_string()
                } else {
                    err.to_string()
                };
                json!({ "error": message })
            }
        }
    }

    fn run_inner(
        &self,
        request: &str,
        spoken: bool,
        backend: &LocalManimBackend,
    ) -> Result<Value, ManimError> {
        backend.prepare(|| set_status("Installing the Animations engine (~200 MB)..."))?;
        set_status("Writing the animation...");
        let mut scene = self.generate(request, None, backend)?;
        set_status("Rendering the animation...");
        let video = match backend.render(&scene.code) {
            Ok(path) => path,
            Err(first_err) => {
                backend.check_cancelled()?;
                set_status("Simplifying the animation and trying again...");
                let feedback = format!(
                    "The previous scene failed: {first_err}\nSimplify the scene and return the entire corrected JSON.\nPrevious code:\n{}",
                    scene.code
                );
                scene = self.generate(request, Some(&feedback), backend)?;
                backend.render(&scene.code)?
            }
        };
        backend.check_cancelled()?;
        let video_str = video.to_string_lossy().into_owned();
        if spoken {
            Ok(json!({
                "ok": true,
                "title": scene.title,
                "video": video_str,
                "overlay_played": false,
                "summary": scene.narration.join(" ")
            }))
        } else {
            Ok(json!({
                "ok": true,
                "title": scene.title,
                "video": video_str,
                "overlay_played": false,
                "message": "Animation rendered. Desktop video overlay playback is not wired in the cross-platform host yet.",
                "lines": scene.narration
            }))
        }
    }

    fn generate(
        &self,
        request: &str,
        feedback: Option<&str>,
        backend: &LocalManimBackend,
    ) -> Result<ManimSceneSpec, ManimError> {
        {
            let mut guard = self.state.lock().unwrap_or_else(PoisonError::into_inner);
            backend.check_cancelled()?;
            guard.generating = true;
        }
        let mut prompt = format!(
            "Create a clear, memorable GPU-rendered ManimGL animation explaining:\n{request}"
        );
        if let Some(note) = feedback {
            prompt.push_str("\n\n");
            prompt.push_str(note);
        }
        let reply = HostClient.call_value(&json!({
            "op": "generate",
            "body": {
                "systemInstruction": { "parts": [{ "text": spec::SYSTEM_PROMPT }] },
                "contents": [{ "role": "user", "parts": [{ "text": prompt }] }],
                "generationConfig": {
                    "responseMimeType": "application/json",
                    "thinkingConfig": { "thinkingLevel": "LOW" }
                }
            }
        }));
        {
            let mut guard = self.state.lock().unwrap_or_else(PoisonError::into_inner);
            guard.generating = false;
        }
        backend.check_cancelled()?;
        if let Some(message) = reply.get("error").and_then(Value::as_str) {
            return Err(ManimError::Failed(message.to_owned()));
        }
        let parts = reply
            .pointer("/turn/parts")
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();
        let text: String = parts
            .iter()
            .filter(|part| !arg_bool(part, "thought"))
            .filter_map(|part| part.get("text").and_then(Value::as_str))
            .collect();
        ManimSceneSpec::parse(&text, request)
    }
}

fn set_status(text: &str) {
    let _reply = HostClient.call_value(&json!({ "op": "status", "text": text }));
}

impl Plugin for AnimationsPlugin {
    fn describe(&self, _friday_version: u32) -> DescribeReply {
        DescribeReply {
            tools: vec![ToolSpec {
                name: "animations_animate".to_owned(),
                description: Some("Render and play a transparent Manim animation over the desktop, with math, graphs, algorithms, physics, or animated visual proofs. First use sets up the local engine (~200 MB).".to_owned()),
                parameters: Some(json!({
                    "type": "object",
                    "properties": {
                        "request": {
                            "type": "string",
                            "description": "What to animate and explain, in the user's words"
                        }
                    },
                    "required": ["request"]
                })),
                narrates: true,
                voice: false,
            }],
            instructions: Some(INSTRUCTIONS.to_owned()),
            tick: None,
            uses: vec!["model".to_owned()],
        }
    }

    fn call(&self, tool: &str, arguments: Value, spoken: bool) -> Value {
        if tool != "animations_animate" {
            return json!({ "error": "Unknown Animations request." });
        }
        self.run(arg_str(&arguments, "request"), spoken)
    }

    fn stop(&self, _reason: &str) -> Value {
        let should_cancel_model = {
            let guard = self.state.lock().unwrap_or_else(PoisonError::into_inner);
            if let Some(backend) = &guard.backend {
                backend.cancel();
            }
            guard.generating
        };
        if should_cancel_model {
            let _cancel = HostClient.call_value(&json!({ "op": "cancel" }));
        }
        json!({})
    }

    fn unload(&self) -> Value {
        self.stop("unload")
    }
}

pub use spec::{ManimSceneSpec as ParsedSceneSpec, clean_error};

export_plugin!(AnimationsPlugin, AnimationsPlugin::new);
