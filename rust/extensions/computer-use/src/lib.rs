mod drive;
mod prompt;
mod step;
mod vision;

use friday_ext_common::arg_str;
use friday_plugin_abi::{DescribeReply, Plugin, ToolSpec, export_plugin};
use serde_json::{Value, json};

use crate::drive::Driver;

const INSTRUCTIONS: &str = "Anything that acts on the screen, from one click to a job with several steps, opening an app or a page included: call computer_use_drive with the goal in the user's words and every detail they gave, and nothing they did not ask for. By voice it starts at once: say a brief 2 to 4 word intro and stop; its progress shows on screen and you speak the result when it arrives, without calling other tools. In text chat use it for a job with several steps on screen; a card asks the user first.";

#[derive(Debug, Default)]
pub struct ComputerUsePlugin {
    driver: Driver,
}

impl ComputerUsePlugin {
    pub fn new() -> Self {
        Self {
            driver: Driver::new(),
        }
    }
}

impl Plugin for ComputerUsePlugin {
    fn describe(&self, _friday_version: u32) -> DescribeReply {
        DescribeReply {
            tools: vec![ToolSpec {
                name: "computer_use_drive".to_owned(),
                description: Some("Hand an action on the screen to the driver: clicking, typing, shortcuts, scrolling, opening apps or pages, or a job with several steps. It holds the mouse and keyboard while it works and reports back.".to_owned()),
                parameters: Some(json!({
                    "type": "object",
                    "properties": {
                        "goal": {
                            "type": "string",
                            "description": "What to do, in the user's words, with every detail they gave"
                        }
                    },
                    "required": ["goal"]
                })),
                narrates: true,
                voice: false,
            }],
            instructions: Some(INSTRUCTIONS.to_owned()),
            tick: None,
            uses: vec![
                "screen".to_owned(),
                "input".to_owned(),
                "model".to_owned(),
                "voice".to_owned(),
            ],
        }
    }

    fn call(&self, tool: &str, arguments: Value, spoken: bool) -> Value {
        if tool != "computer_use_drive" {
            return json!({ "error": "unknown tool" });
        }
        self.driver.run(arg_str(&arguments, "goal"), spoken)
    }

    fn stop(&self, reason: &str) -> Value {
        let resolved = if reason.is_empty() {
            "Friday stopped it"
        } else {
            reason
        };
        self.driver.stop(resolved);
        json!({})
    }

    fn unload(&self) -> Value {
        self.driver.stop("Computer Use was unloaded");
        json!({})
    }
}

export_plugin!(ComputerUsePlugin, ComputerUsePlugin::new);
