mod cloud;

use friday_ext_common::arg_str;
use friday_plugin_abi::{DescribeReply, HostClient, Plugin, ToolSpec, export_plugin};
use serde_json::{Value, json};

const INSTRUCTIONS: &str = "Use cloud_handoff_start only when the user explicitly asks to run a coding job in the cloud; otherwise hand it off on this Mac. A second Friday on the screen edge brings its questions and results.";

#[derive(Debug, Default)]
pub struct CloudHandoffPlugin;

impl Plugin for CloudHandoffPlugin {
    fn describe(&self, _friday_version: u32) -> DescribeReply {
        DescribeReply {
            tools: vec![ToolSpec {
                name: "cloud_handoff_start".to_owned(),
                description: Some("Start a coding job in a cloud sandbox instead of on this Mac: the project folder is uploaded, the job keeps going when the Mac is off, and changed files come back after each turn. It starts at once: call it only after the user said yes.".to_owned()),
                parameters: Some(json!({
                    "type": "object",
                    "properties": {
                        "goal": {
                            "type": "string",
                            "description": "The whole job in the user's words"
                        },
                        "folder": {
                            "type": "string",
                            "description": "Project folder, absolute or starting with ~"
                        },
                        "agent": {
                            "type": "string",
                            "description": "Agent to run it, empty for the default"
                        }
                    },
                    "required": ["goal", "folder"]
                })),
                narrates: false,
                voice: false,
            }],
            instructions: Some(INSTRUCTIONS.to_owned()),
            tick: None,
            uses: vec!["tasks".to_owned(), "account".to_owned()],
        }
    }

    fn call(&self, tool: &str, arguments: Value, _spoken: bool) -> Value {
        if tool != "cloud_handoff_start" {
            return json!({ "error": "unknown tool" });
        }
        HostClient.call_value(&json!({
            "op": "handoff",
            "runner": "cloud-handoff",
            "goal": arg_str(&arguments, "goal"),
            "folder": arg_str(&arguments, "folder"),
            "agent": arg_str(&arguments, "agent"),
        }))
    }

    fn turn(&self, arguments: &[String], folder: &str) -> Value {
        cloud::turn(arguments, folder)
    }
}

export_plugin!(CloudHandoffPlugin, || CloudHandoffPlugin);
