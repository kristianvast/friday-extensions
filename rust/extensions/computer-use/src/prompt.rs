use serde_json::{Map, Value, json};

#[cfg(target_os = "macos")]
const BASE_INSTRUCTION: &str = "\
You drive this Mac for its user toward one goal, one action at a time. After every action you get a fresh screenshot; act only on what it shows.
Coordinates run from 0 to 1000 from the left and the top of the screenshot. Aim at the middle of the control.
This is macOS. In hotkey use the names cmd, ctrl, option, shift, return, escape, tab, space, delete, up, down, left, right and single letters.
Before clicking a small or crowded target such as a tab, a toolbar icon or a menu row, call zoom on its area and read the enlarged picture.
Before typing, check that the right window and the right field have focus. Click the field first when you are not sure.
After each action, check on the new screenshot that it did what you meant. Never repeat an action that changed nothing: try another way.
Stop and call finish with reached false when a dialog asks for a decision, a password or a payment, or when the goal needs a choice only the user can make.
Do not send messages, delete things or buy anything unless the goal says so in those words.
With each group of actions, write one short sentence of at most eight words, in the language of the goal, saying what you are doing; it is read aloud to the user.
Call finish as soon as the goal is reached.";

#[cfg(target_os = "windows")]
const BASE_INSTRUCTION: &str = "\
You drive this Windows PC for its user toward one goal, one action at a time. After every action you get a fresh screenshot; act only on what it shows.
Coordinates run from 0 to 1000 from the left and the top of the screenshot. Aim at the middle of the control.
This is Windows. In hotkey use the names ctrl, alt, shift, win, return, escape, tab, space, backspace, delete, up, down, left, right and single letters.
Before clicking a small or crowded target such as a tab, a toolbar icon or a menu row, call zoom on its area and read the enlarged picture.
Before typing, check that the right window and the right field have focus. Click the field first when you are not sure.
After each action, check on the new screenshot that it did what you meant. Never repeat an action that changed nothing: try another way.
Stop and call finish with reached false when a dialog asks for a decision, a password or a payment, or when the goal needs a choice only the user can make.
Do not send messages, delete things or buy anything unless the goal says so in those words.
With each group of actions, write one short sentence of at most eight words, in the language of the goal, saying what you are doing; it is read aloud to the user.
Call finish as soon as the goal is reached.";

#[cfg(not(any(target_os = "macos", target_os = "windows")))]
const BASE_INSTRUCTION: &str = "\
You drive this Linux desktop for its user toward one goal, one action at a time. After every action you get a fresh screenshot; act only on what it shows.
Coordinates run from 0 to 1000 from the left and the top of the screenshot. Aim at the middle of the control.
This is Linux. In hotkey use the names ctrl, alt, shift, super, return, escape, tab, space, backspace, delete, up, down, left, right and single letters.
Before clicking a small or crowded target such as a tab, a toolbar icon or a menu row, call zoom on its area and read the enlarged picture.
Before typing, check that the right window and the right field have focus. Click the field first when you are not sure.
After each action, check on the new screenshot that it did what you meant. Never repeat an action that changed nothing: try another way.
Stop and call finish with reached false when a dialog asks for a decision, a password or a payment, or when the goal needs a choice only the user can make.
Do not send messages, delete things or buy anything unless the goal says so in those words.
With each group of actions, write one short sentence of at most eight words, in the language of the goal, saying what you are doing; it is read aloud to the user.
Call finish as soon as the goal is reached.";

pub(crate) fn instruction(open_ai: bool) -> String {
    if !open_ai {
        return BASE_INSTRUCTION.to_owned();
    }
    BASE_INSTRUCTION.replace(
        "Coordinates run from 0 to 1000 from the left and the top of the screenshot.",
        "Coordinates are pixels of the latest full screenshot, counted from its top-left corner; its size is given with it. Zoom takes the same pixel coordinates.",
    )
}

pub(crate) fn tools_json(open_ai: bool) -> Value {
    let extra = extra_tools();
    if open_ai {
        let mut all = action_declarations();
        all.extend(extra);
        json!([{ "functionDeclarations": all }])
    } else {
        json!([
            { "computerUse": { "environment": "ENVIRONMENT_DESKTOP" } },
            { "functionDeclarations": extra }
        ])
    }
}

pub(crate) fn normalize_openai_args(arguments: &Value, width: u32, height: u32) -> Value {
    let Some(map) = arguments.as_object() else {
        return arguments.clone();
    };
    let w = f64::from(width.max(1));
    let h = f64::from(height.max(1));
    let mut out = map.clone();
    for (key, value) in map {
        let Some(num) = value.as_f64() else {
            continue;
        };
        match key.as_str() {
            "x" | "start_x" | "end_x" | "x1" | "x2" => {
                out.insert(key.clone(), json!(num / w * 1000.0));
            }
            "y" | "start_y" | "end_y" | "y1" | "y2" => {
                out.insert(key.clone(), json!(num / h * 1000.0));
            }
            _ => {}
        }
    }
    Value::Object(out)
}

pub(crate) fn forget_old_pictures(contents: &mut [Value], keep: usize) {
    let mut kept = 0usize;
    for entry in contents.iter_mut().rev() {
        let Some(parts) = entry.get_mut("parts").and_then(Value::as_array_mut) else {
            continue;
        };
        let has_picture = parts.iter().any(|part| {
            part.get("inlineData").is_some()
                || part
                    .get("functionResponse")
                    .and_then(|resp| resp.get("parts"))
                    .is_some()
        });
        if !has_picture {
            continue;
        }
        kept = kept.saturating_add(1);
        if kept <= keep {
            continue;
        }
        parts.retain(|part| part.get("inlineData").is_none());
        for part in parts.iter_mut() {
            if let Some(resp) = part
                .get_mut("functionResponse")
                .and_then(Value::as_object_mut)
            {
                resp.remove("parts");
            }
        }
    }
}

fn action_decl(
    name: &str,
    description: &str,
    mut props: Map<String, Value>,
    required: &[&str],
) -> Value {
    props.insert(
        "intent".to_owned(),
        json!({ "type": "STRING", "description": "A few words on what this action is for" }),
    );
    json!({
        "name": name,
        "description": description,
        "parameters": {
            "type": "OBJECT",
            "properties": Value::Object(props),
            "required": required
        }
    })
}

fn point_props() -> Map<String, Value> {
    let mut props = Map::new();
    props.insert(
        "x".to_owned(),
        json!({ "type": "NUMBER", "description": "Pixels from the left edge of the screenshot" }),
    );
    props.insert(
        "y".to_owned(),
        json!({ "type": "NUMBER", "description": "Pixels from the top edge of the screenshot" }),
    );
    props
}

fn action_declarations() -> Vec<Value> {
    let mut drag = Map::new();
    for key in ["start_x", "start_y", "end_x", "end_y"] {
        drag.insert(key.to_owned(), json!({ "type": "NUMBER" }));
    }
    let mut type_props = Map::new();
    type_props.insert("text".to_owned(), json!({ "type": "STRING" }));
    type_props.insert(
        "press_enter".to_owned(),
        json!({ "type": "BOOLEAN", "description": "Press return after typing" }),
    );
    let mut hotkey_props = Map::new();
    hotkey_props.insert(
        "keys".to_owned(),
        json!({ "type": "ARRAY", "items": { "type": "STRING" } }),
    );
    let mut scroll_props = point_props();
    scroll_props.insert(
        "direction".to_owned(),
        json!({ "type": "STRING", "enum": ["up", "down", "left", "right"] }),
    );
    scroll_props.insert(
        "magnitude_in_wheel_clicks".to_owned(),
        json!({ "type": "NUMBER" }),
    );
    let mut wait_props = Map::new();
    wait_props.insert("seconds".to_owned(), json!({ "type": "NUMBER" }));

    vec![
        action_decl("click", "Left-click a point.", point_props(), &["x", "y"]),
        action_decl(
            "double_click",
            "Double-click a point.",
            point_props(),
            &["x", "y"],
        ),
        action_decl(
            "right_click",
            "Right-click a point.",
            point_props(),
            &["x", "y"],
        ),
        action_decl(
            "move",
            "Move the pointer to a point without clicking.",
            point_props(),
            &["x", "y"],
        ),
        action_decl(
            "drag_and_drop",
            "Drag from one point to another.",
            drag,
            &["start_x", "start_y", "end_x", "end_y"],
        ),
        action_decl(
            "type",
            "Type text into the focused field.",
            type_props,
            &["text"],
        ),
        action_decl(
            "hotkey",
            "Press a key or key combination, for example [\"ctrl\", \"l\"].",
            hotkey_props,
            &["keys"],
        ),
        action_decl(
            "scroll",
            "Scroll at a point.",
            scroll_props,
            &["x", "y", "direction"],
        ),
        action_decl(
            "wait",
            "Wait for the screen to change.",
            wait_props,
            &["seconds"],
        ),
    ]
}

fn extra_tools() -> Vec<Value> {
    vec![
        json!({
            "name": "zoom",
            "description": "Look closer at one part of the screen before acting on a small or crowded target. Returns that region enlarged.",
            "parameters": {
                "type": "OBJECT",
                "properties": {
                    "x1": { "type": "NUMBER" },
                    "y1": { "type": "NUMBER" },
                    "x2": { "type": "NUMBER" },
                    "y2": { "type": "NUMBER" }
                },
                "required": ["x1", "y1", "x2", "y2"]
            }
        }),
        json!({
            "name": "finish",
            "description": "Call when the goal is reached, or when it cannot be reached.",
            "parameters": {
                "type": "OBJECT",
                "properties": {
                    "summary": { "type": "STRING", "description": "One sentence: what you did, or what stopped you" },
                    "reached": { "type": "BOOLEAN" }
                },
                "required": ["summary", "reached"]
            }
        }),
    ]
}
