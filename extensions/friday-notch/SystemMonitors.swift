import AppKit
import CoreAudio
import EventKit
import Foundation
import IOKit.ps

struct NotchWidgetFocusState: Equatable {
    var active: Bool = false
    var name: String = ""
    var symbol: String = "moon.fill"
    var colorHex: String = "#A78BFA"

    func toJSON() -> [String: Any] {
        [
            "active": active,
            "name": name,
            "symbol": symbol,
            "color_hex": colorHex,
        ]
    }
}

struct NotchWidgetBatteryState: Equatable {
    var percentage: Int = 100
    var isCharging: Bool = false
    var isPluggedIn: Bool = false
    var isLowPower: Bool = false
    var hasBattery: Bool = false

    func toJSON() -> [String: Any] {
        [
            "percentage": percentage,
            "is_charging": isCharging,
            "is_plugged_in": isPluggedIn,
            "is_low_power": isLowPower,
            "has_battery": hasBattery,
        ]
    }
}

struct NotchWidgetCalendarEvent: Equatable {
    var id: String
    var title: String
    var startTime: Double
    var endTime: Double
    var isAllDay: Bool
    var calendarTitle: String
    var colorHex: String
    var location: String
    var meetingURL: String
    var meetingLabel: String

    func toJSON() -> [String: Any] {
        [
            "id": id,
            "title": title,
            "start_time": startTime,
            "end_time": endTime,
            "is_all_day": isAllDay,
            "calendar_title": calendarTitle,
            "color_hex": colorHex,
            "location": location,
            "meeting_url": meetingURL,
            "meeting_label": meetingLabel,
        ]
    }
}

struct NotchWidgetPeekState: Equatable {
    var active: Bool = false
    var id: String = ""
    var kind: String = ""
    var title: String = ""
    var subtitle: String = ""
    var icon: String = "sparkles"
    var colorHex: String = "#34D399"
    var badgeText: String = ""
    var batteryPercent: Int? = nil
    var actionLabel: String = ""
    var actionURL: String = ""
    var sequence: Int = 0
    var expiresAt: Double = 0

    func toJSON() -> [String: Any] {
        var json: [String: Any] = [
            "active": active,
            "id": id,
            "kind": kind,
            "title": title,
            "subtitle": subtitle,
            "icon": icon,
            "color_hex": colorHex,
            "badge_text": badgeText,
            "action_label": actionLabel,
            "action_url": actionURL,
            "sequence": sequence,
            "expires_at": expiresAt,
        ]
        if let batteryPercent { json["battery_percent"] = batteryPercent }
        return json
    }
}

final class SystemMonitors {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "friday.notch.system", qos: .utility)
    private let eventStore = EKEventStore()

    private var battery = NotchWidgetBatteryState()
    private var focus = NotchWidgetFocusState()
    private var events: [NotchWidgetCalendarEvent] = []
    private var connectedAudioDevice: String = ""
    private var warnedLowBattery = false
    private var peekedEventIDs = Set<String>()
    private var observers: [NSObjectProtocol] = []
    private var distObservers: [NSObjectProtocol] = []
    private var pollTimer: DispatchSourceTimer?

    private var onBatteryChange: ((NotchWidgetBatteryState, NotchWidgetBatteryState) -> Void)?
    private var onFocusChange: ((NotchWidgetFocusState) -> Void)?
    private var onBluetoothConnect: ((String, String, Int?) -> Void)?
    private var onLockChange: ((Bool) -> Void)?
    private var onCalendarUpdate: (([NotchWidgetCalendarEvent], NotchWidgetCalendarEvent?) -> Void)?
    private var settingsProvider: () -> NotchWidgetSettings = { NotchWidgetSettings() }

    func start(
        settings: @escaping () -> NotchWidgetSettings,
        onBattery: @escaping (NotchWidgetBatteryState, NotchWidgetBatteryState) -> Void,
        onFocus: @escaping (NotchWidgetFocusState) -> Void,
        onBluetooth: @escaping (String, String, Int?) -> Void,
        onLock: @escaping (Bool) -> Void,
        onCalendar: @escaping ([NotchWidgetCalendarEvent], NotchWidgetCalendarEvent?) -> Void
    ) {
        lock.lock()
        settingsProvider = settings
        onBatteryChange = onBattery
        onFocusChange = onFocus
        onBluetoothConnect = onBluetooth
        onLockChange = onLock
        onCalendarUpdate = onCalendar
        lock.unlock()

        battery = readBattery()
        focus = readFocus()
        connectedAudioDevice = currentOutputDeviceName()
        refreshCalendar(triggerPeek: false)

        let lowPowerObs = NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.queue.async { self?.pollBattery() }
        }
        observers.append(lowPowerObs)

        let calObs = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: eventStore,
            queue: nil
        ) { [weak self] _ in
            self?.queue.async { self?.refreshCalendar(triggerPeek: false) }
        }
        observers.append(calObs)

        let dnc = DistributedNotificationCenter.default()
        distObservers.append(dnc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.onLockChange?(true) }
        })
        distObservers.append(dnc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.onLockChange?(false) }
        })

        var devAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devAddr, queue) { [weak self] _, _ in
            self?.checkAudioDeviceChange()
        }

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2.0, repeating: 8.0, leeway: .seconds(1))
        var ticks = 0
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            ticks += 1
            self.pollBattery()
            self.pollFocus()
            if ticks % 4 == 0 {
                self.refreshCalendar(triggerPeek: true)
            }
        }
        pollTimer = timer
        timer.resume()
    }

    func stop() {
        pollTimer?.cancel()
        pollTimer = nil
        for obs in observers { NotificationCenter.default.removeObserver(obs) }
        observers.removeAll()
        for obs in distObservers { DistributedNotificationCenter.default().removeObserver(obs) }
        distObservers.removeAll()
    }

    func batterySnapshot() -> NotchWidgetBatteryState {
        lock.lock(); defer { lock.unlock() }; return battery
    }

    func focusSnapshot() -> NotchWidgetFocusState {
        lock.lock(); defer { lock.unlock() }; return focus
    }

    func calendarSnapshot() -> [NotchWidgetCalendarEvent] {
        lock.lock(); defer { lock.unlock() }; return events
    }

    var calendarAuthorized: Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        if #available(macOS 14.0, *) {
            return status == .fullAccess || status == .authorized
        }
        return status == .authorized
    }

    func requestCalendarAccess(completion: @escaping (Bool) -> Void) {
        if #available(macOS 14.0, *) {
            eventStore.requestFullAccessToEvents { [weak self] granted, _ in
                if granted { self?.queue.async { self?.refreshCalendar(triggerPeek: false) } }
                completion(granted)
            }
        } else {
            eventStore.requestAccess(to: .event) { [weak self] granted, _ in
                if granted { self?.queue.async { self?.refreshCalendar(triggerPeek: false) } }
                completion(granted)
            }
        }
    }

    private func pollBattery() {
        let next = readBattery()
        lock.lock()
        let prev = battery
        let changed = next != prev
        battery = next
        if next.percentage > settingsProvider().lowBatteryThreshold + 3 || next.isCharging {
            warnedLowBattery = false
        }
        let cb = onBatteryChange
        lock.unlock()
        if changed {
            cb?(prev, next)
        }
    }

    func shouldWarnLowBattery(current: NotchWidgetBatteryState, threshold: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard current.hasBattery, !current.isCharging, !current.isPluggedIn, current.percentage <= threshold, !warnedLowBattery else {
            return false
        }
        warnedLowBattery = true
        return true
    }

    private func readBattery() -> NotchWidgetBatteryState {
        var state = NotchWidgetBatteryState()
        state.isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return state }
        for item in list {
            guard let desc = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any] else { continue }
            guard (desc[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            state.hasBattery = true
            let cur = (desc[kIOPSCurrentCapacityKey] as? Int) ?? 100
            let maxCap = max(1, (desc[kIOPSMaxCapacityKey] as? Int) ?? 100)
            state.percentage = min(100, max(0, Int((Double(cur) / Double(maxCap) * 100.0).rounded())))
            state.isCharging = (desc[kIOPSIsChargingKey] as? Bool) ?? false
            state.isPluggedIn = (desc[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            break
        }
        return state
    }

    private func checkAudioDeviceChange() {
        let name = currentOutputDeviceName()
        guard !name.isEmpty, name != connectedAudioDevice else { return }
        connectedAudioDevice = name
        let lower = name.lowercased()
        let isExternalHeadphones = lower.contains("airpods")
            || lower.contains("beats")
            || lower.contains("headphone")
            || lower.contains("buds")
            || lower.contains("bose")
            || lower.contains("sony")
            || lower.contains("wh-")
            || lower.contains("wf-")
            || outputIsBluetooth()
        guard isExternalHeadphones else { return }

        let icon: String
        if lower.contains("airpods max") {
            icon = "airpodsmax"
        } else if lower.contains("airpods pro") {
            icon = "airpodspro"
        } else if lower.contains("airpods") {
            icon = "airpods.gen3"
        } else if lower.contains("beats") {
            icon = "beats.headphones"
        } else {
            icon = "headphones"
        }
        let batteryPct = lookupBluetoothBattery(matching: name)
        onBluetoothConnect?(name, icon, batteryPct)
    }

    private func defaultOutputDevice() -> AudioDeviceID? {
        var dev = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr,
              dev != kAudioObjectUnknown else { return nil }
        return dev
    }

    private func currentOutputDeviceName() -> String {
        guard let dev = defaultOutputDevice() else { return "" }
        var cfName: CFString = "" as CFString
        var nameSize = UInt32(MemoryLayout<CFString>.size)
        var nameAddr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(dev, &nameAddr, 0, nil, &nameSize, &cfName) == noErr else { return "" }
        return cfName as String
    }

    private func outputIsBluetooth() -> Bool {
        guard let dev = defaultOutputDevice() else { return false }
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &transport) == noErr else { return false }
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    private func lookupBluetoothBattery(matching name: String) -> Int? {
        let lower = name.lowercased()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/ioreg")
        proc.arguments = ["-r", "-k", "BatteryPercent", "-l"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            var currentMatches = false
            for line in text.components(separatedBy: "\n") {
                if line.contains("\"Product\"") {
                    currentMatches = line.lowercased().contains(lower) || lower.contains("airpods") && line.lowercased().contains("airpods")
                } else if currentMatches && line.contains("\"BatteryPercent\"") {
                    let digits = line.components(separatedBy: "=").last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if let pct = Int(digits), (0...100).contains(pct) { return pct }
                }
            }
        } catch {}
        return nil
    }

    private func pollFocus() {
        let next = readFocus()
        lock.lock()
        let changed = next != focus
        focus = next
        let cb = onFocusChange
        lock.unlock()
        if changed {
            cb?(next)
        }
    }

    private func readFocus() -> NotchWidgetFocusState {
        let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/DoNotDisturb/DB")
        let assertionsURL = base.appendingPathComponent("Assertions.json")
        guard let data = try? Data(contentsOf: assertionsURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let records = json["data"] as? [[String: Any]],
              let store = records.first?["storeAssertionRecords"] as? [[String: Any]],
              let first = store.first,
              let details = first["assertionDetails"] as? [String: Any],
              let modeID = details["assertionDetailsModeIdentifier"] as? String,
              !modeID.isEmpty
        else {
            return NotchWidgetFocusState()
        }

        let mapped = mapFocusMode(modeID)
        var name = mapped.name
        var symbol = mapped.symbol
        var colorHex = mapped.colorHex

        let cfgURL = base.appendingPathComponent("ModeConfigurations.json")
        if let cfgData = try? Data(contentsOf: cfgURL),
           let cfgJson = try? JSONSerialization.jsonObject(with: cfgData) as? [String: Any],
           let cfgRecords = cfgJson["data"] as? [[String: Any]],
           let configs = cfgRecords.first?["modeConfigurations"] as? [String: Any],
           let entry = configs[modeID] as? [String: Any],
           let mode = entry["mode"] as? [String: Any] {
            if let customName = mode["name"] as? String, !customName.isEmpty { name = customName }
            if let customSym = mode["symbolImageName"] as? String, !customSym.isEmpty { symbol = customSym }
            if let tint = mode["tintColorName"] as? String {
                colorHex = mapTintName(tint) ?? colorHex
            }
        }
        return NotchWidgetFocusState(active: true, name: name, symbol: symbol, colorHex: colorHex)
    }

    private func mapFocusMode(_ id: String) -> (name: String, symbol: String, colorHex: String) {
        switch id {
        case "com.apple.donotdisturb.mode.default": return ("Do Not Disturb", "moon.fill", "#8B5CF6")
        case "com.apple.sleep.sleep-mode": return ("Sleep", "bed.double.fill", "#38BDF8")
        case "com.apple.focus.work": return ("Work", "briefcase.fill", "#60A5FA")
        case "com.apple.focus.personal-time": return ("Personal", "person.fill", "#A78BFA")
        case "com.apple.donotdisturb.mode.driving": return ("Driving", "car.fill", "#34D399")
        case "com.apple.donotdisturb.mode.workout", "com.apple.focus.fitness": return ("Fitness", "figure.run", "#4ADE80")
        case "com.apple.focus.gaming": return ("Gaming", "gamecontroller.fill", "#818CF8")
        case "com.apple.focus.reading": return ("Reading", "book.fill", "#F59E0B")
        case "com.apple.focus.mindfulness": return ("Mindfulness", "sparkles", "#2DD4BF")
        case "com.apple.focus.reduce-interruptions": return ("Reduce Interruptions", "sparkles", "#A855F7")
        default: return ("Focus", "moon.fill", "#8B5CF6")
        }
    }

    private func mapTintName(_ name: String) -> String? {
        let lower = name.lowercased()
        if lower.contains("purple") || lower.contains("indigo") { return "#8B5CF6" }
        if lower.contains("blue") || lower.contains("cyan") { return "#38BDF8" }
        if lower.contains("green") || lower.contains("mint") { return "#34D399" }
        if lower.contains("orange") || lower.contains("amber") { return "#FB923C" }
        if lower.contains("pink") || lower.contains("red") { return "#FB7185" }
        if lower.contains("teal") { return "#2DD4BF" }
        return nil
    }

    func refreshCalendar(triggerPeek: Bool) {
        guard calendarAuthorized else {
            lock.lock()
            events = []
            let cb = onCalendarUpdate
            lock.unlock()
            cb?([], nil)
            return
        }
        let now = Date()
        let cal = Calendar.current
        let start = cal.startOfDay(for: now)
        let end = cal.date(byAdding: .day, value: 2, to: start) ?? now.addingTimeInterval(172_800)
        let pred = eventStore.predicateForEvents(withStart: start, end: end, calendars: nil)
        let raw = eventStore.events(matching: pred)
            .filter { $0.endDate > now || $0.isAllDay }
            .sorted { $0.startDate < $1.startDate }
            .prefix(8)

        let mapped: [NotchWidgetCalendarEvent] = raw.map { ev in
            let meeting = extractMeetingLink(from: ev)
            return NotchWidgetCalendarEvent(
                id: ev.eventIdentifier ?? UUID().uuidString,
                title: ev.title ?? "Untitled Event",
                startTime: ev.startDate.timeIntervalSince1970,
                endTime: ev.endDate.timeIntervalSince1970,
                isAllDay: ev.isAllDay,
                calendarTitle: ev.calendar.title,
                colorHex: hexFromCGColor(ev.calendar.cgColor),
                location: ev.location ?? "",
                meetingURL: meeting?.url ?? "",
                meetingLabel: meeting?.label ?? ""
            )
        }

        var peekEvent: NotchWidgetCalendarEvent?
        let leadSeconds = Double(settingsProvider().calendarPeekMinutes) * 60.0
        if triggerPeek && settingsProvider().calendarEnabled {
            for ev in mapped where !ev.isAllDay {
                let until = ev.startTime - now.timeIntervalSince1970
                if until > -30 && until <= leadSeconds && !peekedEventIDs.contains(ev.id) {
                    peekedEventIDs.insert(ev.id)
                    peekEvent = ev
                    break
                }
            }
        }

        lock.lock()
        events = mapped
        let cb = onCalendarUpdate
        lock.unlock()
        cb?(mapped, peekEvent)
    }

    private func extractMeetingLink(from event: EKEvent) -> (url: String, label: String)? {
        let candidates = [event.url?.absoluteString, event.location, event.notes].compactMap { $0 }
        let patterns: [(regex: String, label: String)] = [
            ("https://meet\\.google\\.com/[a-zA-Z0-9-]+", "Google Meet"),
            ("https://[a-zA-Z0-9.-]*zoom\\.us/j/[0-9?&=a-zA-Z0-9_-]+", "Zoom"),
            ("https://facetime\\.apple\\.com/join[^\\s\"'<>]+", "FaceTime"),
            ("https://teams\\.microsoft\\.com/l/meetup-join/[^\\s\"'<>]+", "Teams"),
            ("https://[a-zA-Z0-9.-]*webex\\.com/[^\\s\"'<>]+", "Webex"),
        ]
        for text in candidates {
            for (pattern, label) in patterns {
                if let range = text.range(of: pattern, options: .regularExpression) {
                    return (String(text[range]), label)
                }
            }
        }
        return nil
    }

    private func hexFromCGColor(_ color: CGColor?) -> String {
        guard let color, let ns = NSColor(cgColor: color)?.usingColorSpace(.deviceRGB) else { return "#38BDF8" }
        return String(
            format: "#%02X%02X%02X",
            Int((ns.redComponent * 255).rounded()),
            Int((ns.greenComponent * 255).rounded()),
            Int((ns.blueComponent * 255).rounded())
        )
    }
}
