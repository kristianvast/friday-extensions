import AppKit
import Foundation

typealias JSON = [String: Any]

private let instructions = "Use daypad_* tools when the user wants to show or hide their desktop Daypad paper calendar, flip to the next/previous day, jump to a date or back to today, tear off the page, customize paper theme (auto/light/dark), size (small/large), always-on-top, midnight auto-turn, sounds, or Friday agenda display, check today's events/reminders/brief on the pad, or jot a short red-pen note on a date."

private final class DaypadEngine: @unchecked Sendable {
    static let shared = DaypadEngine()

    private let lock = NSLock()
    private var config: DaypadConfig = DaypadConfig.load()
    private var shownDate: Date
    private var lastObservedTodayKey: String
    private var loaded = false
    private let sounds = PaperSounds()
    private var controller: DaypadWindowController?

    private var hasLiveAppKit: Bool {
        ProcessInfo.processInfo.environment["FRIDAY_DAYPAD_HEADLESS"] != "1" && NSApp != nil && NSApp.isRunning
    }

    private init() {
        let initial = DaypadConfig.load()
        self.config = initial
        let now = Date()
        self.lastObservedTodayKey = DayInfo.dayKey(for: now)
        if let saved = initial.shownDate, let parsed = DayInfo.parseDayKey(saved) {
            self.shownDate = parsed
        } else {
            self.shownDate = now
        }
        FridayContextStore.shared.onAgendaUpdated = { [weak self] _ in
            self?.repaintUI()
        }
    }

    func load() -> JSON {
        let shouldShow = lock.withLock { () -> Bool in
            config = DaypadConfig.load()
            if let saved = config.shownDate, let parsed = DayInfo.parseDayKey(saved) {
                shownDate = parsed
            }
            sounds.isEnabled = config.soundEnabled
            loaded = true
            return config.visible
        }
        if hasLiveAppKit && shouldShow {
            ensureUIOnMain { ctrl in ctrl.show() }
        }
        return status()
    }

    func unload() {
        lock.withLock { loaded = false }
        sounds.stopAll()
        if hasLiveAppKit {
            DispatchQueue.main.async { [weak self] in
                self?.controller?.teardown()
                self?.controller = nil
            }
        }
    }

    func status() -> JSON {
        let (cfg, date, isLoaded) = lock.withLock { (config, shownDate, loaded) }
        let locale = (cfg.language?.isEmpty == false) ? Locale(identifier: cfg.language!) : Locale.current
        let info = DayInfo(date, calendar: .current, locale: locale)
        let todayKey = DayInfo.dayKey(for: Date())
        let agenda = FridayContextStore.shared.agenda(
            for: date,
            redPenNote: cfg.notes[info.dayKey],
            includeSaved: cfg.showSavedItem
        )
        return [
            "loaded": isLoaded,
            "date": info.dayKey,
            "today": todayKey,
            "is_today": info.dayKey == todayKey,
            "weekday": info.weekdayName,
            "month": info.monthName,
            "day": info.dayNumber,
            "year": info.yearString,
            "day_of_year": info.dayOfYear,
            "week_of_year": info.weekOfYear,
            "moon_phase": info.moonName,
            "moon_fraction": round(info.moonPhase * 1000) / 1000,
            "config": cfg.toJSON(),
            "agenda": agenda.toJSON(),
        ]
    }

    func show(_ args: JSON) -> JSON {
        if let rawVisible = args["visible"], !(rawVisible is Bool) {
            return ["error": "visible must be true or false."]
        }
        if let rawCover = args["cover"], !(rawCover is Bool) {
            return ["error": "cover must be true or false."]
        }

        let (cfg, date) = lock.withLock { () -> (DaypadConfig, Date) in
            if let v = args["visible"] as? Bool {
                config.visible = v
            } else if args["render_preview_path"] == nil {
                config.visible = true
            }
            if let c = args["cover"] as? Bool {
                config.showCover = c
            }
            config.save()
            return (config, shownDate)
        }

        if hasLiveAppKit {
            ensureUIOnMain { ctrl in
                if cfg.visible {
                    ctrl.show()
                    if args["cover"] as? Bool == true { ctrl.showCoverPage() }
                } else {
                    ctrl.hide()
                }
            }
        }

        var out = status()
        if let previewPath = args["render_preview_path"] as? String, !previewPath.isEmpty {
            let darkOverride = (args["dark"] as? Bool) ?? cfg.isDarkResolved()
            let rippedLeft = (args["ripped_left"] as? Bool) ?? false
            let rippedRight = (args["ripped_right"] as? Bool) ?? false
            let agenda = FridayContextStore.shared.agenda(
                for: date,
                redPenNote: cfg.notes[DayInfo.dayKey(for: date)],
                includeSaved: cfg.showSavedItem,
                fetchCalendarAsync: false
            )
            if let img = PageRenderer.renderCompositePreview(
                date: date,
                today: Date(),
                agenda: agenda,
                dark: darkOverride,
                showCover: (args["cover"] as? Bool) ?? cfg.showCover,
                showAgenda: cfg.showFridayAgenda,
                language: cfg.language,
                ripped: [rippedLeft, rippedRight]
            ), PageRenderer.writePNG(img, to: previewPath) {
                out["preview_path"] = previewPath
            } else {
                return ["error": "Could not render Daypad preview PNG to \(previewPath)."]
            }
        }
        return out
    }

    func turn(_ args: JSON) -> JSON {
        let cal = Calendar.current
        let direction = (args["direction"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let dateStr = (args["date"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let daysArg = (args["days"] as? NSNumber)?.intValue

        var action = "next"
        var targetDate: Date?
        var isTear = false

        if let dateStr, !dateStr.isEmpty {
            guard let parsed = DayInfo.parseDayKey(dateStr, calendar: cal) else {
                return ["error": "Invalid date '\(dateStr)'. Use YYYY-MM-DD."]
            }
            targetDate = parsed
            action = "jump"
        } else if let daysArg {
            guard daysArg != 0, abs(daysArg) <= 3650 else {
                return ["error": "days must be a non-zero integer between -3650 and 3650."]
            }
            let base = lock.withLock { shownDate }
            targetDate = cal.date(byAdding: .day, value: daysArg, to: base)
            action = daysArg > 0 ? "next" : "prev"
        } else if let direction, !direction.isEmpty {
            switch direction {
            case "next", "forward", "up", "tomorrow":
                let base = lock.withLock { shownDate }
                let wasCover = lock.withLock { config.showCover }
                targetDate = wasCover ? base : cal.date(byAdding: .day, value: 1, to: base)
                action = "next"
            case "prev", "previous", "back", "down", "yesterday":
                let base = lock.withLock { shownDate }
                targetDate = cal.date(byAdding: .day, value: -1, to: base)
                action = "prev"
            case "today", "now", "reset":
                targetDate = Date()
                action = "today"
            case "tear", "rip", "tear_off", "tear-off":
                let base = lock.withLock { shownDate }
                let wasCover = lock.withLock { config.showCover }
                targetDate = wasCover ? base : cal.date(byAdding: .day, value: 1, to: base)
                isTear = true
                action = "tear"
            default:
                return ["error": "Invalid direction '\(direction)'. Use next, prev, today, or tear."]
            }
        } else {
            let base = lock.withLock { shownDate }
            let wasCover = lock.withLock { config.showCover }
            targetDate = wasCover ? base : cal.date(byAdding: .day, value: 1, to: base)
            action = "next"
        }

        guard let finalDate = targetDate else {
            return ["error": "Could not compute target date."]
        }

        let newKey = DayInfo.dayKey(for: finalDate, calendar: cal)
        lock.withLock {
            shownDate = finalDate
            config.shownDate = newKey
            config.showCover = false
            if isTear { config.tornCount += 1 }
            config.save()
        }

        if hasLiveAppKit {
            ensureUIOnMain { ctrl in
                ctrl.show()
                if isTear {
                    ctrl.tearCurrentPage()
                } else if action == "next" && daysArg == nil {
                    ctrl.turn(delta: 1)
                } else if action == "prev" && daysArg == nil {
                    ctrl.turn(delta: -1)
                } else {
                    ctrl.jump(to: finalDate, animated: true)
                }
            }
        } else if isTear {
            sounds.playRip()
        } else {
            sounds.playTurn()
        }

        var out = status()
        out["action"] = action
        out["torn"] = isTear
        return out
    }

    func configure(_ args: JSON) -> JSON {
        var errorMessage: String?

        lock.withLock {
            if let raw = args["appearance"] as? String {
                if let parsed = DaypadAppearance.parse(raw) {
                    config.appearance = parsed
                } else {
                    errorMessage = "Invalid appearance '\(raw)'. Use auto, light, or dark."
                    return
                }
            }
            if let raw = args["size"] as? String {
                if let parsed = DaypadSize.parse(raw) {
                    config.size = parsed
                } else {
                    errorMessage = "Invalid size '\(raw)'. Use small or large."
                    return
                }
            }
            if let v = args["always_on_top"] as? Bool {
                config.alwaysOnTop = v
            } else if args["always_on_top"] != nil {
                errorMessage = "always_on_top must be true or false."
                return
            }
            if let v = args["auto_turn_midnight"] as? Bool {
                config.autoTurnMidnight = v
            } else if args["auto_turn_midnight"] != nil {
                errorMessage = "auto_turn_midnight must be true or false."
                return
            }
            if let v = args["sound"] as? Bool {
                config.soundEnabled = v
                sounds.isEnabled = v
            } else if args["sound"] != nil {
                errorMessage = "sound must be true or false."
                return
            }
            if let v = args["show_agenda"] as? Bool {
                config.showFridayAgenda = v
            } else if args["show_agenda"] != nil {
                errorMessage = "show_agenda must be true or false."
                return
            }
            if let v = args["show_saved"] as? Bool {
                config.showSavedItem = v
            } else if args["show_saved"] != nil {
                errorMessage = "show_saved must be true or false."
                return
            }
            if let rawLang = args["language"] as? String {
                let cleaned = rawLang.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if cleaned.isEmpty || cleaned == "auto" || cleaned == "system" {
                    config.language = nil
                } else {
                    let allowed = ["en", "nb", "no", "de", "fr", "es", "it", "pt", "nl", "ru", "ja", "zh", "bg"]
                    if allowed.contains(cleaned) {
                        config.language = cleaned
                    } else {
                        errorMessage = "Unsupported language '\(rawLang)'. Supported: \(allowed.joined(separator: ", ")), or auto."
                        return
                    }
                }
            }
            config.save()
        }

        if let errorMessage { return ["error": errorMessage] }
        if hasLiveAppKit {
            ensureUIOnMain { ctrl in ctrl.applyConfig() }
        }
        return status()
    }

    func agenda(_ args: JSON) -> JSON {
        let cal = Calendar.current
        let targetDate: Date
        if let dateStr = (args["date"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !dateStr.isEmpty {
            guard let parsed = DayInfo.parseDayKey(dateStr, calendar: cal) else {
                return ["error": "Invalid date '\(dateStr)'. Use YYYY-MM-DD."]
            }
            targetDate = parsed
        } else {
            targetDate = lock.withLock { shownDate }
        }

        let key = DayInfo.dayKey(for: targetDate, calendar: cal)

        if args["clear_note"] as? Bool == true {
            lock.withLock {
                config.notes.removeValue(forKey: key)
                config.save()
            }
            repaintUI()
        } else if let note = args["note"] as? String {
            let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
            lock.withLock {
                if trimmed.isEmpty {
                    config.notes.removeValue(forKey: key)
                } else {
                    config.notes[key] = String(trimmed.prefix(120))
                }
                config.save()
            }
            repaintUI()
        }

        if args["refresh"] as? Bool == true {
            _ = FridayContextStore.shared.refreshCalendarSync(for: targetDate)
            repaintUI()
        }

        let (noteVal, includeSaved) = lock.withLock { (config.notes[key], config.showSavedItem) }
        let dayAgenda = FridayContextStore.shared.agenda(
            for: targetDate,
            redPenNote: noteVal,
            includeSaved: includeSaved,
            fetchCalendarAsync: false
        )
        return dayAgenda.toJSON()
    }

    func tick() -> JSON {
        let now = Date()
        let todayKey = DayInfo.dayKey(for: now)
        var note: String?

        let shouldAutoTurn: Bool = lock.withLock {
            let rolledOver = todayKey != lastObservedTodayKey
            lastObservedTodayKey = todayKey
            if config.autoTurnMidnight && config.shownDate != todayKey && config.lastAutoTurnDay != todayKey {
                config.lastAutoTurnDay = todayKey
                config.shownDate = todayKey
                config.showCover = false
                shownDate = now
                config.save()
                if rolledOver {
                    let info = DayInfo(now)
                    note = "Daypad turned the page to \(info.weekdayName.capitalized), \(info.dayNumber) \(info.monthName.capitalized)."
                }
                return true
            }
            return false
        }

        if shouldAutoTurn && hasLiveAppKit {
            ensureUIOnMain { ctrl in ctrl.jump(to: now, animated: true) }
        } else {
            repaintUI()
        }

        if let note { return ["note": note] }
        return [:]
    }

    func handleEvent(name: String, payload: JSON) -> JSON {
        if name.contains("calendar") || name.contains("reminder") || name.contains("brief") || name.contains("memory") {
            FridayContextStore.shared.invalidateCache()
            repaintUI()
        }
        return ["ok": true, "event": name, "handled": true]
    }

    private func repaintUI() {
        guard hasLiveAppKit else { return }
        DispatchQueue.main.async { [weak self] in
            self?.controller?.repaint()
        }
    }

    private func ensureUIOnMain(_ body: @escaping @MainActor (DaypadWindowController) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.controller == nil {
                let ctrl = DaypadWindowController(sounds: self.sounds)
                ctrl.configSnapshot = { [weak self] in
                    self?.lock.withLock { self?.config ?? DaypadConfig() } ?? DaypadConfig()
                }
                ctrl.currentDate = { [weak self] in
                    self?.lock.withLock { self?.shownDate ?? Date() } ?? Date()
                }
                ctrl.agendaProvider = { [weak self] date in
                    guard let self else { return nil }
                    let key = DayInfo.dayKey(for: date)
                    let (note, saved) = self.lock.withLock { (self.config.notes[key], self.config.showSavedItem) }
                    return FridayContextStore.shared.agenda(for: date, redPenNote: note, includeSaved: saved)
                }
                ctrl.onDateChanged = { [weak self] newDate in
                    guard let self else { return }
                    let key = DayInfo.dayKey(for: newDate)
                    self.lock.withLock {
                        self.shownDate = newDate
                        self.config.shownDate = key
                        self.config.save()
                    }
                }
                ctrl.onCoverDismissed = { [weak self] in
                    self?.lock.withLock {
                        self?.config.showCover = false
                        self?.config.save()
                    }
                }
                ctrl.onTorn = { [weak self] in
                    self?.lock.withLock {
                        self?.config.tornCount += 1
                        self?.config.save()
                    }
                }
                ctrl.onPositionChanged = { [weak self] origin in
                    self?.lock.withLock {
                        self?.config.windowOriginX = Double(origin.x)
                        self?.config.windowOriginY = Double(origin.y)
                        self?.config.save()
                    }
                }
                ctrl.onMutateConfig = { [weak self] mutate in
                    guard let self else { return }
                    self.lock.withLock {
                        mutate(&self.config)
                        self.sounds.isEnabled = self.config.soundEnabled
                        self.config.save()
                    }
                    self.controller?.applyConfig()
                }
                ctrl.onRefreshAgenda = { [weak self] in
                    guard let self else { return }
                    let date = self.lock.withLock { self.shownDate }
                    DispatchQueue.global(qos: .userInitiated).async {
                        _ = FridayContextStore.shared.refreshCalendarSync(for: date)
                        self.repaintUI()
                    }
                }
                self.controller = ctrl
            }
            if let ctrl = self.controller {
                body(ctrl)
            }
        }
    }
}

@_cdecl("friday_plugin")
public func fridayPlugin(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let input = (try? JSONSerialization.jsonObject(with: Data(String(cString: request).utf8))) as? JSON ?? [:]
    let args = input["arguments"] as? JSON ?? [:]
    let reply: JSON

    switch input["op"] as? String {
    case "describe":
        reply = [
            "instructions": instructions,
            "tick": 60,
            "tools": [
                [
                    "name": "daypad_status",
                    "description": "Read the Daypad desktop paper calendar's current date, moon phase, week/day-of-year, visual settings, and Friday agenda summary.",
                    "parameters": ["type": "object", "properties": [:]],
                ],
                [
                    "name": "daypad_show",
                    "description": "Show or hide the Daypad desktop paper calendar, display its gesture instruction cover page, or render a preview PNG.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "visible": ["type": "boolean", "description": "Show (true) or hide (false) the Daypad window."],
                            "cover": ["type": "boolean", "description": "Show the How It Works gesture cover sheet."],
                            "render_preview_path": ["type": "string", "description": "Optional path to write a rendered PNG snapshot of the Daypad."],
                            "dark": ["type": "boolean", "description": "Optional light/dark override for preview rendering."],
                        ],
                    ],
                ],
                [
                    "name": "daypad_turn",
                    "description": "Flip or tear the Daypad calendar page: next day, previous day, jump back to today, tear the page off, jump to a YYYY-MM-DD date, or step by N days.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "direction": ["type": "string", "description": "next, prev, today, or tear"],
                            "date": ["type": "string", "description": "Target date in YYYY-MM-DD format"],
                            "days": ["type": "integer", "description": "Relative day offset (positive or negative)"],
                        ],
                    ],
                ],
                [
                    "name": "daypad_configure",
                    "description": "Customize Daypad's paper theme (auto, light, dark), size (small, large), always-on-top, midnight auto-turn, paper sounds, Friday agenda strip, saved note resurfacing, or language.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "appearance": ["type": "string", "description": "auto, light, or dark"],
                            "size": ["type": "string", "description": "small or large"],
                            "always_on_top": ["type": "boolean", "description": "Float above windows instead of sitting behind them on the desktop"],
                            "auto_turn_midnight": ["type": "boolean", "description": "Automatically turn the page at midnight"],
                            "sound": ["type": "boolean", "description": "Enable or disable procedural paper swish and rip sounds"],
                            "show_agenda": ["type": "boolean", "description": "Show Friday's Google Calendar events, reminders, and morning brief on the paper page"],
                            "show_saved": ["type": "boolean", "description": "Resurface a saved item from Friday memory on the paper page"],
                            "language": ["type": "string", "description": "Language code (en, nb, de, fr, es, it, pt, nl, ru, ja, zh, bg) or auto"],
                        ],
                    ],
                ],
                [
                    "name": "daypad_agenda",
                    "description": "Read or refresh the Friday Calendar events, reminders, morning brief, and resurfaced saved note for a day, or jot/clear a short red-pen note on that date.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "date": ["type": "string", "description": "Optional YYYY-MM-DD date (defaults to the currently shown page)"],
                            "note": ["type": "string", "description": "Optional short red-pen note to jot onto that day's page"],
                            "clear_note": ["type": "boolean", "description": "Remove any red-pen note on that day"],
                            "refresh": ["type": "boolean", "description": "Force a fresh sync of Google Calendar events for that day"],
                        ],
                    ],
                ],
            ],
        ]
    case "load":
        reply = DaypadEngine.shared.load()
    case "call":
        switch input["tool"] as? String {
        case "daypad_status":
            reply = DaypadEngine.shared.status()
        case "daypad_show":
            reply = DaypadEngine.shared.show(args)
        case "daypad_turn":
            reply = DaypadEngine.shared.turn(args)
        case "daypad_configure":
            reply = DaypadEngine.shared.configure(args)
        case "daypad_agenda":
            reply = DaypadEngine.shared.agenda(args)
        default:
            reply = ["error": "Unknown daypad tool."]
        }
    case "tick":
        reply = DaypadEngine.shared.tick()
    case "event":
        let name = input["name"] as? String ?? ""
        let payload = input["payload"] as? JSON ?? [:]
        reply = DaypadEngine.shared.handleEvent(name: name, payload: payload)
    case "stop":
        reply = [:]
    case "unload":
        DaypadEngine.shared.unload()
        reply = [:]
    default:
        reply = ["error": "Unknown op."]
    }

    let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}
