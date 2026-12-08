import Foundation

private let notchWidgetInstructions = "When the user wants to control or configure Friday Notch Dynamic Island features in Friday's notch — expanding or closing the notch card (Now Playing, Calendar, or Duo), playing/pausing/skipping/seeking music, adjusting or previewing Volume/Brightness/Keyboard Backlight notch HUDs, toggling live waveform, Focus badge, Battery/AirPods/Lock alerts, or checking/joining upcoming Calendar meetings — call the notch_* tools."

@_cdecl("friday_plugin_host")
public func fridayPluginHost(_ callback: @escaping HostCallback) {
    NotchWidgetEngine.shared.registerHost(callback)
}

@_cdecl("friday_plugin")
public func fridayPlugin(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let input = (try? JSONSerialization.jsonObject(with: Data(String(cString: request).utf8))) as? [String: Any] ?? [:]
    let args = input["arguments"] as? [String: Any] ?? [:]
    let reply: [String: Any]

    switch input["op"] as? String {
    case "describe":
        reply = [
            "uses": ["notch"],
            "instructions": notchWidgetInstructions,
            "tools": [
                [
                    "name": "notch_status",
                    "description": "Inspect Friday Notch's current notch state, settings, Now Playing track, Focus mode, Battery, Calendar events, and permissions.",
                    "parameters": ["type": "object", "properties": [:]],
                ],
                [
                    "name": "notch_configure",
                    "description": "Configure Friday Notch Dynamic Island settings in Friday's notch (enable/disable, Now Playing, live waveform style, HUD replacement & bar style, Battery/AirPods/Focus/Lock alerts, Calendar, Duo/Now Playing/Calendar expanded mode, swipe gestures, haptics, sounds).",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "enabled": ["type": "boolean", "description": "Enable or disable Friday Notch in Friday's notch."],
                            "now_playing_enabled": ["type": "boolean", "description": "Show Now Playing in the notch."],
                            "live_waveform": ["type": "boolean", "description": "Enable live audio waveform."],
                            "waveform_style": ["type": "string", "description": "Waveform color style: artwork, color, mono, or gradient."],
                            "hud_enabled": ["type": "boolean", "description": "Replace macOS Volume, Brightness, and Keyboard Backlight HUDs with notch bars."],
                            "hud_progress_style": ["type": "string", "description": "HUD bar style: stylized, accent, white, or decibel."],
                            "hud_show_percentage": ["type": "boolean", "description": "Show numeric percentage on HUD bars."],
                            "battery_alerts": ["type": "boolean", "description": "Show charging, low battery, and low power mode alerts."],
                            "low_battery_threshold": ["type": "integer", "description": "Low battery alert percentage (5-50)."],
                            "bluetooth_alerts": ["type": "boolean", "description": "Show AirPods and Bluetooth headphone connection alerts."],
                            "focus_enabled": ["type": "boolean", "description": "Show Focus mode badge and notifications."],
                            "focus_replaces_waveform": ["type": "boolean", "description": "Replace compact waveform with Focus icon while Focus is active."],
                            "lock_alerts": ["type": "boolean", "description": "Show unlock alert and play lock/unlock chimes."],
                            "lock_sounds": ["type": "boolean", "description": "Play crisp lock/unlock chimes."],
                            "calendar_enabled": ["type": "boolean", "description": "Show Calendar events and upcoming meeting peeks."],
                            "calendar_peek_minutes": ["type": "integer", "description": "Minutes before an event to show a quick peek (1-30)."],
                            "expanded_mode": ["type": "string", "description": "Default expanded notch layout: duo, nowPlaying, or calendar."],
                            "expand_on_hover": ["type": "boolean", "description": "Auto-expand Friday Notch when hovering the notch."],
                            "swipe_gestures": ["type": "boolean", "description": "Enable trackpad swipe gestures on the notch."],
                            "haptics": ["type": "boolean", "description": "Enable trackpad haptics."],
                            "sounds": ["type": "boolean", "description": "Enable subtle chimes for Friday Notch alerts."],
                            "hide_in_fullscreen": ["type": "boolean", "description": "Hide Friday Notch notch overlay while in fullscreen apps."],
                            "open_accessibility_settings": ["type": "boolean", "description": "Open macOS Accessibility settings for HUD key interception."],
                            "request_calendar": ["type": "boolean", "description": "Request macOS Calendar access."],
                        ],
                    ],
                ],
                [
                    "name": "notch_media",
                    "description": "Control currently playing media in the notch (play, pause, toggle, next, previous, seek, shuffle, repeat, open_app).",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "action": ["type": "string", "description": "One of: play, pause, toggle, next, previous, seek, shuffle, repeat, open_app."],
                            "position": ["type": "number", "description": "Target playback position in seconds (used with seek)."],
                        ],
                        "required": ["action"],
                    ],
                ],
                [
                    "name": "notch_hud",
                    "description": "Adjust or preview the notch HUD for volume, display brightness, or keyboard backlight.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "kind": ["type": "string", "description": "HUD kind: volume, brightness, or keyboard."],
                            "value": ["type": "number", "description": "Absolute value from 0.0 to 1.0."],
                            "delta": ["type": "number", "description": "Relative adjustment delta, e.g. 0.1 or -0.1."],
                            "muted": ["type": "boolean", "description": "Set mute state for volume HUD."],
                            "preview": ["type": "boolean", "description": "Preview the HUD bar without changing system hardware."],
                        ],
                    ],
                ],
                [
                    "name": "notch_peek",
                    "description": "Show or preview an Friday Notch quick-peek alert in the notch (airpods, charging, low_battery, focus, lock, event, or custom), or dismiss the active peek.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "preset": ["type": "string", "description": "Preset preview: airpods, charging, low_battery, focus, lock, event."],
                            "title": ["type": "string", "description": "Custom peek title."],
                            "subtitle": ["type": "string", "description": "Custom peek subtitle."],
                            "icon": ["type": "string", "description": "SF Symbol icon name."],
                            "color": ["type": "string", "description": "Accent hex color (#RRGGBB)."],
                            "badge": ["type": "string", "description": "Short trailing badge text."],
                            "dismiss": ["type": "boolean", "description": "Dismiss the active quick peek."],
                        ],
                    ],
                ],
                [
                    "name": "notch_calendar",
                    "description": "List upcoming Calendar events shown in Friday Notch, request Calendar access, or join an upcoming meeting link.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "action": ["type": "string", "description": "One of: list, request, join."],
                            "event_id": ["type": "string", "description": "Optional event id to join."],
                        ],
                    ],
                ],
                [
                    "name": "notch_expand",
                    "description": "Expand, collapse, or toggle the Friday Notch Dynamic Island view in Friday's notch.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "open": ["type": "boolean", "description": "True to expand, false to collapse, omit to toggle."],
                            "mode": ["type": "string", "description": "Optional layout mode: duo, nowPlaying, or calendar."],
                        ],
                    ],
                ],
            ],
        ]
    case "load":
        NotchWidgetEngine.shared.load(lease: (input["lease"] as? String) ?? UUID().uuidString)
        reply = [:]
    case "unload":
        NotchWidgetEngine.shared.unload()
        reply = [:]
    case "stop":
        _ = NotchWidgetEngine.shared.setExpanded(false)
        reply = [:]
    case "settings":
        reply = NotchWidgetEngine.shared.settingsReply()
    case "set":
        let key = (input["key"] as? String) ?? ""
        reply = NotchWidgetEngine.shared.setSetting(key: key, value: input["value"])
    case "event":
        NotchWidgetEngine.shared.handleEvent(
            name: (input["name"] as? String) ?? "",
            payload: (input["payload"] as? [String: Any]) ?? [:]
        )
        reply = [:]
    case "call":
        switch input["tool"] as? String {
        case "notch_status":
            reply = NotchWidgetEngine.shared.status()
        case "notch_configure":
            reply = NotchWidgetEngine.shared.configure(args)
        case "notch_media":
            reply = NotchWidgetEngine.shared.mediaTool(args)
        case "notch_hud":
            reply = NotchWidgetEngine.shared.hudTool(args)
        case "notch_peek":
            reply = NotchWidgetEngine.shared.peekTool(args)
        case "notch_calendar":
            reply = NotchWidgetEngine.shared.calendarTool(args)
        case "notch_expand":
            reply = NotchWidgetEngine.shared.setExpanded(args["open"] as? Bool, mode: args["mode"] as? String)
        default:
            reply = ["error": "Unknown notchWidget tool."]
        }
    default:
        reply = [:]
    }

    let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}
