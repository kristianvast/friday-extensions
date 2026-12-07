use std::sync::{Mutex, PoisonError};
use std::time::{Duration, Instant};

use friday_ext_common::arg_bool;
use friday_plugin_abi::HostClient;
use serde_json::{Value, json};

use crate::prompt::forget_old_pictures;
use crate::step::{CallStep, StepContext, execute_call, log_line, request_turn};
use crate::vision::{capture_jpeg, inline_jpeg, jpeg_dimensions};

const MAX_STEPS: usize = 40;
const MAX_SECONDS: Duration = Duration::from_secs(300);

#[derive(Debug, Default)]
struct DriveState {
    driving: bool,
    stopped: Option<String>,
}

#[derive(Debug, Default)]
pub(crate) struct Driver {
    state: Mutex<DriveState>,
}

struct LoopOutcome {
    actions: u32,
    summary: String,
    reached: bool,
    ended: Option<String>,
}

impl Driver {
    pub(crate) fn new() -> Self {
        Self::default()
    }

    pub(crate) fn stop(&self, reason: &str) {
        let should_cancel = {
            let mut guard = self.state.lock().unwrap_or_else(PoisonError::into_inner);
            if guard.driving && guard.stopped.is_none() {
                guard.stopped = Some(reason.to_owned());
                true
            } else {
                false
            }
        };
        if should_cancel {
            let _cancel = HostClient.call_value(&json!({ "op": "cancel" }));
            log_line(&format!("stopping: {reason}"));
        }
    }

    pub(crate) fn run(&self, wanted: &str, spoken: bool) -> Value {
        let goal = wanted.trim();
        if goal.is_empty() {
            return json!({ "error": "Say what you would do in the goal." });
        }
        {
            let mut guard = self.state.lock().unwrap_or_else(PoisonError::into_inner);
            if guard.driving {
                return json!({ "error": "You are already driving." });
            }
            guard.driving = true;
            guard.stopped = None;
        }
        let result = self.run_inner(goal, spoken);
        {
            let mut guard = self.state.lock().unwrap_or_else(PoisonError::into_inner);
            guard.driving = false;
        }
        let _clear = HostClient.call_value(&json!({ "op": "status", "text": "" }));
        result
    }

    fn run_inner(&self, goal: &str, spoken: bool) -> Value {
        let provider = HostClient.call_value(&json!({ "op": "provider" }));
        if !arg_bool(&provider, "available") {
            let message = if arg_bool(&provider, "local") {
                "Screen control is not available in local mode."
            } else {
                "Screen control requires Friday Cloud, an OpenAI key or a Gemini API key in Account settings."
            };
            return json!({ "error": message });
        }
        let practice = std::env::var_os("FRIDAY_PRACTICE_DESK").is_some();
        if !spoken && !practice {
            log_line(&format!("refused without consent card: {goal}"));
            return json!({
                "error": "Interactive consent card is not available on this platform yet; use voice mode or set FRIDAY_PRACTICE_DESK=1 for automated tests."
            });
        }
        self.drive(goal, arg_bool(&provider, "openAI"), spoken)
    }

    fn ending(&self) -> Option<String> {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .stopped
            .clone()
    }

    fn drive(&self, goal: &str, open_ai: bool, spoken: bool) -> Value {
        log_line(&format!("begin: {goal}"));
        let Some(mut shot) = capture_jpeg(1440.0, 0.7) else {
            return json!({ "error": "I can't see the screen right now." });
        };
        let mut size = jpeg_dimensions(&shot);
        let initial_text = if open_ai {
            format!(
                "Goal: {goal}\nThe screenshot is {}x{} pixels.",
                size.0, size.1
            )
        } else {
            format!("Goal: {goal}")
        };
        let mut contents = vec![json!({
            "role": "user",
            "parts": [{ "text": initial_text }, inline_jpeg(&shot)]
        })];

        let began = Instant::now();
        let outcome = self.run_steps(&mut contents, &mut shot, &mut size, open_ai, spoken, began);
        let ended = if outcome.ended.is_none() && outcome.summary.is_empty() {
            Some("the step limit was reached".to_owned())
        } else {
            outcome.ended
        };
        let elapsed = began.elapsed().as_secs();
        log_line(&format!(
            "{} after {} actions, {elapsed} s: {}",
            match &ended {
                None => "finished".to_owned(),
                Some(reason) => format!("ended: {reason}"),
            },
            outcome.actions,
            outcome.summary
        ));
        if let Some(reason) = ended {
            return json!({
                "ok": true,
                "reached": false,
                "actions": outcome.actions,
                "note": format!("You stopped driving because {reason}. The mouse and keyboard are theirs again. Say that in one line and what is left.")
            });
        }
        json!({
            "ok": true,
            "reached": outcome.reached,
            "actions": outcome.actions,
            "summary": outcome.summary,
            "note": "You are done driving. Tell them the result in one line."
        })
    }

    fn run_steps(
        &self,
        contents: &mut Vec<Value>,
        shot: &mut Vec<u8>,
        size: &mut (u32, u32),
        open_ai: bool,
        spoken: bool,
        began: Instant,
    ) -> LoopOutcome {
        let mut actions: u32 = 0;
        let mut summary = String::new();
        let mut reached = false;
        let mut ended: Option<String> = None;

        'steps: for _ in 0..MAX_STEPS {
            if began.elapsed() > MAX_SECONDS {
                ended = Some("it took too long".to_owned());
                break;
            }
            if let Some(reason) = self.ending() {
                ended = Some(reason);
                break;
            }
            let ending_fn = || self.ending();
            let turn = match request_turn(contents, open_ai, &ending_fn) {
                Ok(turn) => turn,
                Err(reason) => {
                    ended = Some(reason);
                    break;
                }
            };
            let parts = turn
                .get("parts")
                .and_then(Value::as_array)
                .cloned()
                .unwrap_or_default();
            let line: String = parts
                .iter()
                .filter(|p| !arg_bool(p, "thought"))
                .filter_map(|p| p.get("text").and_then(Value::as_str))
                .collect::<String>()
                .trim()
                .to_owned();
            let calls: Vec<Value> = parts
                .iter()
                .filter_map(|p| p.get("functionCall").cloned())
                .collect();
            if calls.is_empty() {
                summary = line;
                reached = true;
                break;
            }
            if spoken && !line.is_empty() {
                let _said = HostClient.call_value(&json!({ "op": "say", "text": line }));
            }
            contents.push(turn);

            let mut results = Vec::with_capacity(calls.len());
            let mut last_was_zoom = false;
            for call in &calls {
                let mut ctx = StepContext {
                    open_ai,
                    shot,
                    size,
                    actions: &mut actions,
                };
                match execute_call(call, &ending_fn, &mut ctx) {
                    CallStep::Finish {
                        summary: s,
                        reached: r,
                    } => {
                        summary = s;
                        reached = r;
                        break 'steps;
                    }
                    CallStep::Stopped(reason) => {
                        ended = Some(reason);
                        break 'steps;
                    }
                    CallStep::Response { response, was_zoom } => {
                        last_was_zoom = was_zoom;
                        results.push(response);
                    }
                }
            }
            contents.push(json!({ "role": "user", "parts": results }));
            forget_old_pictures(contents, if last_was_zoom { 2 } else { 1 });
        }

        LoopOutcome {
            actions,
            summary,
            reached,
            ended,
        }
    }
}
