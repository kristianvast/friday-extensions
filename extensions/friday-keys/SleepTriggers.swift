import CoreAudio
import CoreGraphics
import Foundation

struct SleepState {
    var fridayVoiceActive: Bool = false
    var micActive: Bool = false
    var screenSharingActive: Bool = false
    var focusActive: Bool = false
    var mediaActive: Bool = false

    func reason(for settings: KeysSettings) -> String? {
        if settings.sleepOnVoice && fridayVoiceActive { return "Friday voice active" }
        if settings.sleepOnMic && micActive { return "Microphone in use" }
        if settings.sleepOnScreenShare && screenSharingActive { return "Screen sharing active" }
        if settings.sleepOnFocus && focusActive { return "Focus mode active" }
        if settings.sleepOnMedia && mediaActive { return "Media playing" }
        return nil
    }

    func toJSON(for settings: KeysSettings) -> [String: Any] {
        let activeReason = reason(for: settings)
        return [
            "sleeping": activeReason != nil,
            "reason": activeReason ?? "",
            "friday_voice_active": fridayVoiceActive,
            "mic_active": micActive,
            "screen_sharing_active": screenSharingActive,
            "focus_active": focusActive,
            "media_active": mediaActive
        ]
    }
}

final class SleepTriggerMonitor {
    private let lock = NSLock()
    private var state = SleepState()
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "friday.keys.sleep", qos: .utility)

    func start(settingsProvider: @escaping () -> KeysSettings) {
        lock.lock()
        defer { lock.unlock() }
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.5, repeating: 1.5, leeway: .milliseconds(250))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let settings = settingsProvider()
            guard settings.enabled else { return }
            let mic = settings.sleepOnMic ? Self.detectOtherMicUsers() : false
            let share = settings.sleepOnScreenShare ? Self.detectScreenSharing() : false
            let focus = settings.sleepOnFocus ? Self.detectFocusMode() : false
            let media = settings.sleepOnMedia ? Self.detectOtherMediaOutput() : false
            self.lock.lock()
            self.state.micActive = mic
            self.state.screenSharingActive = share
            self.state.focusActive = focus
            self.state.mediaActive = media
            self.lock.unlock()
        }
        timer = t
        t.resume()
    }

    func stop() {
        lock.lock()
        let active = timer
        timer = nil
        lock.unlock()
        active?.cancel()
    }

    func setFridayVoiceActive(_ active: Bool) {
        lock.lock()
        state.fridayVoiceActive = active
        lock.unlock()
    }

    func applySignal(_ payload: [String: Any]) {
        lock.lock()
        if let v = payload["friday_voice_active"] as? Bool { state.fridayVoiceActive = v }
        if let v = payload["mic_active"] as? Bool { state.micActive = v }
        if let v = payload["screen_sharing_active"] as? Bool { state.screenSharingActive = v }
        if let v = payload["focus_active"] as? Bool { state.focusActive = v }
        if let v = payload["media_active"] as? Bool { state.mediaActive = v }
        lock.unlock()
    }

    func snapshot() -> SleepState {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    func isSleeping(for settings: KeysSettings) -> Bool {
        snapshot().reason(for: settings) != nil
    }

    private static let systemListeners: Set<String> = ["com.apple.CoreSpeech", "com.apple.assistantd"]

    private static func detectOtherMicUsers() -> Bool {
        if #available(macOS 14.2, *) {
            return otherAudioProcessRunning(selector: kAudioProcessPropertyIsRunningInput)
        }
        return false
    }

    private static func detectOtherMediaOutput() -> Bool {
        if #available(macOS 14.2, *) {
            return otherAudioProcessRunning(selector: kAudioProcessPropertyIsRunningOutput)
        }
        return false
    }

    @available(macOS 14.2, *)
    private static func otherAudioProcessRunning(selector: AudioObjectPropertySelector) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else { return false }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var objects = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &objects) == noErr else {
            return false
        }
        let myPID = getpid()
        for obj in objects {
            var runAddr = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var running: UInt32 = 0
            var runSize = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(obj, &runAddr, 0, nil, &runSize, &running) == noErr, running != 0 else {
                continue
            }
            var pidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            if AudioObjectGetPropertyData(obj, &pidAddr, 0, nil, &pidSize, &pid) == noErr, pid == myPID {
                continue
            }
            var bundleAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyBundleID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var bundleID: Unmanaged<CFString>?
            var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            if AudioObjectGetPropertyData(obj, &bundleAddr, 0, nil, &bundleSize, &bundleID) == noErr,
               let id = bundleID?.takeRetainedValue() as String?,
               systemListeners.contains(id) {
                continue
            }
            return true
        }
        return false
    }

    private static func detectScreenSharing() -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        for win in list {
            let owner = (win[kCGWindowOwnerName as String] as? String ?? "").lowercased()
            let title = (win[kCGWindowName as String] as? String ?? "").lowercased()
            if owner.contains("screensharing") || title.contains("is sharing your screen") || title.contains("screen sharing") {
                return true
            }
        }
        return false
    }

    private static func detectFocusMode() -> Bool {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/DoNotDisturb/DB/Assertions.json")
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]] else {
            return false
        }
        for entry in entries {
            if let records = entry["storeAssertionRecords"] as? [[String: Any]], !records.isEmpty {
                return true
            }
        }
        return false
    }
}
