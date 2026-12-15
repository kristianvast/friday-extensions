import Foundation

private let notchWidgetInstructions = "When the user wants to control or configure Friday Notch Dynamic Island features in Friday's notch — expanding or closing the notch card (Now Playing, Calendar, or Duo), playing/pausing/skipping/seeking/liking/copying music, adjusting or previewing Volume/Brightness/Keyboard Backlight notch HUDs, toggling live waveform, Focus badge, Battery/AirPods/Lock/Lock Screen/Keep Awake/Weather alerts, or checking/joining upcoming Calendar meetings — call the friday_notch_* tools."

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
                    "name": "friday_notch_status",
                    "description": "Inspect Friday Notch's current notch state, settings, Now Playing track, Weather, Focus mode, Battery, Calendar events, and permissions.",
                    "parameters": ["type": "object", "properties": [:]],
                ],
                [
                    "name": "friday_notch_configure",
                    "description": "Configure any Friday Notch Dynamic Island setting (Now Playing, waveform style, artwork flip, HUD replacement/style/speed/stretch, Battery/AirPods/Focus/Lock/Lock Screen/Keep Awake, Calendar month grid/weather/Time-to-Leave/hourly chime, notch width/height tuning, swipe gestures, haptics, sounds).",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "enabled": ["type": "boolean"],
                            "expanded_mode": ["type": "string", "description": "duo, nowPlaying, or calendar"],
                            "expand_on_hover": ["type": "boolean"],
                            "now_playing_enabled": ["type": "boolean"],
                            "live_waveform": ["type": "boolean"],
                            "waveform_style": ["type": "string", "description": "artwork, gradient, color, or mono"],
                            "disable_artwork_flip": ["type": "boolean"],
                            "hide_media_title_extras": ["type": "boolean"],
                            "hide_while_source_app_is_active": ["type": "boolean"],
                            "hud_enabled": ["type": "boolean"],
                            "hud_progress_style": ["type": "string", "description": "stylized, accent, white, decibel, or glow"],
                            "hud_speed": ["type": "string", "description": "smooth, fast, or instant"],
                            "hud_show_percentage": ["type": "boolean"],
                            "hud_edge_stretch": ["type": "boolean"],
                            "battery_alerts": ["type": "boolean"],
                            "bluetooth_alerts": ["type": "boolean"],
                            "bluetooth_3d_models": ["type": "boolean"],
                            "pause_on_headphones_lost": ["type": "boolean"],
                            "pause_on_sony_remove": ["type": "boolean"],
                            "focus_enabled": ["type": "boolean"],
                            "focus_replaces_waveform": ["type": "boolean"],
                            "lock_alerts": ["type": "boolean"],
                            "lock_sounds": ["type": "boolean"],
                            "enable_lock_screen": ["type": "boolean"],
                            "lock_screen_style": ["type": "string", "description": "glass, frosted, or clear"],
                            "keep_awake": ["type": "boolean"],
                            "calendar_enabled": ["type": "boolean"],
                            "calendar_app": ["type": "string", "description": "calendar, fantastical, or notionCalendar"],
                            "always_show_month_view": ["type": "boolean"],
                            "show_weather_on_empty_day": ["type": "boolean"],
                            "notify_when_time_to_leave": ["type": "boolean"],
                            "transport_type": ["type": "string", "description": "drive, walk, or transit"],
                            "play_hourly_chime": ["type": "boolean"],
                            "progressive_blur": ["type": "boolean"],
                            "contrast_outline": ["type": "boolean"],
                            "notch_adjusted_width": ["type": "number"],
                            "notch_adjusted_height": ["type": "number"],
                            "hide_in_fullscreen": ["type": "boolean"],
                            "hide_while_gaming": ["type": "boolean"],
                            "hide_in_mission_control": ["type": "boolean"],
                            "hide_from_screen_capture": ["type": "boolean"],
                            "haptics": ["type": "boolean"],
                            "sounds": ["type": "boolean"],
                        ],
                    ],
                ],
                [
                    "name": "friday_notch_media",
                    "description": "Control currently playing media in the notch (play, pause, toggle, next, previous, seek, shuffle, repeat, favorite, copy_link, speed, open_app).",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "action": ["type": "string"],
                            "position": ["type": "number"],
                            "speed": ["type": "number"],
                        ],
                        "required": ["action"],
                    ],
                ],
                [
                    "name": "friday_notch_hud",
                    "description": "Adjust or preview the notch HUD for volume, display brightness, or keyboard backlight.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "kind": ["type": "string", "description": "volume, brightness, or keyboard"],
                            "value": ["type": "number"],
                            "delta": ["type": "number"],
                            "muted": ["type": "boolean"],
                            "preview": ["type": "boolean"],
                        ],
                    ],
                ],
                [
                    "name": "friday_notch_peek",
                    "description": "Show or preview an Friday Notch quick-peek alert (airpods, charging, low_battery, focus, lock, event, leave, or custom), or dismiss.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "preset": ["type": "string"],
                            "title": ["type": "string"],
                            "subtitle": ["type": "string"],
                            "icon": ["type": "string"],
                            "color": ["type": "string"],
                            "badge": ["type": "string"],
                            "dismiss": ["type": "boolean"],
                        ],
                    ],
                ],
                [
                    "name": "friday_notch_calendar",
                    "description": "List upcoming Calendar events, request Calendar access, or join a meeting link.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "action": ["type": "string", "description": "list, request, or join"],
                            "event_id": ["type": "string"],
                        ],
                    ],
                ],
                [
                    "name": "friday_notch_expand",
                    "description": "Expand, collapse, or toggle the Friday Notch Dynamic Island view in Friday's notch.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "open": ["type": "boolean"],
                            "mode": ["type": "string", "description": "duo, nowPlaying, or calendar"],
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
        case "friday_notch_status": reply = NotchWidgetEngine.shared.status()
        case "friday_notch_configure": reply = NotchWidgetEngine.shared.configure(args)
        case "friday_notch_media": reply = NotchWidgetEngine.shared.mediaTool(args)
        case "friday_notch_hud": reply = NotchWidgetEngine.shared.hudTool(args)
        case "friday_notch_peek": reply = NotchWidgetEngine.shared.peekTool(args)
        case "friday_notch_calendar": reply = NotchWidgetEngine.shared.calendarTool(args)
        case "friday_notch_expand": reply = NotchWidgetEngine.shared.setExpanded(args["open"] as? Bool, mode: args["mode"] as? String)
        default: reply = ["error": "Unknown notchWidget tool."]
        }
    default:
        reply = [:]
    }

    let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}
