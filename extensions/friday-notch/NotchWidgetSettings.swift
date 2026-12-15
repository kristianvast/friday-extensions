import Foundation

struct NotchWidgetSettings: Codable, Equatable {
    var enabled: Bool = true
    var expandedMode: String = "duo"
    var expandOnHover: Bool = false
    var swipeToToggle: Bool = true
    var swipeToDismiss: Bool = true
    var swipeToSkip: Bool = true
    var swipeToCycleActivity: Bool = true
    var naturalMovement: Bool = true
    var haptics: Bool = true
    var sounds: Bool = true
    var progressiveBlur: Bool = true
    var contrastOutline: Bool = true
    var notchAdjustedWidth: Double = 0
    var notchAdjustedHeight: Double = 0
    var forceSimulatedNotch: Bool = false
    var hideInFullscreen: Bool = true
    var hideWhileGaming: Bool = true
    var hideInMissionControl: Bool = false
    var hideFromScreenCapture: Bool = false
    var displayMode: String = "main"

    var nowPlayingEnabled: Bool = true
    var liveWaveform: Bool = true
    var waveformStyle: String = "artwork"
    var disableCompactWaveform: Bool = false
    var disableArtworkFlip: Bool = false
    var hideMediaTitleExtras: Bool = false
    var hideWhileSourceAppIsActive: Bool = false
    var titleBadge: String = "explicit"

    var hudEnabled: Bool = true
    var hudProgressStyle: String = "stylized"
    var hudSpeed: String = "smooth"
    var hudShowPercentage: Bool = false
    var hudHideLabel: Bool = false
    var hudDuration: Double = 1.6
    var hudEdgeStretch: Bool = true
    var volumeFeedbackSound: Bool = true

    var batteryAlerts: Bool = true
    var lowBatteryThreshold: Int = 20
    var notifyOnLowPowerMode: Bool = true
    var hideBatteryPercentage: Bool = false
    var bluetoothAlerts: Bool = true
    var bluetooth3DModels: Bool = true
    var pauseOnHeadphonesLost: Bool = true
    var pauseOnSonyRemove: Bool = true

    var focusEnabled: Bool = true
    var focusReplacesWaveform: Bool = false
    var playSoundOnSleepFocus: Bool = true

    var lockAlerts: Bool = true
    var lockSounds: Bool = true
    var enableLockScreen: Bool = true
    var lockScreenStyle: String = "glass"
    var lockScreenShowVolume: Bool = true
    var lockScreenWeather: Bool = true
    var lockScreenCalendar: Bool = true
    var lockScreenBattery: Bool = true
    var lockScreenFocus: Bool = true
    var lockScreenOnScreenSaver: Bool = true
    var keepAwake: Bool = false

    var calendarEnabled: Bool = true
    var calendarApp: String = "calendar"
    var alwaysShowMonthView: Bool = true
    var useCalendarColor: Bool = true
    var useEventIndicators: Bool = true
    var useColoredCalendarIndicator: Bool = true
    var showWeatherOnEmptyDay: Bool = true
    var calendarPeekMinutes: Int = 5
    var notifyWhenTimeToLeave: Bool = true
    var timeToLeaveBuffer: Int = 10
    var transportType: String = "drive"
    var playSoundOnCalendarEvent: Bool = true
    var playSoundOnTimeToLeave: Bool = true
    var playHourlyChime: Bool = false
    var weatherStyle: String = "conditions"
    var peekDuration: Double = 3.5

    func toJSON() -> [String: Any] {
        [
            "enabled": enabled,
            "expanded_mode": expandedMode,
            "expand_on_hover": expandOnHover,
            "swipe_gestures": swipeToToggle || swipeToSkip || swipeToDismiss || swipeToCycleActivity,
            "swipe_to_toggle": swipeToToggle,
            "swipe_to_dismiss": swipeToDismiss,
            "swipe_to_skip": swipeToSkip,
            "swipe_to_cycle_activity": swipeToCycleActivity,
            "natural_movement": naturalMovement,
            "haptics": haptics,
            "sounds": sounds,
            "progressive_blur": progressiveBlur,
            "contrast_outline": contrastOutline,
            "notch_adjusted_width": notchAdjustedWidth,
            "notch_adjusted_height": notchAdjustedHeight,
            "force_simulated_notch": forceSimulatedNotch,
            "hide_in_fullscreen": hideInFullscreen,
            "hide_while_gaming": hideWhileGaming,
            "hide_in_mission_control": hideInMissionControl,
            "hide_from_screen_capture": hideFromScreenCapture,
            "display_mode": displayMode,
            "now_playing_enabled": nowPlayingEnabled,
            "live_waveform": liveWaveform,
            "waveform_style": waveformStyle,
            "disable_compact_waveform": disableCompactWaveform,
            "disable_artwork_flip": disableArtworkFlip,
            "hide_media_title_extras": hideMediaTitleExtras,
            "hide_while_source_app_is_active": hideWhileSourceAppIsActive,
            "title_badge": titleBadge,
            "hud_enabled": hudEnabled,
            "hud_progress_style": hudProgressStyle,
            "hud_speed": hudSpeed,
            "hud_show_percentage": hudShowPercentage,
            "hud_hide_label": hudHideLabel,
            "hud_duration": hudDuration,
            "hud_edge_stretch": hudEdgeStretch,
            "volume_feedback_sound": volumeFeedbackSound,
            "battery_alerts": batteryAlerts,
            "low_battery_threshold": lowBatteryThreshold,
            "notify_on_low_power_mode": notifyOnLowPowerMode,
            "hide_battery_percentage": hideBatteryPercentage,
            "bluetooth_alerts": bluetoothAlerts,
            "bluetooth_3d_models": bluetooth3DModels,
            "pause_on_headphones_lost": pauseOnHeadphonesLost,
            "pause_on_sony_remove": pauseOnSonyRemove,
            "focus_enabled": focusEnabled,
            "focus_replaces_waveform": focusReplacesWaveform,
            "play_sound_on_sleep_focus": playSoundOnSleepFocus,
            "lock_alerts": lockAlerts,
            "lock_sounds": lockSounds,
            "enable_lock_screen": enableLockScreen,
            "lock_screen_style": lockScreenStyle,
            "lock_screen_show_volume": lockScreenShowVolume,
            "lock_screen_weather": lockScreenWeather,
            "lock_screen_calendar": lockScreenCalendar,
            "lock_screen_battery": lockScreenBattery,
            "lock_screen_focus": lockScreenFocus,
            "lock_screen_on_screen_saver": lockScreenOnScreenSaver,
            "keep_awake": keepAwake,
            "calendar_enabled": calendarEnabled,
            "calendar_app": calendarApp,
            "always_show_month_view": alwaysShowMonthView,
            "use_calendar_color": useCalendarColor,
            "use_event_indicators": useEventIndicators,
            "use_colored_calendar_indicator": useColoredCalendarIndicator,
            "show_weather_on_empty_day": showWeatherOnEmptyDay,
            "calendar_peek_minutes": calendarPeekMinutes,
            "notify_when_time_to_leave": notifyWhenTimeToLeave,
            "time_to_leave_buffer": timeToLeaveBuffer,
            "transport_type": transportType,
            "play_sound_on_calendar_event": playSoundOnCalendarEvent,
            "play_sound_on_time_to_leave": playSoundOnTimeToLeave,
            "play_hourly_chime": playHourlyChime,
            "weather_style": weatherStyle,
            "peek_duration": peekDuration,
        ]
    }

    mutating func apply(_ args: [String: Any]) {
        if let v = args["enabled"] as? Bool { enabled = v }
        if let v = args["expanded_mode"] as? String, ["duo", "nowPlaying", "calendar"].contains(v) { expandedMode = v }
        if let v = args["expand_on_hover"] as? Bool { expandOnHover = v }
        if let v = args["swipe_gestures"] as? Bool {
            swipeToToggle = v; swipeToDismiss = v; swipeToSkip = v; swipeToCycleActivity = v
        }
        if let v = args["swipe_to_toggle"] as? Bool { swipeToToggle = v }
        if let v = args["swipe_to_dismiss"] as? Bool { swipeToDismiss = v }
        if let v = args["swipe_to_skip"] as? Bool { swipeToSkip = v }
        if let v = args["swipe_to_cycle_activity"] as? Bool { swipeToCycleActivity = v }
        if let v = args["natural_movement"] as? Bool { naturalMovement = v }
        if let v = args["haptics"] as? Bool { haptics = v }
        if let v = args["sounds"] as? Bool { sounds = v }
        if let v = args["progressive_blur"] as? Bool { progressiveBlur = v }
        if let v = args["contrast_outline"] as? Bool { contrastOutline = v }
        if let v = (args["notch_adjusted_width"] as? NSNumber)?.doubleValue { notchAdjustedWidth = min(80, max(-40, v)) }
        if let v = (args["notch_adjusted_height"] as? NSNumber)?.doubleValue { notchAdjustedHeight = min(16, max(-6, v)) }
        if let v = args["force_simulated_notch"] as? Bool { forceSimulatedNotch = v }
        if let v = args["hide_in_fullscreen"] as? Bool { hideInFullscreen = v }
        if let v = args["hide_while_gaming"] as? Bool { hideWhileGaming = v }
        if let v = args["hide_in_mission_control"] as? Bool { hideInMissionControl = v }
        if let v = args["hide_from_screen_capture"] as? Bool { hideFromScreenCapture = v }
        if let v = args["display_mode"] as? String, ["main", "builtIn", "all"].contains(v) { displayMode = v }

        if let v = args["now_playing_enabled"] as? Bool { nowPlayingEnabled = v }
        if let v = args["live_waveform"] as? Bool { liveWaveform = v }
        if let v = args["waveform_style"] as? String, ["artwork", "color", "mono", "gradient"].contains(v) { waveformStyle = v }
        if let v = args["disable_compact_waveform"] as? Bool { disableCompactWaveform = v }
        if let v = args["disable_artwork_flip"] as? Bool { disableArtworkFlip = v }
        if let v = args["hide_media_title_extras"] as? Bool { hideMediaTitleExtras = v }
        if let v = args["hide_while_source_app_is_active"] as? Bool { hideWhileSourceAppIsActive = v }
        if let v = args["title_badge"] as? String, ["none", "explicit", "format"].contains(v) { titleBadge = v }

        if let v = args["hud_enabled"] as? Bool { hudEnabled = v }
        if let v = args["hud_progress_style"] as? String, ["stylized", "accent", "white", "decibel", "glow"].contains(v) { hudProgressStyle = v }
        if let v = args["hud_speed"] as? String, ["instant", "fast", "smooth"].contains(v) { hudSpeed = v }
        if let v = args["hud_show_percentage"] as? Bool { hudShowPercentage = v }
        if let v = args["hud_hide_label"] as? Bool { hudHideLabel = v }
        if let v = (args["hud_duration"] as? NSNumber)?.doubleValue { hudDuration = min(5.0, max(0.5, v)) }
        if let v = args["hud_edge_stretch"] as? Bool { hudEdgeStretch = v }
        if let v = args["volume_feedback_sound"] as? Bool { volumeFeedbackSound = v }

        if let v = args["battery_alerts"] as? Bool { batteryAlerts = v }
        if let v = (args["low_battery_threshold"] as? NSNumber)?.intValue { lowBatteryThreshold = min(50, max(5, v)) }
        if let v = args["notify_on_low_power_mode"] as? Bool { notifyOnLowPowerMode = v }
        if let v = args["hide_battery_percentage"] as? Bool { hideBatteryPercentage = v }
        if let v = args["bluetooth_alerts"] as? Bool { bluetoothAlerts = v }
        if let v = args["bluetooth_3d_models"] as? Bool { bluetooth3DModels = v }
        if let v = args["pause_on_headphones_lost"] as? Bool { pauseOnHeadphonesLost = v }
        if let v = args["pause_on_sony_remove"] as? Bool { pauseOnSonyRemove = v }

        if let v = args["focus_enabled"] as? Bool { focusEnabled = v }
        if let v = args["focus_replaces_waveform"] as? Bool { focusReplacesWaveform = v }
        if let v = args["play_sound_on_sleep_focus"] as? Bool { playSoundOnSleepFocus = v }

        if let v = args["lock_alerts"] as? Bool { lockAlerts = v }
        if let v = args["lock_sounds"] as? Bool { lockSounds = v }
        if let v = args["enable_lock_screen"] as? Bool { enableLockScreen = v }
        if let v = args["lock_screen_style"] as? String, ["glass", "frosted", "clear"].contains(v) { lockScreenStyle = v }
        if let v = args["lock_screen_show_volume"] as? Bool { lockScreenShowVolume = v }
        if let v = args["lock_screen_weather"] as? Bool { lockScreenWeather = v }
        if let v = args["lock_screen_calendar"] as? Bool { lockScreenCalendar = v }
        if let v = args["lock_screen_battery"] as? Bool { lockScreenBattery = v }
        if let v = args["lock_screen_focus"] as? Bool { lockScreenFocus = v }
        if let v = args["lock_screen_on_screen_saver"] as? Bool { lockScreenOnScreenSaver = v }
        if let v = args["keep_awake"] as? Bool { keepAwake = v }

        if let v = args["calendar_enabled"] as? Bool { calendarEnabled = v }
        if let v = args["calendar_app"] as? String, ["calendar", "fantastical", "notionCalendar"].contains(v) { calendarApp = v }
        if let v = args["always_show_month_view"] as? Bool { alwaysShowMonthView = v }
        if let v = args["use_calendar_color"] as? Bool { useCalendarColor = v }
        if let v = args["use_event_indicators"] as? Bool { useEventIndicators = v }
        if let v = args["use_colored_calendar_indicator"] as? Bool { useColoredCalendarIndicator = v }
        if let v = args["show_weather_on_empty_day"] as? Bool { showWeatherOnEmptyDay = v }
        if let v = (args["calendar_peek_minutes"] as? NSNumber)?.intValue { calendarPeekMinutes = min(30, max(1, v)) }
        if let v = args["notify_when_time_to_leave"] as? Bool { notifyWhenTimeToLeave = v }
        if let v = (args["time_to_leave_buffer"] as? NSNumber)?.intValue { timeToLeaveBuffer = min(30, max(0, v)) }
        if let v = args["transport_type"] as? String, ["drive", "walk", "transit"].contains(v) { transportType = v }
        if let v = args["play_sound_on_calendar_event"] as? Bool { playSoundOnCalendarEvent = v }
        if let v = args["play_sound_on_time_to_leave"] as? Bool { playSoundOnTimeToLeave = v }
        if let v = args["play_hourly_chime"] as? Bool { playHourlyChime = v }
        if let v = args["weather_style"] as? String, ["conditions", "precipitation", "sun"].contains(v) { weatherStyle = v }
        if let v = (args["peek_duration"] as? NSNumber)?.doubleValue { peekDuration = min(10.0, max(1.5, v)) }
    }
}

enum NotchWidgetSettingsStore {
    static var homeURL: URL {
        if let env = ProcessInfo.processInfo.environment["FRIDAY_HOME"], !env.isEmpty {
            return URL(fileURLWithPath: env)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Friday")
    }

    static var assetsDir: URL {
        homeURL.appendingPathComponent("plugins/friday-notch-assets")
    }

    static func assetPath(_ filename: String) -> String {
        let url = assetsDir.appendingPathComponent(filename)
        return FileManager.default.fileExists(atPath: url.path) ? url.path : ""
    }

    static var fileURL: URL {
        homeURL.appendingPathComponent("plugins/friday-notch-settings.json")
    }

    static func load() -> NotchWidgetSettings {
        let defaults = NotchWidgetSettings()
        guard let data = try? Data(contentsOf: fileURL),
              var saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let encodedDefaults = try? JSONEncoder().encode(defaults),
              let base = try? JSONSerialization.jsonObject(with: encodedDefaults) as? [String: Any]
        else { return defaults }
        saved.merge(base) { kept, _ in kept }
        guard let merged = try? JSONSerialization.data(withJSONObject: saved),
              let decoded = try? JSONDecoder().decode(NotchWidgetSettings.self, from: merged)
        else { return defaults }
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
