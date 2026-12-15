import AppKit
import CoreAudio
import CoreLocation
import EventKit
import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import MapKit

struct NotchWidgetFocusState: Equatable {
    var active: Bool = false
    var id: String = ""
    var name: String = ""
    var symbol: String = "moon.fill"
    var colorHex: String = "#A855F7"

    func toJSON() -> [String: Any] {
        [
            "active": active,
            "id": id,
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

struct NotchWidgetWeatherState: Equatable {
    var available: Bool = false
    var temperatureC: Double = 0
    var condition: String = ""
    var symbol: String = "sun.max.fill"
    var precipitationChance: Int = 0
    var locationName: String = ""
    var isNight: Bool = false

    func toJSON() -> [String: Any] {
        [
            "available": available,
            "temperature_c": temperatureC,
            "condition": condition,
            "symbol": symbol,
            "precipitation_chance": precipitationChance,
            "location_name": locationName,
            "is_night": isNight,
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
    var colorHex: String = "#2DD4BF"
    var badgeText: String = ""
    var batteryPercent: Int? = nil
    var videoPath: String = ""
    var isUnlocking: Bool = false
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
            "video_path": videoPath,
            "is_unlocking": isUnlocking,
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
    private var weather = NotchWidgetWeatherState()
    private var events: [NotchWidgetCalendarEvent] = []
    private var monthIndicators: [String: [String]] = [:]
    private var knownHeadphones = Set<AudioDeviceID>()
    private var outputIsHeadphones = false
    private var sonyWearSession: OpaquePointer?
    private var sonyWearKey = ""
    private var warnedLowBattery = false
    private var peekedEventIDs = Set<String>()
    private var peekedLeaveIDs = Set<String>()
    private var lastHourlyChimeHour: Int = -1
    private var lastWeatherFetch: Double = 0
    private var cachedCoords: (lat: Double, lon: Double, city: String)?
    private var keepAwakeAssertion: IOPMAssertionID = 0
    private var isScreenLocked = false
    private var isScreenSaver = false
    private var isGaming = false
    private var isMissionControl = false

    private var observers: [NSObjectProtocol] = []
    private var distObservers: [NSObjectProtocol] = []
    private var pollTimer: DispatchSourceTimer?

    private var onBatteryChange: ((NotchWidgetBatteryState, NotchWidgetBatteryState) -> Void)?
    private var onFocusChange: ((NotchWidgetFocusState) -> Void)?
    private var onBluetoothConnect: ((String, String, String, Int?) -> Void)?
    private var onHeadphonesLost: (() -> Void)?
    private var onSonyWearChange: ((UInt32) -> Void)?
    private var onLockChange: ((Bool, Bool) -> Void)?
    private var onCalendarUpdate: (([NotchWidgetCalendarEvent], [String: [String]], NotchWidgetCalendarEvent?) -> Void)?
    private var onTimeToLeave: ((NotchWidgetCalendarEvent, Int) -> Void)?
    private var onWeatherUpdate: ((NotchWidgetWeatherState) -> Void)?
    private var onContextChange: ((Bool, Bool) -> Void)?
    private var onHourlyChime: (() -> Void)?
    private var settingsProvider: () -> NotchWidgetSettings = { NotchWidgetSettings() }

    func start(
        settings: @escaping () -> NotchWidgetSettings,
        onBattery: @escaping (NotchWidgetBatteryState, NotchWidgetBatteryState) -> Void,
        onFocus: @escaping (NotchWidgetFocusState) -> Void,
        onBluetooth: @escaping (String, String, String, Int?) -> Void,
        onHeadphonesLost: @escaping () -> Void,
        onSonyWear: @escaping (UInt32) -> Void,
        onLock: @escaping (Bool, Bool) -> Void,
        onCalendar: @escaping ([NotchWidgetCalendarEvent], [String: [String]], NotchWidgetCalendarEvent?) -> Void,
        onTimeToLeave: @escaping (NotchWidgetCalendarEvent, Int) -> Void,
        onWeather: @escaping (NotchWidgetWeatherState) -> Void,
        onContext: @escaping (Bool, Bool) -> Void,
        onHourlyChime: @escaping () -> Void
    ) {
        lock.lock()
        settingsProvider = settings
        onBatteryChange = onBattery
        onFocusChange = onFocus
        onBluetoothConnect = onBluetooth
        self.onHeadphonesLost = onHeadphonesLost
        onSonyWearChange = onSonyWear
        onLockChange = onLock
        onCalendarUpdate = onCalendar
        self.onTimeToLeave = onTimeToLeave
        onWeatherUpdate = onWeather
        onContextChange = onContext
        self.onHourlyChime = onHourlyChime
        lock.unlock()

        battery = readBattery()
        focus = readFocus()
        knownHeadphones = Set(outputDevices().filter(isHeadphones))
        outputIsHeadphones = defaultOutputDevice().map(isHeadphones) ?? false
        lastHourlyChimeHour = Calendar.current.component(.hour, from: Date())
        refreshCalendar(triggerPeek: false)
        setKeepAwake(settings().keepAwake)
        queue.async { [weak self] in
            self?.syncSonyWearMonitor()
            self?.refreshWeatherIfNeeded(force: true)
        }

        observers.append(NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.queue.async { self?.pollBattery() }
        })

        observers.append(NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: eventStore,
            queue: nil
        ) { [weak self] _ in
            self?.queue.async { self?.refreshCalendar(triggerPeek: false) }
        })

        let dnc = DistributedNotificationCenter.default()
        distObservers.append(dnc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: nil) { [weak self] _ in
            self?.queue.async {
                self?.lock.lock()
                self?.isScreenLocked = true
                let ss = self?.isScreenSaver ?? false
                self?.lock.unlock()
                self?.onLockChange?(true, ss)
            }
        })
        distObservers.append(dnc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: nil) { [weak self] _ in
            self?.queue.async {
                self?.lock.lock()
                self?.isScreenLocked = false
                self?.isScreenSaver = false
                self?.lock.unlock()
                self?.onLockChange?(false, false)
            }
        })
        distObservers.append(dnc.addObserver(forName: Notification.Name("com.apple.screensaver.didstart"), object: nil, queue: nil) { [weak self] _ in
            self?.queue.async {
                self?.lock.lock()
                self?.isScreenSaver = true
                let locked = self?.isScreenLocked ?? false
                self?.lock.unlock()
                self?.onLockChange?(locked, true)
            }
        })
        distObservers.append(dnc.addObserver(forName: Notification.Name("com.apple.screensaver.didstop"), object: nil, queue: nil) { [weak self] _ in
            self?.queue.async {
                self?.lock.lock()
                self?.isScreenSaver = false
                let locked = self?.isScreenLocked ?? false
                self?.lock.unlock()
                self?.onLockChange?(locked, false)
            }
        })

        var devAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devAddr, queue) { [weak self] _, _ in
            self?.checkOutputChange()
        }
        var listAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &listAddr, queue) { [weak self] _, _ in
            self?.checkHeadphoneArrivals()
        }

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2.0, repeating: 6.0, leeway: .seconds(1))
        var ticks = 0
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            ticks += 1
            self.pollBattery()
            self.pollFocus()
            self.pollContextGuards()
            self.checkHourlyChime()
            if ticks % 5 == 0 {
                self.refreshCalendar(triggerPeek: true)
                self.checkTimeToLeave()
            }
            if ticks % 150 == 0 {
                self.refreshWeatherIfNeeded(force: false)
            }
        }
        pollTimer = timer
        timer.resume()
    }

    func stop() {
        pollTimer?.cancel()
        pollTimer = nil
        queue.sync { self.stopSonyWearMonitor() }
        setKeepAwake(false)
        for obs in observers { NotificationCenter.default.removeObserver(obs) }
        observers.removeAll()
        for obs in distObservers { DistributedNotificationCenter.default().removeObserver(obs) }
        distObservers.removeAll()
    }

    func refreshSonyWearMonitor() {
        queue.async { [weak self] in self?.syncSonyWearMonitor() }
    }

    func setKeepAwake(_ enabled: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if enabled {
            guard keepAwakeAssertion == 0 else { return }
            var id: IOPMAssertionID = 0
            let status = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Friday Notch Keep Awake" as CFString,
                &id
            )
            if status == kIOReturnSuccess {
                keepAwakeAssertion = id
            }
        } else if keepAwakeAssertion != 0 {
            IOPMAssertionRelease(keepAwakeAssertion)
            keepAwakeAssertion = 0
        }
    }

    func batterySnapshot() -> NotchWidgetBatteryState { lock.lock(); defer { lock.unlock() }; return battery }
    func focusSnapshot() -> NotchWidgetFocusState { lock.lock(); defer { lock.unlock() }; return focus }
    func weatherSnapshot() -> NotchWidgetWeatherState { lock.lock(); defer { lock.unlock() }; return weather }
    func calendarSnapshot() -> [NotchWidgetCalendarEvent] { lock.lock(); defer { lock.unlock() }; return events }
    func monthIndicatorsSnapshot() -> [String: [String]] { lock.lock(); defer { lock.unlock() }; return monthIndicators }
    func contextSnapshot() -> (locked: Bool, saver: Bool, gaming: Bool, missionControl: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (isScreenLocked, isScreenSaver, isGaming, isMissionControl)
    }

    var calendarAuthorized: Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        if #available(macOS 14.0, *) { return status == .fullAccess || status == .authorized }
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

    func openCalendarApp(preferred: String, date: Date = Date()) {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        let iso = fmt.string(from: date)
        switch preferred {
        case "fantastical":
            if let url = URL(string: "x-fantastical3://show?date=\(iso)"), NSWorkspace.shared.open(url) { return }
        case "notionCalendar":
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.cron.electron") {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                return
            }
        default:
            break
        }
        let interval = Int(date.timeIntervalSinceReferenceDate)
        if let url = URL(string: "calshow:\(interval)"), NSWorkspace.shared.open(url) { return }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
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

    private func pollContextGuards() {
        let front = NSWorkspace.shared.frontmostApplication
        let bid = (front?.bundleIdentifier ?? "").lowercased()
        let gamingNow = bid.contains("steam") || bid.contains("game") || bid.contains("riot") || bid.contains("blizzard") || bid.contains("epicgames") || bid.contains("minecraft") || bid.contains("roblox")

        var missionNow = false
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] {
            for win in list {
                let owner = (win[kCGWindowOwnerName as String] as? String) ?? ""
                let name = (win[kCGWindowName as String] as? String) ?? ""
                let layer = (win[kCGWindowLayer as String] as? Int) ?? 0
                if owner == "Dock" && (name.contains("Mission Control") || layer == 18) {
                    missionNow = true
                    break
                }
            }
        }

        lock.lock()
        let changed = gamingNow != isGaming || missionNow != isMissionControl
        isGaming = gamingNow
        isMissionControl = missionNow
        let cb = onContextChange
        lock.unlock()
        if changed {
            cb?(gamingNow, missionNow)
        }
    }

    private func checkHourlyChime() {
        let s = settingsProvider()
        guard s.enabled && s.playHourlyChime else { return }
        let now = Date()
        let cal = Calendar.current
        let hour = cal.component(.hour, from: now)
        let minute = cal.component(.minute, from: now)
        if minute == 0 && hour != lastHourlyChimeHour {
            lastHourlyChimeHour = hour
            onHourlyChime?()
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
        if changed { cb?(prev, next) }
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

    private func checkHeadphoneArrivals() {
        let present = Set(outputDevices().filter(isHeadphones))
        let arrived = present.subtracting(knownHeadphones)
        knownHeadphones = present
        for dev in arrived { announceHeadphones(dev) }
    }

    private func checkOutputChange() {
        let nowHeadphones = defaultOutputDevice().map(isHeadphones) ?? false
        let lost = outputIsHeadphones && !nowHeadphones
        outputIsHeadphones = nowHeadphones
        if lost { onHeadphonesLost?() }
        syncSonyWearMonitor()
    }

    private var hasBluetoothUsageDescription: Bool {
        guard let desc = Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") as? String else { return false }
        return !desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func isSonyHeadset(_ dev: AudioDeviceID) -> Bool {
        guard isBluetooth(dev) else { return false }
        let lower = deviceName(dev).lowercased()
        return lower.hasPrefix("wh-")
            || lower.hasPrefix("wf-")
            || lower.hasPrefix("wi-")
            || lower.hasPrefix("linkbuds")
            || lower.hasPrefix("ult")
            || lower.hasPrefix("inzone")
            || lower.contains("sony")
    }

    private func deviceUID(_ dev: AudioDeviceID) -> String {
        var cfUID: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &cfUID) == noErr else { return "" }
        return cfUID as String
    }

    private func bluetoothAddress(from uid: String) -> String {
        guard uid.count >= 17 else { return "" }
        let prefix = String(uid.prefix(17))
        let sep = prefix[prefix.index(prefix.startIndex, offsetBy: 2)]
        guard sep == "-" || sep == ":" else { return "" }
        let parts = prefix.split(separator: sep, omittingEmptySubsequences: false)
        guard parts.count == 6, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isHexDigit) }) else { return "" }
        return parts.joined(separator: ":").uppercased()
    }

    private func syncSonyWearMonitor() {
        let s = settingsProvider()
        guard s.enabled, s.pauseOnSonyRemove, hasBluetoothUsageDescription,
              let dev = defaultOutputDevice(), isSonyHeadset(dev) else {
            stopSonyWearMonitor()
            return
        }
        let name = deviceName(dev)
        let addr = bluetoothAddress(from: deviceUID(dev))
        let key = addr.isEmpty ? name : addr
        guard !key.isEmpty else {
            stopSonyWearMonitor()
            return
        }
        if sonyWearSession != nil && sonyWearKey == key { return }
        stopSonyWearMonitor()
        sonyWearKey = key
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        sonyWearSession = addr.withCString { cAddr in
            name.withCString { cName in
                sony_wear_start(cAddr, cName, { rawCtx, status in
                    guard let rawCtx else { return }
                    let monitor = Unmanaged<SystemMonitors>.fromOpaque(rawCtx).takeUnretainedValue()
                    monitor.onSonyWearChange?(status)
                }, ctx)
            }
        }
    }

    private func stopSonyWearMonitor() {
        if let session = sonyWearSession {
            sony_wear_stop(session)
            sonyWearSession = nil
            sonyWearKey = ""
            onSonyWearChange?(0)
        }
    }

    private func isHeadphones(_ dev: AudioDeviceID) -> Bool {
        let lower = deviceName(dev).lowercased()
        return lower.contains("airpods")
            || lower.contains("beats")
            || lower.contains("headphone")
            || lower.contains("buds")
            || lower.contains("bose")
            || lower.contains("sony")
            || lower.contains("wh-")
            || lower.contains("wf-")
            || isBluetooth(dev)
    }

    private func announceHeadphones(_ dev: AudioDeviceID) {
        let name = deviceName(dev)
        guard !name.isEmpty else { return }
        let lower = name.lowercased()

        let icon: String
        let videoFile: String
        if lower.contains("airpods max") {
            icon = "airpodsmax"
            if lower.contains("blue") { videoFile = "airpods-max-blue.mp4" }
            else if lower.contains("green") { videoFile = "airpods-max-green.mp4" }
            else if lower.contains("midnight") { videoFile = "airpods-max-midnight.mp4" }
            else if lower.contains("starlight") { videoFile = "airpods-max-starlight.mp4" }
            else if lower.contains("orange") { videoFile = "airpods-max-orange.mp4" }
            else if lower.contains("purple") { videoFile = "airpods-max-purple.mp4" }
            else if lower.contains("red") { videoFile = "airpods-max-red.mp4" }
            else if lower.contains("silver") { videoFile = "airpods-max-silver.mp4" }
            else { videoFile = "airpods-max-space-gray.mp4" }
        } else if lower.contains("airpods pro 3") {
            icon = "airpodspro"; videoFile = "airpods-pro-3.mp4"
        } else if lower.contains("airpods pro 2") {
            icon = "airpodspro"; videoFile = "airpods-pro-2.mp4"
        } else if lower.contains("airpods pro") {
            icon = "airpodspro"; videoFile = "airpods-pro-2.mp4"
        } else if lower.contains("airpods 4") {
            icon = "airpods.gen4"; videoFile = "airpods-4.mp4"
        } else if lower.contains("airpods") {
            icon = "airpods.gen3"; videoFile = "airpods-3.mp4"
        } else if lower.contains("beats") {
            icon = "beats.headphones"; videoFile = ""
        } else {
            icon = "headphones"; videoFile = ""
        }
        let videoPath = videoFile.isEmpty ? "" : NotchWidgetSettingsStore.assetPath(videoFile)
        let batteryPct = lookupBluetoothBattery(matching: name)
        onBluetoothConnect?(name, icon, videoPath, batteryPct)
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

    private func outputDevices() -> [AudioDeviceID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr else { return [] }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &devices) == noErr else { return [] }
        return devices.filter { dev in
            var streams = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            return AudioObjectGetPropertyDataSize(dev, &streams, 0, nil, &streamSize) == noErr && streamSize > 0
        }
    }

    private func deviceName(_ dev: AudioDeviceID) -> String {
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

    private func isBluetooth(_ dev: AudioDeviceID) -> Bool {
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
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            proc.waitUntilExit()
            var currentMatches = false
            for line in text.components(separatedBy: "\n") {
                if line.contains("\"Product\"") {
                    currentMatches = line.lowercased().contains(lower) || (lower.contains("airpods") && line.lowercased().contains("airpods"))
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
        if changed { cb?(next) }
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
        else { return NotchWidgetFocusState() }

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
            if let tint = mode["tintColorName"] as? String { colorHex = mapTintName(tint) ?? colorHex }
        }
        return NotchWidgetFocusState(active: true, id: modeID, name: name, symbol: symbol, colorHex: colorHex)
    }

    private func mapFocusMode(_ id: String) -> (name: String, symbol: String, colorHex: String) {
        switch id {
        case "com.apple.donotdisturb.mode.default": return ("Do Not Disturb", "moon.fill", "#A855F7")
        case "com.apple.sleep.sleep-mode": return ("Sleep", "bed.double.fill", "#7DD3FC")
        case "com.apple.focus.work": return ("Work", "briefcase.fill", "#38BDF8")
        case "com.apple.focus.personal-time": return ("Personal", "person.fill", "#A855F7")
        case "com.apple.donotdisturb.mode.driving": return ("Driving", "car.fill", "#2DD4BF")
        case "com.apple.donotdisturb.mode.workout", "com.apple.focus.fitness": return ("Fitness", "figure.run", "#4ADE80")
        case "com.apple.focus.gaming": return ("Gaming", "gamecontroller.fill", "#6366F1")
        case "com.apple.focus.reading": return ("Reading", "book.fill", "#F59E0B")
        case "com.apple.focus.mindfulness": return ("Mindfulness", "sparkles", "#2DD4BF")
        case "com.apple.focus.reduce-interruptions": return ("Reduce Interruptions", "sparkles", "#D946EF")
        default: return ("Focus", "moon.fill", "#A855F7")
        }
    }

    private func mapTintName(_ name: String) -> String? {
        let lower = name.lowercased()
        if lower.contains("purple") || lower.contains("indigo") { return "#A855F7" }
        if lower.contains("blue") || lower.contains("cyan") { return "#38BDF8" }
        if lower.contains("green") || lower.contains("mint") { return "#4ADE80" }
        if lower.contains("orange") || lower.contains("amber") { return "#FB923C" }
        if lower.contains("pink") || lower.contains("red") { return "#FB7185" }
        if lower.contains("teal") { return "#2DD4BF" }
        return nil
    }

    func refreshCalendar(triggerPeek: Bool) {
        guard calendarAuthorized else {
            lock.lock()
            events = []
            monthIndicators = [:]
            let cb = onCalendarUpdate
            lock.unlock()
            cb?([], [:], nil)
            return
        }
        let now = Date()
        let cal = Calendar.current
        let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: now)) ?? cal.startOfDay(for: now)
        let monthEnd = cal.date(byAdding: .month, value: 1, to: monthStart) ?? now.addingTimeInterval(2_592_000)
        let pred = eventStore.predicateForEvents(withStart: monthStart, end: monthEnd, calendars: nil)
        let allMonth = eventStore.events(matching: pred).sorted { $0.startDate < $1.startDate }

        let dayFmt = DateFormatter()
        dayFmt.dateFormat = "yyyy-MM-dd"
        var indicators: [String: [String]] = [:]
        for ev in allMonth {
            let key = dayFmt.string(from: ev.startDate)
            let hex = hexFromCGColor(ev.calendar.cgColor)
            var list = indicators[key] ?? []
            if list.count < 3 && !list.contains(hex) { list.append(hex) }
            indicators[key] = list
        }

        let upcomingWindowEnd = cal.date(byAdding: .day, value: 14, to: cal.startOfDay(for: now)) ?? monthEnd
        let mapped: [NotchWidgetCalendarEvent] = allMonth
            .filter { ($0.endDate > now || $0.isAllDay) && $0.startDate < upcomingWindowEnd }
            .prefix(24)
            .map { ev in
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
        monthIndicators = indicators
        let cb = onCalendarUpdate
        lock.unlock()
        cb?(mapped, indicators, peekEvent)
    }

    private func checkTimeToLeave() {
        let s = settingsProvider()
        guard s.enabled && s.calendarEnabled && s.notifyWhenTimeToLeave else { return }
        guard let coords = cachedCoords else { return }
        let now = Date().timeIntervalSince1970
        let candidates = calendarSnapshot().filter {
            !$0.isAllDay && !$0.location.isEmpty && !$0.location.lowercased().hasPrefix("http")
                && ($0.startTime - now) > 120 && ($0.startTime - now) < 7200
                && !peekedLeaveIDs.contains($0.id)
        }
        guard let next = candidates.first else { return }

        let geocoder = CLGeocoder()
        geocoder.geocodeAddressString(next.location) { [weak self] placemarks, _ in
            guard let self, let destCoord = placemarks?.first?.location?.coordinate else { return }
            let req = MKDirections.Request()
            req.source = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: coords.lat, longitude: coords.lon)))
            req.destination = MKMapItem(placemark: MKPlacemark(coordinate: destCoord))
            switch s.transportType {
            case "walk": req.transportType = .walking
            case "transit": req.transportType = .transit
            default: req.transportType = .automobile
            }
            MKDirections(request: req).calculateETA { [weak self] resp, _ in
                guard let self, let eta = resp?.expectedTravelTime else { return }
                let leaveLead = eta + Double(s.timeToLeaveBuffer) * 60.0
                let until = next.startTime - Date().timeIntervalSince1970
                if until <= leaveLead && until > 0 {
                    self.lock.lock()
                    let inserted = self.peekedLeaveIDs.insert(next.id).inserted
                    let cb = self.onTimeToLeave
                    self.lock.unlock()
                    if inserted {
                        cb?(next, max(1, Int((eta / 60.0).rounded())))
                    }
                }
            }
        }
    }

    func refreshWeatherIfNeeded(force: Bool) {
        let now = Date().timeIntervalSince1970
        if !force && (now - lastWeatherFetch) < 1800 { return }
        lastWeatherFetch = now

        if cachedCoords == nil {
            if let geoURL = URL(string: "https://get.geojs.io/v1/ip/geo.json"),
               let data = try? Data(contentsOf: geoURL),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let latStr = json["latitude"] as? String, let lonStr = json["longitude"] as? String,
               let lat = Double(latStr), let lon = Double(lonStr) {
                cachedCoords = (lat, lon, (json["city"] as? String) ?? "")
            }
        }
        guard let coords = cachedCoords else { return }
        let urlStr = "https://api.open-meteo.com/v1/forecast?latitude=\(coords.lat)&longitude=\(coords.lon)&current=temperature_2m,weather_code,is_day&hourly=precipitation_probability&forecast_days=1"
        guard let url = URL(string: urlStr),
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let current = json["current"] as? [String: Any]
        else { return }

        let temp = (current["temperature_2m"] as? NSNumber)?.doubleValue ?? 0
        let code = (current["weather_code"] as? NSNumber)?.intValue ?? 0
        let isDay = ((current["is_day"] as? NSNumber)?.intValue ?? 1) == 1
        let hour = Calendar.current.component(.hour, from: Date())
        let probs = ((json["hourly"] as? [String: Any])?["precipitation_probability"] as? [NSNumber]) ?? []
        let precip = hour < probs.count ? probs[hour].intValue : 0
        let mapped = mapWMOWeather(code: code, isDay: isDay)

        let next = NotchWidgetWeatherState(
            available: true,
            temperatureC: temp,
            condition: mapped.label,
            symbol: mapped.symbol,
            precipitationChance: precip,
            locationName: coords.city,
            isNight: !isDay
        )
        lock.lock()
        weather = next
        let cb = onWeatherUpdate
        lock.unlock()
        cb?(next)
    }

    private func mapWMOWeather(code: Int, isDay: Bool) -> (label: String, symbol: String) {
        switch code {
        case 0: return ("Clear", isDay ? "sun.max.fill" : "moon.stars.fill")
        case 1, 2: return ("Partly Cloudy", isDay ? "cloud.sun.fill" : "cloud.moon.fill")
        case 3: return ("Cloudy", "cloud.fill")
        case 45, 48: return ("Foggy", "cloud.fog.fill")
        case 51, 53, 55: return ("Drizzle", "cloud.drizzle.fill")
        case 61, 63, 65, 80, 81, 82: return ("Rain", isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill")
        case 71, 73, 75, 85, 86: return ("Snow", "cloud.snow.fill")
        case 95, 96, 99: return ("Thunderstorm", "cloud.bolt.rain.fill")
        default: return ("Clear", isDay ? "sun.max.fill" : "moon.fill")
        }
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
