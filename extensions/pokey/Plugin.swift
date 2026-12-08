import Foundation

typealias JSON = [String: Any]

private let instructions = "Use pokey_* tools when the user wants to turn on or off the Pokey tapping cursor, switch pointer styles (hand, paw, middle, arrow, friday), adjust mood, size, color, sound, or tap flashes, toggle Presentation Mode, or trigger a playful poke on screen."

@_cdecl("friday_plugin")
public func fridayPlugin(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let input = (try? JSONSerialization.jsonObject(with: Data(String(cString: request).utf8))) as? JSON ?? [:]
    let args = input["arguments"] as? JSON ?? [:]
    let reply: JSON

    switch input["op"] as? String {
    case "describe":
        reply = [
            "instructions": instructions,
            "tools": [
                [
                    "name": "pokey_toggle",
                    "description": "Turn the Pokey tapping cursor on or off, or toggle Presentation Mode (clicks tap the pointer without clicking underneath while keyboard stays live).",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "enabled": ["type": "boolean", "description": "Turn Pokey on (true) or off (false). Omit to toggle."],
                            "presentation_mode": ["type": "boolean", "description": "Turn Presentation Mode on or off."],
                        ],
                    ],
                ],
                [
                    "name": "pokey_configure",
                    "description": "Customize Pokey's pointer style, color, size, mood, tap flashes, tap sound, volume, mute, or hotkeys.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "style": ["type": "string", "description": "Pointer style: hand, paw, middle, arrow, or friday"],
                            "color": ["type": "string", "description": "Hex color (#RRGGBB) or preset: peach, warm, tan, brown, espresso, mint, pink, white, black, gold"],
                            "size": ["type": "string", "description": "Size preset (shy, normal, large, loud) or numeric multiplier 0.5-2.5"],
                            "mood": ["type": "string", "description": "Mood preset (shy, polite, playful, chaotic, in_your_face) or numeric 0.0-1.0"],
                            "flashes": ["type": "boolean", "description": "Enable or disable comic tap flashes"],
                            "sound": ["type": "string", "description": "Built-in sound (none, knock, tap, pop, slap, boop) or path to a custom audio file"],
                            "volume": ["type": "number", "description": "Tap sound volume from 0.0 to 1.0"],
                            "muted": ["type": "boolean", "description": "Mute or unmute tap sounds"],
                            "hotkey": ["type": "string", "description": "Global toggle shortcut, e.g. ctrl+option+p"],
                            "presentation_hotkey": ["type": "string", "description": "Presentation Mode shortcut, e.g. ctrl+option+t"],
                        ],
                    ],
                ],
                [
                    "name": "pokey_poke",
                    "description": "Trigger one or more animated pointer taps/pokes right now with optional intensity (gentle, medium, strong, jab, mega) and count (1-6).",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "intensity": ["type": "string", "description": "Optional tap level: gentle, medium, strong, jab, mega"],
                            "count": ["type": "integer", "description": "Number of rapid pokes (1 to 6)"],
                            "x": ["type": "number", "description": "Optional screen X coordinate"],
                            "y": ["type": "number", "description": "Optional screen Y coordinate"],
                        ],
                    ],
                ],
                [
                    "name": "pokey_status",
                    "description": "Read Pokey's current enabled state, Presentation Mode, active style, mood, size, color, sound, hotkeys, and available presets.",
                    "parameters": ["type": "object", "properties": [:]],
                ],
            ],
        ]
    case "call":
        switch input["tool"] as? String {
        case "pokey_toggle":
            reply = PokeyEngine.shared.toggle(enabled: args["enabled"] as? Bool, presentationMode: args["presentation_mode"] as? Bool)
        case "pokey_configure":
            reply = PokeyEngine.shared.configure(args)
        case "pokey_poke":
            reply = PokeyEngine.shared.poke(args)
        case "pokey_status":
            reply = PokeyEngine.shared.status()
        default:
            reply = ["error": "Unknown pokey tool."]
        }
    case "load":
        reply = [:]
    case "unload", "stop":
        PokeyEngine.shared.unload()
        reply = [:]
    default:
        reply = ["error": "Unknown op."]
    }

    let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}
