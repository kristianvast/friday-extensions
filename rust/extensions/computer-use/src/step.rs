use friday_ext_common::{arg_bool, arg_str};
use friday_plugin_abi::HostClient;
use serde_json::{Map, Value, json};

use crate::prompt::normalize_openai_args;
use crate::vision::{capture_jpeg, inline_jpeg, jpeg_dimensions, zoomed};

pub(crate) enum CallStep {
    Finish { summary: String, reached: bool },
    Stopped(String),
    Response { response: Value, was_zoom: bool },
}

pub(crate) struct StepContext<'a> {
    pub(crate) open_ai: bool,
    pub(crate) shot: &'a mut Vec<u8>,
    pub(crate) size: &'a mut (u32, u32),
    pub(crate) actions: &'a mut u32,
}

pub(crate) fn execute_call<F: Fn() -> Option<String>>(
    call: &Value,
    ending: &F,
    ctx: &mut StepContext<'_>,
) -> CallStep {
    let name = arg_str(call, "name");
    let empty = json!({});
    let given = call.get("args").unwrap_or(&empty);
    let arguments = if ctx.open_ai {
        normalize_openai_args(given, ctx.size.0, ctx.size.1)
    } else {
        given.clone()
    };
    if name == "finish" {
        return CallStep::Finish {
            summary: arg_str(&arguments, "summary").to_owned(),
            reached: arg_bool(&arguments, "reached"),
        };
    }
    if let Some(reason) = ending() {
        return CallStep::Stopped(reason);
    }
    let intent = arguments
        .get("intent")
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .unwrap_or(name);
    let _status = HostClient.call_value(&json!({ "op": "status", "text": intent }));
    log_line(&format!("{name} {arguments}"));

    let (mut result_map, picture, was_zoom) = if name == "zoom" {
        match zoomed(&arguments) {
            Some(cropped) => (
                json_object(json!({
                    "status": "ok",
                    "note": "This picture is only the enlarged region. Coordinates you give next are still for the full screenshot."
                })),
                Some(cropped),
                true,
            ),
            None => (
                json_object(json!({
                    "error": "Zoom needs x1, y1, x2, y2 from 0 to 1000, with x2 above x1 and y2 above y1."
                })),
                None,
                true,
            ),
        }
    } else {
        let act_reply = HostClient.call_value(&json!({
            "op": "act",
            "name": name,
            "arguments": arguments
        }));
        *ctx.actions = ctx.actions.saturating_add(1);
        let _settled = HostClient.call_value(&json!({ "op": "settle" }));
        if let Some(reason) = ending() {
            return CallStep::Stopped(reason);
        }
        let Some(fresh) = capture_jpeg(1440.0, 0.7) else {
            return CallStep::Stopped("I couldn't see the screen after that step".to_owned());
        };
        *ctx.size = jpeg_dimensions(&fresh);
        *ctx.shot = fresh;
        (json_object(act_reply), Some(ctx.shot.clone()), false)
    };

    result_map.insert("url".to_owned(), json!("desktop"));
    if ctx.open_ai && !was_zoom {
        result_map.insert(
            "screenshot_size".to_owned(),
            json!(format!("{}x{} pixels", ctx.size.0, ctx.size.1)),
        );
    }
    let mut response = Map::new();
    response.insert("name".to_owned(), json!(name));
    response.insert("response".to_owned(), Value::Object(result_map));
    if let Some(id) = call.get("id") {
        response.insert("id".to_owned(), id.clone());
    }
    if let Some(pic) = picture {
        response.insert("parts".to_owned(), json!([inline_jpeg(&pic)]));
    }
    CallStep::Response {
        response: json!({ "functionResponse": Value::Object(response) }),
        was_zoom,
    }
}

pub(crate) fn request_turn<F: Fn() -> Option<String>>(
    contents: &[Value],
    open_ai: bool,
    ending: &F,
) -> Result<Value, String> {
    let reply = HostClient.call_value(&json!({
        "op": "generate",
        "body": {
            "systemInstruction": { "parts": [{ "text": crate::prompt::instruction(open_ai) }] },
            "contents": contents,
            "tools": crate::prompt::tools_json(open_ai),
            "generationConfig": { "thinkingConfig": { "thinkingLevel": "LOW" } }
        }
    }));
    if let Some(reason) = ending() {
        return Err(reason);
    }
    let Some(turn) = reply.get("turn").cloned() else {
        return Err(reply
            .get("error")
            .and_then(Value::as_str)
            .unwrap_or("no answer came back")
            .to_owned());
    };
    let has_parts = turn
        .get("parts")
        .and_then(Value::as_array)
        .is_some_and(|p| !p.is_empty());
    if !has_parts {
        return Err("no answer came back".to_owned());
    }
    Ok(turn)
}

pub(crate) fn log_line(text: &str) {
    let _logged =
        HostClient.call_value(&json!({ "op": "log", "text": format!("computer use: {text}") }));
}

fn json_object(value: Value) -> Map<String, Value> {
    match value {
        Value::Object(map) => map,
        _ => Map::new(),
    }
}
