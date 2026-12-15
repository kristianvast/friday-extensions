import AppKit
import Foundation

public typealias HostCallback = @convention(c) (UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

final class NotchWidgetEngine {
    static let shared = NotchWidgetEngine()

    private let lock = NSLock()
    private let pushQueue = DispatchQueue(label: "friday.notch.push", qos: .userInteractive)
    private let controlQueue = DispatchQueue(label: "friday.notch.control", qos: .userInitiated)
    private var hostCallback: HostCallback?
    private var lease: String = ""
    private var started = false
    private var settings = NotchWidgetSettingsStore.load()
    private var media = NotchWidgetMediaSnapshot()
    private var hud = NotchWidgetHUDState()
    private var peek = NotchWidgetPeekState()
    private var battery = NotchWidgetBatteryState()
    private var focus = NotchWidgetFocusState()
    private var weather = NotchWidgetWeatherState()
    private var events: [NotchWidgetCalendarEvent] = []
    private var monthIndicators: [String: [String]] = [:]
    private var expanded = false
    private var voiceActive = false
    private var isScreenLocked = false
    private var isScreenSaver = false
    private var isGaming = false
    private var isMissionControl = false
    private var peekSeq = 0
    private var hudClearWork: DispatchWorkItem?
    private var peekClearWork: DispatchWorkItem?
    private var lastSonyWearStatus: UInt32 = 0
    private var sonyPausedAt: Date?

    private let mediaMonitor = MediaMonitor()
    private let hudMonitor = HUDMonitor()
    private let systemMonitors = SystemMonitors()

    private init() {}

    func registerHost(_ cb: @escaping HostCallback) {
        lock.lock()
        hostCallback = cb
        lock.unlock()
    }

    func load(lease: String) {
        lock.lock()
        self.lease = lease
        settings = NotchWidgetSettingsStore.load()
        if started {
            lock.unlock()
            pushState()
            return
        }
        started = true
        lock.unlock()

        mediaMonitor.start { [weak self] snap, trackChanged in
            self?.handleMediaUpdate(snap, trackChanged: trackChanged)
        }
        hudMonitor.start(
            settingsProvider: { [weak self] in self?.currentSettings() ?? NotchWidgetSettings() },
            onHUD: { [weak self] hudState in self?.handleHUD(hudState) }
        )
        systemMonitors.start(
            settings: { [weak self] in self?.currentSettings() ?? NotchWidgetSettings() },
            onBattery: { [weak self] prev, next in self?.handleBattery(prev: prev, next: next) },
            onFocus: { [weak self] next in self?.handleFocus(next) },
            onBluetooth: { [weak self] name, icon, videoPath, pct in self?.handleBluetooth(name: name, icon: icon, videoPath: videoPath, battery: pct) },
            onHeadphonesLost: { [weak self] in self?.handleHeadphonesLost() },
            onSonyWear: { [weak self] status in self?.handleSonyWear(status) },
            onLock: { [weak self] locked, saver in self?.handleLock(locked: locked, saver: saver) },
            onCalendar: { [weak self] list, indicators, peekEvent in self?.handleCalendar(list, indicators: indicators, peekEvent: peekEvent) },
            onTimeToLeave: { [weak self] ev, mins in self?.handleTimeToLeave(ev, travelMinutes: mins) },
            onWeather: { [weak self] w in
                self?.lock.lock()
                self?.weather = w
                self?.lock.unlock()
                self?.pushState()
            },
            onContext: { [weak self] gaming, mission in
                self?.lock.lock()
                self?.isGaming = gaming
                self?.isMissionControl = mission
                self?.lock.unlock()
                self?.pushState()
            },
            onHourlyChime: { [weak self] in
                guard let self else { return }
                let s = self.currentSettings()
                NotchWidgetSoundEngine.shared.play(.hourly, enabled: s.sounds)
            }
        )

        lock.lock()
        battery = systemMonitors.batterySnapshot()
        focus = systemMonitors.focusSnapshot()
        weather = systemMonitors.weatherSnapshot()
        events = systemMonitors.calendarSnapshot()
        monthIndicators = systemMonitors.monthIndicatorsSnapshot()
        lock.unlock()
        pushState()
    }

    func unload() {
        lock.lock()
        started = false
        let currentLease = lease
        lease = ""
        hudClearWork?.cancel()
        peekClearWork?.cancel()
        hudClearWork = nil
        peekClearWork = nil
        lastSonyWearStatus = 0
        sonyPausedAt = nil
        lock.unlock()

        mediaMonitor.stop()
        hudMonitor.stop()
        systemMonitors.stop()
        NotchWidgetSoundEngine.shared.stop()

        if !currentLease.isEmpty {
            pushQueue.async { [weak self] in
                _ = self?.callHost(["op": "notch", "lease": currentLease, "clear": true])
            }
        }
    }

    func settingsReply() -> [String: Any] {
        let s = currentSettings()
        let accessLabel = hudMonitor.hasAccessibilityPermission ? "Granted" : "Needs Accessibility for HUD keys"
        let calLabel = systemMonitors.calendarAuthorized ? "Connected" : "Not connected"
        let assetsCount = (try? FileManager.default.contentsOfDirectory(atPath: NotchWidgetSettingsStore.assetsDir.path).count) ?? 0

        let items: [[String: Any]] = [
            ["key": "enabled", "label": "Active in Notch", "type": "toggle", "value": s.enabled, "section": "General", "detail": "Show Friday Notch Live Activities & HUDs unified inside Friday's notch"],
            ["key": "expanded_mode", "label": "Expanded Layout", "type": "choice", "value": s.expandedMode, "section": "General", "options": [
                ["value": "duo", "label": "Duo"],
                ["value": "nowPlaying", "label": "Music"],
                ["value": "calendar", "label": "Calendar"],
            ]],
            ["key": "expand_notch", "label": expanded ? "Collapse Notch" : "Expand Notch", "type": "button", "section": "General"],
            ["key": "expand_on_hover", "label": "Expand on Hover", "type": "toggle", "value": s.expandOnHover, "section": "General"],
            ["key": "swipe_to_toggle", "label": "Swipe to Toggle Open", "type": "toggle", "value": s.swipeToToggle, "section": "General"],
            ["key": "swipe_to_skip", "label": "Swipe Horizontally to Skip", "type": "toggle", "value": s.swipeToSkip, "section": "General"],
            ["key": "swipe_to_cycle_activity", "label": "Swipe to Cycle Activity", "type": "toggle", "value": s.swipeToCycleActivity, "section": "General"],
            ["key": "progressive_blur", "label": "Progressive Blur", "type": "toggle", "value": s.progressiveBlur, "section": "General"],
            ["key": "contrast_outline", "label": "Contrast Outline", "type": "toggle", "value": s.contrastOutline, "section": "General"],
            ["key": "haptics", "label": "Haptic Feedback", "type": "toggle", "value": s.haptics, "section": "General"],
            ["key": "sounds", "label": "Sound Effects", "type": "toggle", "value": s.sounds, "section": "General", "detail": assetsCount > 0 ? "Using Friday Notch audio & 3D assets" : "Using synthesized chimes"],
            ["key": "hide_in_fullscreen", "label": "Hide in Fullscreen", "type": "toggle", "value": s.hideInFullscreen, "section": "General"],
            ["key": "hide_while_gaming", "label": "Hide While Gaming", "type": "toggle", "value": s.hideWhileGaming, "section": "General"],
            ["key": "hide_in_mission_control", "label": "Hide in Mission Control", "type": "toggle", "value": s.hideInMissionControl, "section": "General"],
            ["key": "hide_from_screen_capture", "label": "Hide from Screen Capture", "type": "toggle", "value": s.hideFromScreenCapture, "section": "General"],

            ["key": "now_playing_enabled", "label": "Now Playing", "type": "toggle", "value": s.nowPlayingEnabled, "section": "Now Playing"],
            ["key": "live_waveform", "label": "Live Audio Waveform", "type": "toggle", "value": s.liveWaveform, "section": "Now Playing"],
            ["key": "waveform_style", "label": "Waveform Style", "type": "choice", "value": s.waveformStyle, "section": "Now Playing", "options": [
                ["value": "artwork", "label": "Artwork"],
                ["value": "gradient", "label": "Gradient"],
                ["value": "color", "label": "Accent"],
                ["value": "mono", "label": "Mono"],
            ]],
            ["key": "disable_artwork_flip", "label": "Disable Artwork Flip", "type": "toggle", "value": s.disableArtworkFlip, "section": "Now Playing"],
            ["key": "hide_media_title_extras", "label": "Hide Title Extras", "type": "toggle", "value": s.hideMediaTitleExtras, "section": "Now Playing", "detail": "Strips (feat. ...), Remastered, etc."],
            ["key": "hide_while_source_app_is_active", "label": "Hide While Source Active", "type": "toggle", "value": s.hideWhileSourceAppIsActive, "section": "Now Playing"],

            ["key": "hud_enabled", "label": "Replace System HUDs", "type": "toggle", "value": s.hudEnabled, "section": "HUDs", "detail": accessLabel],
            ["key": "hud_progress_style", "label": "HUD Bar Style", "type": "choice", "value": s.hudProgressStyle, "section": "HUDs", "options": [
                ["value": "stylized", "label": "Stylized"],
                ["value": "accent", "label": "Accent"],
                ["value": "white", "label": "White"],
                ["value": "decibel", "label": "Decibel"],
                ["value": "glow", "label": "Glow"],
            ]],
            ["key": "hud_speed", "label": "HUD Speed", "type": "choice", "value": s.hudSpeed, "section": "HUDs", "options": [
                ["value": "smooth", "label": "Smooth"],
                ["value": "fast", "label": "Fast"],
                ["value": "instant", "label": "Instant"],
            ]],
            ["key": "hud_show_percentage", "label": "Show Percentage", "type": "toggle", "value": s.hudShowPercentage, "section": "HUDs"],
            ["key": "hud_edge_stretch", "label": "Elastic Edge Stretch", "type": "toggle", "value": s.hudEdgeStretch, "section": "HUDs"],
            ["key": "volume_feedback_sound", "label": "Volume Tick Sound", "type": "toggle", "value": s.volumeFeedbackSound, "section": "HUDs"],

            ["key": "calendar_enabled", "label": "Calendar", "type": "toggle", "value": s.calendarEnabled, "section": "Calendar & Weather", "detail": calLabel],
            ["key": "request_calendar", "label": "Allow Calendar Access", "type": "button", "section": "Calendar & Weather"],
            ["key": "calendar_app", "label": "Open Events In", "type": "choice", "value": s.calendarApp, "section": "Calendar & Weather", "options": [
                ["value": "calendar", "label": "Calendar"],
                ["value": "fantastical", "label": "Fantastical"],
                ["value": "notionCalendar", "label": "Notion"],
            ]],
            ["key": "always_show_month_view", "label": "Always Show Month Grid", "type": "toggle", "value": s.alwaysShowMonthView, "section": "Calendar & Weather"],
            ["key": "show_weather_on_empty_day", "label": "Weather on Empty Day", "type": "toggle", "value": s.showWeatherOnEmptyDay, "section": "Calendar & Weather"],
            ["key": "notify_when_time_to_leave", "label": "Time to Leave Alerts", "type": "toggle", "value": s.notifyWhenTimeToLeave, "section": "Calendar & Weather"],
            ["key": "transport_type", "label": "Travel Mode", "type": "choice", "value": s.transportType, "section": "Calendar & Weather", "options": [
                ["value": "drive", "label": "Drive"],
                ["value": "walk", "label": "Walk"],
                ["value": "transit", "label": "Transit"],
            ]],
            ["key": "play_hourly_chime", "label": "Hourly Chime", "type": "toggle", "value": s.playHourlyChime, "section": "Calendar & Weather"],

            ["key": "battery_alerts", "label": "Battery & Charging Alerts", "type": "toggle", "value": s.batteryAlerts, "section": "Devices & Focus"],
            ["key": "low_battery_threshold", "label": "Low Battery Threshold", "type": "slider", "value": Double(s.lowBatteryThreshold), "min": 5, "max": 40, "step": 5, "unit": "%", "section": "Devices & Focus"],
            ["key": "bluetooth_alerts", "label": "AirPods & Bluetooth Popups", "type": "toggle", "value": s.bluetoothAlerts, "section": "Devices & Focus"],
            ["key": "bluetooth_3d_models", "label": "3D AirPods Models", "type": "toggle", "value": s.bluetooth3DModels, "section": "Devices & Focus"],
            ["key": "pause_on_headphones_lost", "label": "Pause When Headphones Disconnect", "type": "toggle", "value": s.pauseOnHeadphonesLost, "section": "Devices & Focus"],
            ["key": "pause_on_sony_remove", "label": "Pause When Sony Headphones Removed", "type": "toggle", "value": s.pauseOnSonyRemove, "section": "Devices & Focus"],
            ["key": "focus_enabled", "label": "Focus Mode Badge", "type": "toggle", "value": s.focusEnabled, "section": "Devices & Focus"],
            ["key": "focus_replaces_waveform", "label": "Focus Replaces Waveform", "type": "toggle", "value": s.focusReplacesWaveform, "section": "Devices & Focus"],

            ["key": "lock_alerts", "label": "Lock / Unlock Animation", "type": "toggle", "value": s.lockAlerts, "section": "Lock Screen"],
            ["key": "lock_sounds", "label": "Lock / Unlock Chimes", "type": "toggle", "value": s.lockSounds, "section": "Lock Screen"],
            ["key": "enable_lock_screen", "label": "Lock Screen Widgets", "type": "toggle", "value": s.enableLockScreen, "section": "Lock Screen"],
            ["key": "lock_screen_style", "label": "Widget Material", "type": "choice", "value": s.lockScreenStyle, "section": "Lock Screen", "options": [
                ["value": "glass", "label": "Glass"],
                ["value": "frosted", "label": "Frosted"],
                ["value": "clear", "label": "Clear"],
            ]],
            ["key": "keep_awake", "label": "Keep Display Awake", "type": "toggle", "value": s.keepAwake, "section": "Lock Screen"],

            ["key": "notch_adjusted_width", "label": "Notch Width Tuning", "type": "slider", "value": s.notchAdjustedWidth, "min": -30, "max": 60, "step": 2, "unit": "pt", "section": "Notch Tuning"],
            ["key": "notch_adjusted_height", "label": "Notch Height Tuning", "type": "slider", "value": s.notchAdjustedHeight, "min": -4, "max": 12, "step": 1, "unit": "pt", "section": "Notch Tuning"],

            ["key": "preview_volume", "label": "Preview Volume HUD", "type": "button", "section": "Previews"],
            ["key": "preview_brightness", "label": "Preview Brightness HUD", "type": "button", "section": "Previews"],
            ["key": "preview_airpods", "label": "Preview 3D AirPods", "type": "button", "section": "Previews"],
            ["key": "preview_unlock", "label": "Preview Unlock Shackle", "type": "button", "section": "Previews"],
            ["key": "preview_event", "label": "Preview Meeting Peek", "type": "button", "section": "Previews"],
        ]
        return ["settings": items]
    }

    func setSetting(key: String, value: Any?) -> [String: Any] {
        switch key {
        case "expand_notch":
            _ = setExpanded(nil)
        case "request_calendar":
            systemMonitors.requestCalendarAccess { [weak self] _ in self?.pushState() }
        case "preview_volume":
            _ = hudTool(["kind": "volume", "value": 0.72, "preview": true])
        case "preview_brightness":
            _ = hudTool(["kind": "brightness", "value": 0.68, "preview": true])
        case "preview_airpods":
            _ = peekTool(["preset": "airpods"])
        case "preview_unlock":
            _ = peekTool(["preset": "lock"])
        case "preview_event":
            _ = peekTool(["preset": "event"])
        default:
            var patch: [String: Any] = [:]
            if let value { patch[key] = value }
            _ = configure(patch)
        }
        return settingsReply()
    }

    func handleEvent(name: String, payload: [String: Any]) {
        switch name {
        case "voice_state":
            let active = (payload["active"] as? Bool) ?? false
            lock.lock()
            let changed = voiceActive != active
            voiceActive = active
            if active { expanded = false }
            lock.unlock()
            if changed { pushState() }
        case "notch_action":
            handleUIAction(payload)
        default:
            break
        }
    }

    func handleUIAction(_ payload: [String: Any]) {
        guard let action = payload["action"] as? String else { return }
        let s = currentSettings()
        switch action {
        case "media_toggle", "media_play", "media_pause", "media_next", "media_previous", "media_shuffle", "media_repeat", "media_open", "media_favorite", "media_copy_link", "media_speed":
            let verb = action.replacingOccurrences(of: "media_", with: "")
            let mapped = verb == "open" ? "open_app" : verb
            NotchWidgetSoundEngine.shared.performHaptic(s.haptics)
            let speed = (payload["speed"] as? NSNumber)?.doubleValue
            controlQueue.async { [mediaMonitor] in _ = mediaMonitor.control(mapped, speed: speed) }
        case "media_seek":
            if let pos = (payload["position"] as? NSNumber)?.doubleValue {
                controlQueue.async { [mediaMonitor] in _ = mediaMonitor.control("seek", position: pos) }
            }
        case "volume_set":
            if let vol = (payload["value"] as? NSNumber)?.doubleValue {
                _ = hudMonitor.setVolume(vol, emitHUD: false)
                pushState()
            }
        case "expand":
            let open = (payload["open"] as? Bool) ?? true
            let mode = payload["mode"] as? String
            _ = setExpanded(open, mode: mode)
        case "set_mode":
            if let mode = payload["mode"] as? String, ["duo", "nowPlaying", "calendar"].contains(mode) {
                NotchWidgetSoundEngine.shared.performHaptic(s.haptics)
                lock.lock()
                settings.expandedMode = mode
                let updated = settings
                lock.unlock()
                NotchWidgetSettingsStore.save(updated)
                pushState()
            }
        case "cycle_activity":
            let order = ["duo", "nowPlaying", "calendar"]
            let idx = order.firstIndex(of: s.expandedMode) ?? 0
            let nextMode = order[(idx + 1) % order.count]
            _ = setExpanded(true, mode: nextMode)
        case "dismiss_peek":
            clearPeek()
        case "open_url":
            if let raw = payload["url"] as? String, let url = URL(string: raw) {
                NSWorkspace.shared.open(url)
            }
        case "calendar_open_app":
            let ts = (payload["date"] as? NSNumber)?.doubleValue
            let date = ts.map { Date(timeIntervalSince1970: $0) } ?? Date()
            systemMonitors.openCalendarApp(preferred: s.calendarApp, date: date)
        case "request_calendar":
            systemMonitors.requestCalendarAccess { [weak self] _ in self?.pushState() }
        case "toggle_keep_awake":
            _ = configure(["keep_awake": !s.keepAwake])
        default:
            break
        }
    }

    func status() -> [String: Any] {
        lock.lock()
        let s = settings
        let m = media
        let h = hud
        let p = peek
        let b = battery
        let f = focus
        let w = weather
        let evs = events
        let exp = expanded
        lock.unlock()

        return [
            "ok": true,
            "enabled": s.enabled,
            "expanded": exp,
            "settings": s.toJSON(),
            "media": m.toJSON(),
            "hud": h.toJSON(),
            "peek": p.toJSON(),
            "battery": b.toJSON(),
            "focus": f.toJSON(),
            "weather": w.toJSON(),
            "calendar": [
                "authorized": systemMonitors.calendarAuthorized,
                "count": evs.count,
                "events": evs.map { $0.toJSON() },
            ],
            "permissions": [
                "accessibility": hudMonitor.hasAccessibilityPermission,
                "calendar": systemMonitors.calendarAuthorized,
            ],
        ]
    }

    func configure(_ args: [String: Any]) -> [String: Any] {
        if (args["open_accessibility_settings"] as? Bool) == true {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
        if (args["request_calendar"] as? Bool) == true {
            systemMonitors.requestCalendarAccess { [weak self] _ in self?.pushState() }
        }
        lock.lock()
        settings.apply(args)
        let updated = settings
        lock.unlock()
        systemMonitors.setKeepAwake(updated.keepAwake)
        systemMonitors.refreshSonyWearMonitor()
        NotchWidgetSettingsStore.save(updated)
        pushState()
        return status()
    }

    func mediaTool(_ args: [String: Any]) -> [String: Any] {
        let action = (args["action"] as? String) ?? "toggle"
        let pos = (args["position"] as? NSNumber)?.doubleValue
        let speed = (args["speed"] as? NSNumber)?.doubleValue
        NotchWidgetSoundEngine.shared.performHaptic(currentSettings().haptics)
        return mediaMonitor.control(action, position: pos, speed: speed)
    }

    func hudTool(_ args: [String: Any]) -> [String: Any] {
        let kind = (args["kind"] as? String) ?? "volume"
        let preview = (args["preview"] as? Bool) ?? false
        let muted = args["muted"] as? Bool
        let value = (args["value"] as? NSNumber)?.doubleValue
        let delta = (args["delta"] as? NSNumber)?.doubleValue

        if preview {
            let h = hudMonitor.previewHUD(kind: kind, value: value, muted: muted ?? false)
            return ["ok": true, "hud": h.toJSON()]
        }
        switch kind {
        case "brightness":
            let target = value ?? (hudMonitor.currentBrightness() + (delta ?? 0))
            return ["ok": true, "hud": hudMonitor.setBrightness(target).toJSON()]
        case "keyboard":
            let target = value ?? (hudMonitor.currentKeyboardBrightness() + (delta ?? 0))
            return ["ok": true, "hud": hudMonitor.setKeyboardBrightness(target).toJSON()]
        default:
            if let muted, value == nil && delta == nil {
                let cur = hudMonitor.currentVolume()
                return ["ok": true, "hud": hudMonitor.setVolume(cur.level, muted: muted).toJSON()]
            }
            let cur = hudMonitor.currentVolume()
            let target = value ?? (cur.level + (delta ?? 0))
            return ["ok": true, "hud": hudMonitor.setVolume(target, muted: muted).toJSON()]
        }
    }

    func peekTool(_ args: [String: Any]) -> [String: Any] {
        if (args["dismiss"] as? Bool) == true {
            clearPeek()
            return ["ok": true, "dismissed": true]
        }
        let preset = (args["preset"] as? String) ?? ""
        switch preset {
        case "airpods":
            let video = NotchWidgetSettingsStore.assetPath("airpods-pro-2.mp4")
            showPeek(kind: "bluetooth", title: "AirPods Pro", subtitle: "Connected", icon: "airpodspro", colorHex: "#8DEB92", badgeText: "94%", batteryPercent: 94, videoPath: video, duration: 2.2, chime: .bluetooth)
        case "charging":
            let b = systemMonitors.batterySnapshot()
            showPeek(kind: "battery", title: "Charging", subtitle: "\(b.percentage)% · Power Adapter", icon: "bolt.fill", colorHex: "#8DEB92", badgeText: "\(b.percentage)%", batteryPercent: b.percentage, chime: .charging)
        case "low_battery":
            showPeek(kind: "battery", title: "Low Battery", subtitle: "15% remaining", icon: "battery.25", colorHex: "#FA6375", badgeText: "15%", batteryPercent: 15, chime: .lowBattery)
        case "focus":
            showPeek(kind: "focus", title: "Do Not Disturb", subtitle: "Focus enabled", icon: "moon.fill", colorHex: "#A855F7", badgeText: "On")
        case "lock":
            showPeek(kind: "lock", title: "Unlocked", subtitle: "Welcome back", icon: "lock.open.fill", colorHex: "#7DD3FC", isUnlocking: true, chime: .unlock)
        case "event":
            showPeek(kind: "calendar", title: "Design Sync", subtitle: "Starts in 5 min", icon: "calendar", colorHex: "#38BDF8", actionLabel: "Join", actionURL: "https://meet.google.com", chime: .event)
        case "leave":
            showPeek(kind: "leave", title: "Time to Leave", subtitle: "Design Studio · 14 min drive", icon: "car.fill", colorHex: "#F59E0B", badgeText: "14m", chime: .directions)
        default:
            let title = (args["title"] as? String) ?? "Friday Notch"
            let subtitle = (args["subtitle"] as? String) ?? ""
            let icon = (args["icon"] as? String) ?? "sparkles"
            let color = (args["color"] as? String) ?? "#2DD4BF"
            let badge = (args["badge"] as? String) ?? ""
            showPeek(kind: "custom", title: title, subtitle: subtitle, icon: icon, colorHex: color, badgeText: badge)
        }
        lock.lock()
        let current = peek
        lock.unlock()
        return ["ok": true, "peek": current.toJSON()]
    }

    func calendarTool(_ args: [String: Any]) -> [String: Any] {
        let action = (args["action"] as? String) ?? "list"
        if action == "request" {
            let group = DispatchGroup()
            var granted = false
            group.enter()
            systemMonitors.requestCalendarAccess { ok in granted = ok; group.leave() }
            _ = group.wait(timeout: .now() + 15)
            return ["ok": true, "authorized": granted, "events": systemMonitors.calendarSnapshot().map { $0.toJSON() }]
        }
        if action == "join" {
            let evs = systemMonitors.calendarSnapshot()
            let id = args["event_id"] as? String
            let match = id.flatMap { target in evs.first(where: { $0.id == target }) }
                ?? evs.first(where: { !$0.meetingURL.isEmpty })
            guard let ev = match, !ev.meetingURL.isEmpty, let url = URL(string: ev.meetingURL) else {
                return ["error": "No upcoming event has a meeting link to join."]
            }
            NSWorkspace.shared.open(url)
            return ["ok": true, "joined": ev.title, "url": ev.meetingURL]
        }
        systemMonitors.refreshCalendar(triggerPeek: false)
        let evs = systemMonitors.calendarSnapshot()
        return ["ok": true, "authorized": systemMonitors.calendarAuthorized, "count": evs.count, "events": evs.map { $0.toJSON() }]
    }

    func setExpanded(_ open: Bool?, mode: String? = nil) -> [String: Any] {
        lock.lock()
        let nextOpen = open ?? !expanded
        expanded = nextOpen
        if let mode, ["duo", "nowPlaying", "calendar"].contains(mode) {
            settings.expandedMode = mode
            NotchWidgetSettingsStore.save(settings)
        }
        let s = settings
        lock.unlock()
        NotchWidgetSoundEngine.shared.performHaptic(s.haptics)
        pushState()
        return ["ok": true, "expanded": nextOpen, "mode": s.expandedMode]
    }

    private func currentSettings() -> NotchWidgetSettings {
        lock.lock(); defer { lock.unlock() }; return settings
    }

    private func handleMediaUpdate(_ snap: NotchWidgetMediaSnapshot, trackChanged: Bool) {
        lock.lock()
        media = snap
        if snap.isPlaying { sonyPausedAt = nil }
        let s = settings
        let isExpanded = expanded
        lock.unlock()
        if trackChanged && s.enabled && s.nowPlayingEnabled && !isExpanded && snap.isPlaying {
            let shownTitle = s.hideMediaTitleExtras ? snap.cleanTitle : snap.title
            showPeek(
                kind: "media",
                title: shownTitle,
                subtitle: snap.artist.isEmpty ? snap.appName : snap.artist,
                icon: "music.note",
                colorHex: snap.artworkColorHex,
                badgeText: snap.appName
            )
        } else {
            pushState()
        }
    }

    private func handleHUD(_ hudState: NotchWidgetHUDState) {
        let s = currentSettings()
        guard s.enabled && s.hudEnabled else { return }
        NotchWidgetSoundEngine.shared.performHaptic(s.haptics, pattern: .generic)
        lock.lock()
        hud = hudState
        hudClearWork?.cancel()
        let seq = hudState.sequence
        let work = DispatchWorkItem { [weak self] in self?.clearHUD(sequence: seq) }
        hudClearWork = work
        lock.unlock()
        pushQueue.asyncAfter(deadline: .now() + s.hudDuration, execute: work)
        pushState()
    }

    private func clearHUD(sequence: Int) {
        lock.lock()
        guard hud.sequence == sequence else { lock.unlock(); return }
        hud.active = false
        lock.unlock()
        pushState()
    }

    private func handleBattery(prev: NotchWidgetBatteryState, next: NotchWidgetBatteryState) {
        let s = currentSettings()
        lock.lock()
        battery = next
        lock.unlock()
        guard s.enabled && s.batteryAlerts else { pushState(); return }
        if !prev.isCharging && next.isCharging {
            showPeek(kind: "battery", title: "Charging", subtitle: "\(next.percentage)% · Power Adapter", icon: "bolt.fill", colorHex: "#8DEB92", badgeText: "\(next.percentage)%", batteryPercent: next.percentage, chime: .charging)
        } else if s.notifyOnLowPowerMode && !prev.isLowPower && next.isLowPower {
            showPeek(kind: "battery", title: "Low Power", subtitle: "\(next.percentage)% remaining", icon: "battery.50", colorHex: "#FCD34D", badgeText: "On", batteryPercent: next.percentage, chime: .lowPower)
        } else if systemMonitors.shouldWarnLowBattery(current: next, threshold: s.lowBatteryThreshold) {
            showPeek(kind: "battery", title: "Low Battery", subtitle: "\(next.percentage)% remaining", icon: "battery.25", colorHex: "#FA6375", badgeText: "\(next.percentage)%", batteryPercent: next.percentage, chime: .lowBattery)
        } else {
            pushState()
        }
    }

    private func handleFocus(_ next: NotchWidgetFocusState) {
        let s = currentSettings()
        lock.lock()
        focus = next
        lock.unlock()
        guard s.enabled && s.focusEnabled else { pushState(); return }
        if next.active {
            let isSleep = next.id == "com.apple.sleep.sleep-mode"
            showPeek(kind: "focus", title: next.name, subtitle: "Focus On", icon: next.symbol, colorHex: next.colorHex, badgeText: "On", chime: (isSleep && s.playSoundOnSleepFocus) ? .sleep : nil)
        } else {
            showPeek(kind: "focus", title: "Focus Off", subtitle: "Notifications resumed", icon: "moon", colorHex: "#94A3B8", badgeText: "Off")
        }
    }

    private func handleBluetooth(name: String, icon: String, videoPath: String, battery: Int?) {
        let s = currentSettings()
        guard s.enabled && s.bluetoothAlerts else { return }
        let badge = battery.map { "\($0)%" } ?? "Connected"
        showPeek(kind: "bluetooth", title: name, subtitle: "Connected", icon: icon, colorHex: "#8DEB92", badgeText: badge, batteryPercent: battery, videoPath: s.bluetooth3DModels ? videoPath : "", duration: 2.2, chime: .bluetooth)
    }

    private func handleHeadphonesLost() {
        let s = currentSettings()
        guard s.enabled && s.pauseOnHeadphonesLost, mediaMonitor.current().isPlaying else { return }
        controlQueue.async { [mediaMonitor] in _ = mediaMonitor.control("pause") }
    }

    private func handleSonyWear(_ status: UInt32) {
        if status == 0 {
            lock.lock()
            lastSonyWearStatus = 0
            sonyPausedAt = nil
            lock.unlock()
            return
        }
        let isPlaying = mediaMonitor.current().isPlaying
        var action: String?
        lock.lock()
        let prev = lastSonyWearStatus
        lastSonyWearStatus = status
        let s = settings
        if prev == 1 && status == 4 {
            if s.enabled && s.pauseOnSonyRemove && isPlaying {
                sonyPausedAt = Date()
                action = "pause"
            }
        } else if prev == 4 && status == 1 {
            let pausedAt = sonyPausedAt
            sonyPausedAt = nil
            if s.enabled && s.pauseOnSonyRemove, let pausedAt, Date().timeIntervalSince(pausedAt) <= 60.0, !isPlaying {
                action = "play"
            }
        }
        lock.unlock()
        if let action {
            controlQueue.async { [mediaMonitor] in _ = mediaMonitor.control(action) }
        }
    }

    private func handleLock(locked: Bool, saver: Bool) {
        let s = currentSettings()
        lock.lock()
        let wasLocked = isScreenLocked
        isScreenLocked = locked
        isScreenSaver = saver
        lock.unlock()

        if locked && !wasLocked {
            if s.lockAlerts && s.lockSounds {
                NotchWidgetSoundEngine.shared.play(.lock, enabled: s.sounds)
            }
            pushState()
        } else if !locked && wasLocked {
            if s.enabled && s.lockAlerts {
                showPeek(kind: "lock", title: "Unlocked", subtitle: "Welcome back", icon: "lock.open.fill", colorHex: "#7DD3FC", isUnlocking: true, chime: s.lockSounds ? .unlock : nil)
            } else {
                pushState()
            }
        } else {
            pushState()
        }
    }

    private func handleCalendar(_ list: [NotchWidgetCalendarEvent], indicators: [String: [String]], peekEvent: NotchWidgetCalendarEvent?) {
        let s = currentSettings()
        lock.lock()
        events = list
        monthIndicators = indicators
        lock.unlock()
        if let ev = peekEvent, s.enabled && s.calendarEnabled {
            let mins = max(0, Int(((ev.startTime - Date().timeIntervalSince1970) / 60.0).rounded()))
            let sub = mins <= 0 ? "Starting now" : "In \(mins) min"
            showPeek(
                kind: "calendar",
                title: ev.title,
                subtitle: sub,
                icon: "calendar",
                colorHex: ev.colorHex,
                actionLabel: ev.meetingURL.isEmpty ? "" : (ev.meetingLabel.isEmpty ? "Join" : ev.meetingLabel),
                actionURL: ev.meetingURL,
                chime: s.playSoundOnCalendarEvent ? .event : nil
            )
        } else {
            pushState()
        }
    }

    private func handleTimeToLeave(_ ev: NotchWidgetCalendarEvent, travelMinutes: Int) {
        let s = currentSettings()
        guard s.enabled && s.calendarEnabled && s.notifyWhenTimeToLeave else { return }
        let modeWord = s.transportType == "walk" ? "walk" : (s.transportType == "transit" ? "transit" : "drive")
        let icon = s.transportType == "walk" ? "figure.walk" : (s.transportType == "transit" ? "tram.fill" : "car.fill")
        showPeek(
            kind: "leave",
            title: "Time to Leave · \(ev.title)",
            subtitle: "\(travelMinutes) min \(modeWord) to \(ev.location)",
            icon: icon,
            colorHex: "#FCD34D",
            badgeText: "\(travelMinutes)m",
            chime: s.playSoundOnTimeToLeave ? .directions : nil
        )
    }

    private func showPeek(
        kind: String,
        title: String,
        subtitle: String,
        icon: String,
        colorHex: String,
        badgeText: String = "",
        batteryPercent: Int? = nil,
        videoPath: String = "",
        isUnlocking: Bool = false,
        actionLabel: String = "",
        actionURL: String = "",
        duration: Double? = nil,
        chime: NotchWidgetChime? = nil
    ) {
        let s = currentSettings()
        let life = duration ?? s.peekDuration
        if let chime { NotchWidgetSoundEngine.shared.play(chime, enabled: s.sounds) }
        NotchWidgetSoundEngine.shared.performHaptic(s.haptics)

        lock.lock()
        peekSeq += 1
        let seq = peekSeq
        peek = NotchWidgetPeekState(
            active: true,
            id: UUID().uuidString,
            kind: kind,
            title: title,
            subtitle: subtitle,
            icon: icon,
            colorHex: colorHex,
            badgeText: badgeText,
            batteryPercent: batteryPercent,
            videoPath: videoPath,
            isUnlocking: isUnlocking,
            actionLabel: actionLabel,
            actionURL: actionURL,
            sequence: seq,
            expiresAt: Date().timeIntervalSince1970 + life
        )
        peekClearWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.clearPeek(sequence: seq) }
        peekClearWork = work
        lock.unlock()
        pushQueue.asyncAfter(deadline: .now() + life, execute: work)
        pushState()
    }

    private func clearPeek(sequence: Int? = nil) {
        lock.lock()
        if let sequence, peek.sequence != sequence { lock.unlock(); return }
        peek.active = false
        peekClearWork?.cancel()
        peekClearWork = nil
        lock.unlock()
        pushState()
    }

    private func pushState() {
        pushQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let activeLease = self.lease
            guard self.started, !activeLease.isEmpty else { self.lock.unlock(); return }
            var stateDict = self.settings.toJSON()
            stateDict["expanded"] = self.expanded
            stateDict["calendar_authorized"] = self.systemMonitors.calendarAuthorized
            stateDict["is_screen_locked"] = self.isScreenLocked
            stateDict["is_screen_saver"] = self.isScreenSaver
            stateDict["is_gaming"] = self.isGaming
            stateDict["is_mission_control"] = self.isMissionControl
            stateDict["current_volume"] = self.hudMonitor.currentVolume().level
            stateDict["media"] = self.media.toJSON()
            stateDict["hud"] = self.hud.toJSON()
            stateDict["peek"] = self.peek.toJSON()
            stateDict["battery"] = self.battery.toJSON()
            stateDict["focus"] = self.focus.toJSON()
            stateDict["weather"] = self.weather.toJSON()
            stateDict["events"] = self.events.map { $0.toJSON() }
            stateDict["month_indicators"] = self.monthIndicators
            let payload: [String: Any] = ["op": "notch", "lease": activeLease, "state": stateDict]
            self.lock.unlock()
            _ = self.callHost(payload)
        }
    }

    private func callHost(_ req: [String: Any]) -> [String: Any] {
        lock.lock()
        let cb = hostCallback
        lock.unlock()
        guard let cb,
              let data = try? JSONSerialization.data(withJSONObject: req),
              let raw = String(decoding: data, as: UTF8.self).withCString({ cb($0) })
        else { return [:] }
        defer { free(raw) }
        return (try? JSONSerialization.jsonObject(with: Data(String(cString: raw).utf8))) as? [String: Any] ?? [:]
    }
}
