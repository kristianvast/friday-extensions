use friday_plugin_abi::{DescribeReply, ToolSpec};
use serde_json::json;

const INSTRUCTIONS: &str = "Use pokey_* tools when the user wants to turn on or off the Pokey tapping cursor, switch pointer styles (hand, paw, middle, arrow, friday), adjust mood, size, color, sound, or tap flashes, toggle Presentation Mode, or trigger a playful poke on screen.";

pub(crate) fn describe_reply() -> DescribeReply {
    DescribeReply {
        tools: vec![
            ToolSpec {
                name: "pokey_toggle".to_owned(),
                description: Some(
                    "Turn the Pokey tapping cursor on or off, or toggle Presentation Mode (clicks tap the pointer without clicking underneath while keyboard stays live)."
                        .to_owned(),
                ),
                parameters: Some(json!({
                    "type": "object",
                    "properties": {
                        "enabled": { "type": "boolean", "description": "Turn Pokey on (true) or off (false). Omit to toggle." },
                        "presentation_mode": { "type": "boolean", "description": "Turn Presentation Mode on or off." }
                    }
                })),
                narrates: false,
                voice: false,
            },
            ToolSpec {
                name: "pokey_configure".to_owned(),
                description: Some(
                    "Customize Pokey's pointer style, color, size, mood, tap flashes, tap sound, volume, mute, or hotkeys."
                        .to_owned(),
                ),
                parameters: Some(json!({
                    "type": "object",
                    "properties": {
                        "style": { "type": "string", "description": "Pointer style: hand, paw, middle, arrow, or friday" },
                        "color": { "type": "string", "description": "Hex color (#RRGGBB) or preset: peach, warm, tan, brown, espresso, mint, pink, white, black, gold" },
                        "size": { "type": "string", "description": "Size preset (shy, normal, large, loud) or numeric multiplier 0.5-2.5" },
                        "mood": { "type": "string", "description": "Mood preset (shy, polite, playful, chaotic, in_your_face) or numeric 0.0-1.0" },
                        "flashes": { "type": "boolean", "description": "Enable or disable comic tap flashes" },
                        "sound": { "type": "string", "description": "Built-in sound (none, knock, tap, pop, slap, boop) or path to a custom audio file" },
                        "volume": { "type": "number", "description": "Tap sound volume from 0.0 to 1.0" },
                        "muted": { "type": "boolean", "description": "Mute or unmute tap sounds" },
                        "hotkey": { "type": "string", "description": "Global toggle shortcut, e.g. ctrl+option+p" },
                        "presentation_hotkey": { "type": "string", "description": "Presentation Mode shortcut, e.g. ctrl+option+t" }
                    }
                })),
                narrates: false,
                voice: false,
            },
            ToolSpec {
                name: "pokey_poke".to_owned(),
                description: Some(
                    "Trigger one or more animated pointer taps/pokes right now with optional intensity (gentle, medium, strong, jab, mega) and count (1-6)."
                        .to_owned(),
                ),
                parameters: Some(json!({
                    "type": "object",
                    "properties": {
                        "intensity": { "type": "string", "description": "Optional tap level: gentle, medium, strong, jab, mega" },
                        "count": { "type": "integer", "description": "Number of rapid pokes (1 to 6)" },
                        "x": { "type": "number", "description": "Optional screen X coordinate" },
                        "y": { "type": "number", "description": "Optional screen Y coordinate" }
                    }
                })),
                narrates: false,
                voice: false,
            },
            ToolSpec {
                name: "pokey_status".to_owned(),
                description: Some(
                    "Read Pokey's current enabled state, Presentation Mode, active style, mood, size, color, sound, hotkeys, and available presets."
                        .to_owned(),
                ),
                parameters: Some(json!({ "type": "object", "properties": {} })),
                narrates: false,
                voice: false,
            },
        ],
        instructions: Some(INSTRUCTIONS.to_owned()),
        tick: None,
        uses: Vec::new(),
    }
}
