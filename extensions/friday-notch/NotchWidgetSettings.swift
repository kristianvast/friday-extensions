import Foundation

struct NotchWidgetSettings: Codable, Equatable {
    var enabled: Bool = true
    var nowPlayingEnabled: Bool = true
    var liveWaveform: Bool = true
    var waveformStyle: String = "artwork"
    var hudEnabled: Bool = true
    var hudProgressStyle: String = "stylized"
    var hudShowPercentage: Bool = true
    var hudDuration: Double = 1.6
    var batteryAlerts: Bool = true
    var lowBatteryThreshold: Int = 20
    var bluetoothAlerts: Bool = true
    var focusEnabled: Bool = true
    var focusReplacesWaveform: Bool = false
    var lockAlerts: Bool = true
    var lockSounds: Bool = true
    var calendarEnabled: Bool = true
    var calendarPeekMinutes: Int = 5
    var expandedMode: String = "duo"
    var expandOnHover: Bool = false
    var swipeGestures: Bool = true
    var haptics: Bool = true
    var sounds: Bool = true
    var hideInFullscreen: Bool = true
    var peekDuration: Double = 3.5

    func toJSON() -> [String: Any] {
        [
            "enabled": enabled,
            "now_playing_enabled": nowPlayingEnabled,
            "live_waveform": liveWaveform,
            "waveform_style": waveformStyle,
            "hud_enabled": hudEnabled,
            "hud_progress_style": hudProgressStyle,
            "hud_show_percentage": hudShowPercentage,
            "hud_duration": hudDuration,
            "battery_alerts": batteryAlerts,
            "low_battery_threshold": lowBatteryThreshold,
            "bluetooth_alerts": bluetoothAlerts,
            "focus_enabled": focusEnabled,
            "focus_replaces_waveform": focusReplacesWaveform,
            "lock_alerts": lockAlerts,
            "lock_sounds": lockSounds,
            "calendar_enabled": calendarEnabled,
            "calendar_peek_minutes": calendarPeekMinutes,
            "expanded_mode": expandedMode,
            "expand_on_hover": expandOnHover,
            "swipe_gestures": swipeGestures,
            "haptics": haptics,
            "sounds": sounds,
            "hide_in_fullscreen": hideInFullscreen,
            "peek_duration": peekDuration,
        ]
    }

    mutating func apply(_ args: [String: Any]) {
        if let v = args["enabled"] as? Bool { enabled = v }
        if let v = args["now_playing_enabled"] as? Bool { nowPlayingEnabled = v }
        if let v = args["live_waveform"] as? Bool { liveWaveform = v }
        if let v = args["waveform_style"] as? String, ["artwork", "color", "mono", "gradient"].contains(v) { waveformStyle = v }
        if let v = args["hud_enabled"] as? Bool { hudEnabled = v }
        if let v = args["hud_progress_style"] as? String, ["stylized", "accent", "white", "decibel"].contains(v) { hudProgressStyle = v }
        if let v = args["hud_show_percentage"] as? Bool { hudShowPercentage = v }
        if let v = (args["hud_duration"] as? NSNumber)?.doubleValue { hudDuration = min(5.0, max(0.5, v)) }
        if let v = args["battery_alerts"] as? Bool { batteryAlerts = v }
        if let v = (args["low_battery_threshold"] as? NSNumber)?.intValue { lowBatteryThreshold = min(50, max(5, v)) }
        if let v = args["bluetooth_alerts"] as? Bool { bluetoothAlerts = v }
        if let v = args["focus_enabled"] as? Bool { focusEnabled = v }
        if let v = args["focus_replaces_waveform"] as? Bool { focusReplacesWaveform = v }
        if let v = args["lock_alerts"] as? Bool { lockAlerts = v }
        if let v = args["lock_sounds"] as? Bool { lockSounds = v }
        if let v = args["calendar_enabled"] as? Bool { calendarEnabled = v }
        if let v = (args["calendar_peek_minutes"] as? NSNumber)?.intValue { calendarPeekMinutes = min(30, max(1, v)) }
        if let v = args["expanded_mode"] as? String, ["duo", "nowPlaying", "calendar"].contains(v) { expandedMode = v }
        if let v = args["expand_on_hover"] as? Bool { expandOnHover = v }
        if let v = args["swipe_gestures"] as? Bool { swipeGestures = v }
        if let v = args["haptics"] as? Bool { haptics = v }
        if let v = args["sounds"] as? Bool { sounds = v }
        if let v = args["hide_in_fullscreen"] as? Bool { hideInFullscreen = v }
        if let v = (args["peek_duration"] as? NSNumber)?.doubleValue { peekDuration = min(10.0, max(1.5, v)) }
    }
}

enum NotchWidgetSettingsStore {
    private static var homeURL: URL {
        if let env = ProcessInfo.processInfo.environment["FRIDAY_HOME"], !env.isEmpty {
            return URL(fileURLWithPath: env)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Friday")
    }

    static var fileURL: URL {
        homeURL.appendingPathComponent("plugins/friday-notch-settings.json")
    }

    static func load() -> NotchWidgetSettings {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(NotchWidgetSettings.self, from: data)
        else { return NotchWidgetSettings() }
        return decoded
    }

    static func save(_ settings: NotchWidgetSettings) {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(settings) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
