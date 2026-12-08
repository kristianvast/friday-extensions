import AppKit
import Foundation

public typealias HostCallback = @convention(c) (UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

final class NotchWidgetEngine {
    static let shared = NotchWidgetEngine()

    private let lock = NSLock()
    private let pushQueue = DispatchQueue(label: "friday.notch.push", qos: .userInteractive)
    private var hostCallback: HostCallback?
    private var lease: String = ""
    private var started = false
    private var settings = NotchWidgetSettingsStore.load()
    private var media = NotchWidgetMediaSnapshot()
    private var hud = NotchWidgetHUDState()
    private var peek = NotchWidgetPeekState()
    private var battery = NotchWidgetBatteryState()
    private var focus = NotchWidgetFocusState()
    private var events: [NotchWidgetCalendarEvent] = []
    private var expanded = false
    private var voiceActive = false
    private var peekSeq = 0
    private var hudClearWork: DispatchWorkItem?
    private var peekClearWork: DispatchWorkItem?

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
            isEnabled: { [weak self] in
                guard let self else { return false }
                let s = self.currentSettings()
                return s.enabled && s.hudEnabled
            },
            durationProvider: { [weak self] in
                self?.currentSettings().hudDuration ?? 1.6
            },
            onHUD: { [weak self] hudState in
                self?.handleHUD(hudState)
            }
        )
        systemMonitors.start(
            settings: { [weak self] in self?.currentSettings() ?? NotchWidgetSettings() },
            onBattery: { [weak self] prev, next in self?.handleBattery(prev: prev, next: next) },
            onFocus: { [weak self] next in self?.handleFocus(next) },
            onBluetooth: { [weak self] name, icon, pct in self?.handleBluetooth(name: name, icon: icon, battery: pct) },
            onLock: { [weak self] locked in self?.handleLock(locked: locked) },
            onCalendar: { [weak self] list, peekEvent in self?.handleCalendar(list, peekEvent: peekEvent) }
        )

        lock.lock()
        battery = systemMonitors.batterySnapshot()
        focus = systemMonitors.focusSnapshot()
        events = systemMonitors.calendarSnapshot()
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
        case "media_toggle", "media_play", "media_pause", "media_next", "media_previous", "media_shuffle", "media_repeat", "media_open":
            let verb = action.replacingOccurrences(of: "media_", with: "")
            let mapped = verb == "open" ? "open_app" : verb
            NotchWidgetSoundEngine.shared.performHaptic(s.haptics)
            _ = mediaMonitor.control(mapped)
        case "media_seek":
            if let pos = (payload["position"] as? NSNumber)?.doubleValue {
                _ = mediaMonitor.control("seek", position: pos)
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
        case "dismiss_peek":
            clearPeek()
        case "open_url":
            if let raw = payload["url"] as? String, let url = URL(string: raw) {
                DispatchQueue.main.async { NSWorkspace.shared.open(url) }
            }
        case "request_calendar":
            systemMonitors.requestCalendarAccess { [weak self] _ in
                self?.pushState()
            }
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
                DispatchQueue.main.async { NSWorkspace.shared.open(url) }
            }
        }
        if (args["request_calendar"] as? Bool) == true {
            systemMonitors.requestCalendarAccess { [weak self] _ in self?.pushState() }
        }
        lock.lock()
        settings.apply(args)
        let updated = settings
        lock.unlock()
        NotchWidgetSettingsStore.save(updated)
        pushState()
        return status()
    }

    func mediaTool(_ args: [String: Any]) -> [String: Any] {
        let action = (args["action"] as? String) ?? "toggle"
        let pos = (args["position"] as? NSNumber)?.doubleValue
        NotchWidgetSoundEngine.shared.performHaptic(currentSettings().haptics)
        return mediaMonitor.control(action, position: pos)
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
            let h = hudMonitor.setBrightness(target)
            return ["ok": true, "hud": h.toJSON()]
        case "keyboard":
            let target = value ?? (hudMonitor.currentKeyboardBrightness() + (delta ?? 0))
            let h = hudMonitor.setKeyboardBrightness(target)
            return ["ok": true, "hud": h.toJSON()]
        default:
            if let muted, value == nil && delta == nil {
                let cur = hudMonitor.currentVolume()
                let h = hudMonitor.setVolume(cur.level, muted: muted)
                return ["ok": true, "hud": h.toJSON()]
            }
            let cur = hudMonitor.currentVolume()
            let target = value ?? (cur.level + (delta ?? 0))
            let h = hudMonitor.setVolume(target, muted: muted)
            return ["ok": true, "hud": h.toJSON()]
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
            showPeek(kind: "bluetooth", title: "AirPods Pro", subtitle: "Connected", icon: "airpodspro", colorHex: "#34D399", badgeText: "94%", batteryPercent: 94, chime: .bluetooth)
        case "charging":
            let b = systemMonitors.batterySnapshot()
            showPeek(kind: "battery", title: "Charging", subtitle: "\(b.percentage)% · Power Adapter", icon: "bolt.fill", colorHex: "#34D399", badgeText: "\(b.percentage)%", batteryPercent: b.percentage, chime: .charging)
        case "low_battery":
            showPeek(kind: "battery", title: "Low Battery", subtitle: "15% remaining", icon: "battery.25", colorHex: "#F59E0B", badgeText: "15%", batteryPercent: 15, chime: .lowBattery)
        case "focus":
            showPeek(kind: "focus", title: "Do Not Disturb", subtitle: "Focus enabled", icon: "moon.fill", colorHex: "#8B5CF6", badgeText: "On")
        case "lock":
            showPeek(kind: "lock", title: "Unlocked", subtitle: "Welcome back", icon: "lock.open.fill", colorHex: "#38BDF8", chime: .unlock)
        case "event":
            showPeek(kind: "calendar", title: "Design Sync", subtitle: "Starts in 5 min", icon: "calendar", colorHex: "#38BDF8", actionLabel: "Join", actionURL: "https://meet.google.com", chime: .event)
        default:
            let title = (args["title"] as? String) ?? "Friday Notch"
            let subtitle = (args["subtitle"] as? String) ?? ""
            let icon = (args["icon"] as? String) ?? "sparkles"
            let color = (args["color"] as? String) ?? "#34D399"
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
            systemMonitors.requestCalendarAccess { ok in
                granted = ok
                group.leave()
            }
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
            DispatchQueue.main.async { NSWorkspace.shared.open(url) }
            return ["ok": true, "joined": ev.title, "url": ev.meetingURL]
        }
        systemMonitors.refreshCalendar(triggerPeek: false)
        let evs = systemMonitors.calendarSnapshot()
        return [
            "ok": true,
            "authorized": systemMonitors.calendarAuthorized,
            "count": evs.count,
            "events": evs.map { $0.toJSON() },
        ]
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

    func settingsReply() -> [String: Any] {
        ["settings": settingsItems()]
    }

    func setSetting(key: String, value: Any?) -> [String: Any] {
        let result: [String: Any]
        switch key {
        case "toggle_expand":
            result = setExpanded(nil)
        case "open_accessibility_settings":
            result = configure(["open_accessibility_settings": true])
        case "request_calendar":
            result = configure(["request_calendar": true])
        case "preview_volume":
            result = hudTool(["kind": "volume", "value": 0.75, "preview": true])
        case "preview_brightness":
            result = hudTool(["kind": "brightness", "value": 0.68, "preview": true])
        case "preview_airpods":
            result = peekTool(["preset": "airpods"])
        case "preview_charging":
            result = peekTool(["preset": "charging"])
        case "preview_event":
            result = peekTool(["preset": "event"])
        case "expanded_mode":
            guard let mode = value as? String, ["duo", "nowPlaying", "calendar"].contains(mode) else {
                return ["settings": settingsItems(), "error": "Expanded mode must be duo, nowPlaying, or calendar."]
            }
            result = configure(["expanded_mode": mode])
        case "hud_progress_style":
            guard let style = value as? String, ["stylized", "accent", "white", "decibel"].contains(style) else {
                return ["settings": settingsItems(), "error": "HUD bar style must be stylized, accent, white, or decibel."]
            }
            result = configure(["hud_progress_style": style])
        case "waveform_style":
            guard let style = value as? String, ["artwork", "color", "mono", "gradient"].contains(style) else {
                return ["settings": settingsItems(), "error": "Waveform style must be artwork, color, mono, or gradient."]
            }
            result = configure(["waveform_style": style])
        case "enabled", "now_playing_enabled", "live_waveform", "hud_enabled", "calendar_enabled",
             "battery_alerts", "bluetooth_alerts", "focus_enabled", "lock_alerts",
             "swipe_gestures", "expand_on_hover":
            guard let flag = value as? Bool else {
                return ["settings": settingsItems(), "error": "\(key) must be a boolean."]
            }
            result = configure([key: flag])
        default:
            return ["settings": settingsItems(), "error": "Unknown setting '\(key)'."]
        }
        var reply: [String: Any] = ["settings": settingsItems()]
        if let err = result["error"] as? String {
            reply["error"] = err
        }
        return reply
    }

    private func settingsItems() -> [[String: Any]] {
        lock.lock()
        let s = settings
        let m = media
        let f = focus
        let exp = expanded
        lock.unlock()

        let statusValue: String
        if !s.enabled {
            statusValue = "Paused"
        } else {
            var parts = ["Active in Notch"]
            if m.active && !m.title.isEmpty {
                parts.append(m.artist.isEmpty ? m.title : "\(m.title) · \(m.artist)")
            }
            if f.active {
                parts.append(f.name.isEmpty ? "Focus" : f.name)
            }
            statusValue = parts.joined(separator: " · ")
        }

        var items: [[String: Any]] = [
            ["key": "status", "label": "Status", "type": "status", "value": statusValue],
            ["key": "enabled", "label": "Active", "type": "toggle", "value": s.enabled],
            ["key": "toggle_expand", "label": exp ? "Collapse" : "Expand", "type": "button", "detail": "Toggle the notch view"],
        ]

        if !hudMonitor.hasAccessibilityPermission {
            items.append([
                "key": "open_accessibility_settings",
                "label": "Open Settings",
                "type": "button",
                "detail": "Allow Accessibility to replace Volume & Brightness HUDs",
            ])
        }
        if s.calendarEnabled && !systemMonitors.calendarAuthorized {
            items.append([
                "key": "request_calendar",
                "label": "Allow",
                "type": "button",
                "detail": "Calendar access for upcoming meetings in the notch",
            ])
        }

        items.append(contentsOf: [
            [
                "key": "expanded_mode",
                "label": "Expanded",
                "type": "choice",
                "value": s.expandedMode,
                "options": [
                    ["value": "duo", "label": "Duo"],
                    ["value": "nowPlaying", "label": "Music"],
                    ["value": "calendar", "label": "Calendar"],
                ],
                "section": "Layout",
            ],
            [
                "key": "hud_progress_style",
                "label": "HUD Bar",
                "type": "choice",
                "value": s.hudProgressStyle,
                "options": [
                    ["value": "stylized", "label": "Stylized"],
                    ["value": "accent", "label": "Accent"],
                    ["value": "white", "label": "White"],
                    ["value": "decibel", "label": "Decibel"],
                ],
                "section": "Layout",
            ],
            [
                "key": "waveform_style",
                "label": "Waveform",
                "type": "choice",
                "value": s.waveformStyle,
                "options": [
                    ["value": "artwork", "label": "Artwork"],
                    ["value": "color", "label": "Mint"],
                    ["value": "mono", "label": "Mono"],
                    ["value": "gradient", "label": "Gradient"],
                ],
                "section": "Layout",
            ],
            ["key": "now_playing_enabled", "label": "Now Playing", "type": "toggle", "value": s.nowPlayingEnabled, "section": "Features"],
            ["key": "live_waveform", "label": "Waveform", "type": "toggle", "value": s.liveWaveform, "section": "Features"],
            ["key": "hud_enabled", "label": "HUDs", "type": "toggle", "value": s.hudEnabled, "section": "Features"],
            ["key": "calendar_enabled", "label": "Calendar", "type": "toggle", "value": s.calendarEnabled, "section": "Features"],
            ["key": "battery_alerts", "label": "Battery", "type": "toggle", "value": s.batteryAlerts, "section": "Alerts & Gestures"],
            ["key": "bluetooth_alerts", "label": "AirPods", "type": "toggle", "value": s.bluetoothAlerts, "section": "Alerts & Gestures"],
            ["key": "focus_enabled", "label": "Focus", "type": "toggle", "value": s.focusEnabled, "section": "Alerts & Gestures"],
            ["key": "lock_alerts", "label": "Lock Chimes", "type": "toggle", "value": s.lockAlerts, "section": "Alerts & Gestures"],
            ["key": "swipe_gestures", "label": "Swipe", "type": "toggle", "value": s.swipeGestures, "section": "Alerts & Gestures"],
            ["key": "expand_on_hover", "label": "Hover Open", "type": "toggle", "value": s.expandOnHover, "section": "Alerts & Gestures"],
            ["key": "preview_volume", "label": "Volume", "type": "button", "detail": "Preview Volume HUD", "section": "Preview"],
            ["key": "preview_brightness", "label": "Brightness", "type": "button", "detail": "Preview Brightness HUD", "section": "Preview"],
            ["key": "preview_airpods", "label": "AirPods", "type": "button", "detail": "Preview AirPods alert", "section": "Preview"],
            ["key": "preview_charging", "label": "Charging", "type": "button", "detail": "Preview Charging alert", "section": "Preview"],
            ["key": "preview_event", "label": "Event", "type": "button", "detail": "Preview Calendar peek", "section": "Preview"],
        ])
        return items
    }

    private func currentSettings() -> NotchWidgetSettings {
        lock.lock(); defer { lock.unlock() }; return settings
    }

    private func handleMediaUpdate(_ snap: NotchWidgetMediaSnapshot, trackChanged: Bool) {
        lock.lock()
        media = snap
        let s = settings
        let isExpanded = expanded
        lock.unlock()
        if trackChanged && s.enabled && s.nowPlayingEnabled && !isExpanded && snap.isPlaying {
            showPeek(
                kind: "media",
                title: snap.title,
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
        let work = DispatchWorkItem { [weak self] in
            self?.clearHUD(sequence: seq)
        }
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
            showPeek(kind: "battery", title: "Charging", subtitle: "\(next.percentage)% · Power Adapter", icon: "bolt.fill", colorHex: "#34D399", badgeText: "\(next.percentage)%", batteryPercent: next.percentage, chime: .charging)
        } else if !prev.isLowPower && next.isLowPower {
            showPeek(kind: "battery", title: "Low Power Mode", subtitle: "\(next.percentage)% remaining", icon: "battery.50", colorHex: "#F59E0B", badgeText: "On", batteryPercent: next.percentage, chime: .lowBattery)
        } else if systemMonitors.shouldWarnLowBattery(current: next, threshold: s.lowBatteryThreshold) {
            showPeek(kind: "battery", title: "Low Battery", subtitle: "\(next.percentage)% remaining", icon: "battery.25", colorHex: "#EF4444", badgeText: "\(next.percentage)%", batteryPercent: next.percentage, chime: .lowBattery)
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
            showPeek(kind: "focus", title: next.name, subtitle: "Focus On", icon: next.symbol, colorHex: next.colorHex, badgeText: "On")
        } else {
            showPeek(kind: "focus", title: "Focus Off", subtitle: "Notifications resumed", icon: "moon", colorHex: "#94A3B8", badgeText: "Off")
        }
    }

    private func handleBluetooth(name: String, icon: String, battery: Int?) {
        let s = currentSettings()
        guard s.enabled && s.bluetoothAlerts else { return }
        let badge = battery.map { "\($0)%" } ?? "Connected"
        showPeek(kind: "bluetooth", title: name, subtitle: "Audio Connected", icon: icon, colorHex: "#34D399", badgeText: badge, batteryPercent: battery, chime: .bluetooth)
    }

    private func handleLock(locked: Bool) {
        let s = currentSettings()
        guard s.enabled && s.lockAlerts else { return }
        if locked {
            NotchWidgetSoundEngine.shared.play(.lock, enabled: s.sounds && s.lockSounds)
        } else {
            showPeek(kind: "lock", title: "Unlocked", subtitle: "Welcome back", icon: "lock.open.fill", colorHex: "#38BDF8", chime: s.lockSounds ? .unlock : nil)
        }
    }

    private func handleCalendar(_ list: [NotchWidgetCalendarEvent], peekEvent: NotchWidgetCalendarEvent?) {
        let s = currentSettings()
        lock.lock()
        events = list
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
                chime: .event
            )
        } else {
            pushState()
        }
    }

    private func showPeek(
        kind: String,
        title: String,
        subtitle: String,
        icon: String,
        colorHex: String,
        badgeText: String = "",
        batteryPercent: Int? = nil,
        actionLabel: String = "",
        actionURL: String = "",
        chime: NotchWidgetChime? = nil
    ) {
        let s = currentSettings()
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
            actionLabel: actionLabel,
            actionURL: actionURL,
            sequence: seq,
            expiresAt: Date().timeIntervalSince1970 + s.peekDuration
        )
        peekClearWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.clearPeek(sequence: seq)
        }
        peekClearWork = work
        lock.unlock()
        pushQueue.asyncAfter(deadline: .now() + s.peekDuration, execute: work)
        pushState()
    }

    private func clearPeek(sequence: Int? = nil) {
        lock.lock()
        if let sequence, peek.sequence != sequence {
            lock.unlock()
            return
        }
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
            let payload: [String: Any] = [
                "op": "notch",
                "lease": activeLease,
                "state": [
                    "enabled": self.settings.enabled,
                    "expanded": self.expanded,
                    "expanded_mode": self.settings.expandedMode,
                    "expand_on_hover": self.settings.expandOnHover,
                    "swipe_gestures": self.settings.swipeGestures,
                    "haptics": self.settings.haptics,
                    "now_playing_enabled": self.settings.nowPlayingEnabled,
                    "live_waveform": self.settings.liveWaveform,
                    "waveform_style": self.settings.waveformStyle,
                    "hud_enabled": self.settings.hudEnabled,
                    "hud_progress_style": self.settings.hudProgressStyle,
                    "hud_show_percentage": self.settings.hudShowPercentage,
                    "focus_enabled": self.settings.focusEnabled,
                    "focus_replaces_waveform": self.settings.focusReplacesWaveform,
                    "calendar_enabled": self.settings.calendarEnabled,
                    "calendar_authorized": self.systemMonitors.calendarAuthorized,
                    "hide_in_fullscreen": self.settings.hideInFullscreen,
                    "media": self.media.toJSON(),
                    "hud": self.hud.toJSON(),
                    "peek": self.peek.toJSON(),
                    "battery": self.battery.toJSON(),
                    "focus": self.focus.toJSON(),
                    "events": self.events.map { $0.toJSON() },
                ],
            ]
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
