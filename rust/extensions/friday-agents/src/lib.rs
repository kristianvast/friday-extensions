use friday_ext_common::arg_str;
use friday_plugin_abi::{DescribeReply, HostClient, Plugin, ToolSpec, export_plugin};
use serde_json::{Value, json};

const INSTRUCTIONS: &str = "Jobs you handed off to Friday Agents: when the user asks how one is going, what it turned in or what it asks, call friday_agents_tasks (with an id to read its latest messages) and tell them in plain words. Send their follow-up with friday_agents_reply. Answer its question with friday_agents_answer only with what the user says, never on your own; read the question and its options to them first.";

#[derive(Debug, Default)]
pub struct FridayAgentsPlugin;

impl Plugin for FridayAgentsPlugin {
    fn describe(&self, _friday_version: u32) -> DescribeReply {
        DescribeReply {
            tools: vec![
                ToolSpec {
                    name: "friday_agents_tasks".to_owned(),
                    description: Some("The jobs handed off to Friday Agents: title, project, stage (working, question, result, problem), what was last asked, the summary of what it turned in, and open questions with their options. Give an id to also read that job's latest messages.".to_owned()),
                    parameters: Some(json!({
                        "type": "object",
                        "properties": {
                            "id": {
                                "type": "string",
                                "description": "A job id from the list, to read its latest messages"
                            }
                        }
                    })),
                    narrates: false,
                    voice: true,
                },
                ToolSpec {
                    name: "friday_agents_reply".to_owned(),
                    description: Some("Send the user's follow-up to a handed-off job: it steers a job that is working, or starts the next turn after a result or a problem.".to_owned()),
                    parameters: Some(json!({
                        "type": "object",
                        "properties": {
                            "id": {
                                "type": "string",
                                "description": "Job id from friday_agents_tasks"
                            },
                            "text": {
                                "type": "string",
                                "description": "The follow-up in the user's words"
                            }
                        },
                        "required": ["id", "text"]
                    })),
                    narrates: false,
                    voice: true,
                },
                ToolSpec {
                    name: "friday_agents_answer".to_owned(),
                    description: Some("Answer a handed-off job's open question with what the user said: picked option labels, or their own words.".to_owned()),
                    parameters: Some(json!({
                        "type": "object",
                        "properties": {
                            "id": {
                                "type": "string",
                                "description": "Job id from friday_agents_tasks"
                            },
                            "answers": {
                                "type": "array",
                                "items": {
                                    "type": "object",
                                    "properties": {
                                        "question_id": {
                                            "type": "string",
                                            "description": "Question id; leave empty when there is one question"
                                        },
                                        "selected": {
                                            "type": "array",
                                            "items": { "type": "string" },
                                            "description": "Option labels the user picked"
                                        },
                                        "text": {
                                            "type": "string",
                                            "description": "The user's own words, when no option fits"
                                        }
                                    }
                                }
                            }
                        },
                        "required": ["id", "answers"]
                    })),
                    narrates: false,
                    voice: true,
                },
            ],
            instructions: Some(INSTRUCTIONS.to_owned()),
            tick: None,
            uses: vec!["tasks".to_owned()],
        }
    }

    fn call(&self, tool: &str, arguments: Value, _spoken: bool) -> Value {
        let id = arg_str(&arguments, "id");
        match tool {
            "friday_agents_tasks" => {
                if id.is_empty() {
                    HostClient.call_value(&json!({ "op": "tasks" }))
                } else {
                    HostClient.call_value(&json!({ "op": "read", "id": id, "limit": 8 }))
                }
            }
            "friday_agents_reply" => HostClient.call_value(&json!({
                "op": "reply",
                "id": id,
                "text": arg_str(&arguments, "text")
            })),
            "friday_agents_answer" => {
                let answers = arguments
                    .get("answers")
                    .and_then(Value::as_array)
                    .cloned()
                    .unwrap_or_default();
                HostClient.call_value(&json!({
                    "op": "answer",
                    "id": id,
                    "answers": answers
                }))
            }
            _ => json!({ "error": "unknown tool" }),
        }
    }
}

export_plugin!(FridayAgentsPlugin, || FridayAgentsPlugin);
