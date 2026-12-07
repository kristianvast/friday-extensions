use std::time::Duration;

use friday_ext_common::http::build_client_with_env_proxy;
use friday_plugin_abi::{DescribeReply, HostClient, Plugin, ToolSpec, export_plugin};
use serde_json::{Value, json};
use url::Url;

const INSTRUCTIONS: &str = "When the user wants to text Friday from their phone or connect iMessage, call text_friday_connect and tell them exactly which code to text to which address, and that it works for 10 minutes. Texting STOP to Friday disconnects.";
const MEMORY_TOOLS: &[&str] = &[
    "friday_core_memory",
    "friday_recall",
    "friday_remember",
    "friday_today",
    "friday_snapshots",
    "friday_chronicle",
];

#[derive(Debug, Default)]
pub struct TextFridayPlugin;

impl Plugin for TextFridayPlugin {
    fn describe(&self, _friday_version: u32) -> DescribeReply {
        DescribeReply {
            tools: vec![ToolSpec {
                name: "text_friday_connect".to_owned(),
                description: Some("Connect the user's phone to Friday over iMessage: returns a one-time code and the address to text it to. Their memory comes along when Cloud context is on.".to_owned()),
                parameters: Some(json!({
                    "type": "object",
                    "properties": {}
                })),
                narrates: false,
                voice: false,
            }],
            instructions: Some(INSTRUCTIONS.to_owned()),
            tick: None,
            uses: vec!["account".to_owned()],
        }
    }

    fn call(&self, tool: &str, _arguments: Value, _spoken: bool) -> Value {
        if tool != "text_friday_connect" {
            return json!({ "error": "unknown tool" });
        }
        connect()
    }
}

fn connect() -> Value {
    let account = HostClient.call_value(&json!({ "op": "account" }));
    let Some(gateway_raw) = account.get("gateway").and_then(Value::as_str) else {
        let message = account
            .get("error")
            .and_then(Value::as_str)
            .unwrap_or("Sign in to Friday Cloud first.");
        return json!({ "error": message });
    };
    let Some(token) = account.get("token").and_then(Value::as_str) else {
        let message = account
            .get("error")
            .and_then(Value::as_str)
            .unwrap_or("Sign in to Friday Cloud first.");
        return json!({ "error": message });
    };
    let Ok(gateway) = Url::parse(gateway_raw) else {
        return json!({ "error": "Sign in to Friday Cloud first." });
    };
    let client = match build_client_with_env_proxy(Duration::from_secs(30)) {
        Ok(client) => client,
        Err(error) => return json!({ "error": error }),
    };

    let mut context_token = String::new();
    if let Some(host) = gateway.host_str()
        && let Some(suffix) = host.strip_prefix("gateway.")
    {
        let mut ctx_url = gateway.clone();
        if ctx_url.set_host(Some(&format!("context.{suffix}"))).is_ok()
            && let Some(url) = append_segments(ctx_url, &["v1", "context", "tokens"])
        {
            let (_, minted) = post_json(
                &client,
                url,
                token,
                &json!({
                    "name": "Text Friday",
                    "tools": MEMORY_TOOLS,
                    "write": true,
                    "days": 365
                }),
            );
            if let Some(tok) = minted.get("token").and_then(Value::as_str) {
                tok.clone_into(&mut context_token);
            }
        }
    }

    let Some(link_url) = append_segments(gateway, &["v1", "imessage", "link"]) else {
        return json!({ "error": "Invalid Friday Cloud gateway URL." });
    };
    let (status, linked) = post_json(
        &client,
        link_url,
        token,
        &json!({ "context": context_token }),
    );
    let code = linked.get("code").and_then(Value::as_str);
    let address = linked.get("address").and_then(Value::as_str);
    let (Some(code), Some(address)) = (code, address) else {
        let fallback = format!("Texting Friday is not available right now ({status}).");
        return json!({ "error": extract_error(&linked, &fallback) });
    };
    if status != 200 {
        let fallback = format!("Texting Friday is not available right now ({status}).");
        return json!({ "error": extract_error(&linked, &fallback) });
    }
    let has_memory = !context_token.is_empty();
    let suffix = if has_memory {
        ""
    } else {
        " Turn on Cloud context first if you want Friday to remember you there."
    };
    json!({
        "code": code,
        "address": address,
        "memory": has_memory,
        "note": format!("Text {code} to {address} from your phone within 10 minutes.{suffix}")
    })
}

fn append_segments(mut url: Url, parts: &[&str]) -> Option<Url> {
    {
        let mut segments = url.path_segments_mut().ok()?;
        segments.pop_if_empty();
        for part in parts {
            segments.push(part);
        }
    }
    Some(url)
}

fn post_json(
    client: &reqwest::blocking::Client,
    url: Url,
    token: &str,
    body: &Value,
) -> (u16, Value) {
    match client.post(url).bearer_auth(token).json(body).send() {
        Ok(resp) => {
            let status = resp.status().as_u16();
            let parsed = resp.json::<Value>().unwrap_or_else(|_| json!({}));
            (status, parsed)
        }
        Err(_) => (0, json!({})),
    }
}

fn extract_error<'a>(body: &'a Value, fallback: &'a str) -> &'a str {
    body.pointer("/error/message")
        .and_then(Value::as_str)
        .or_else(|| body.get("error").and_then(Value::as_str))
        .unwrap_or(fallback)
}

export_plugin!(TextFridayPlugin, || TextFridayPlugin);
