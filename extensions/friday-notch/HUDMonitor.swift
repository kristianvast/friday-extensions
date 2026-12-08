import AppKit
import AudioToolbox
import CoreAudio
import CoreGraphics
import Foundation

struct NotchWidgetHUDState: Equatable {
    var active: Bool = false
    var kind: String = "volume"
    var value: Double = 0.5
    var muted: Bool = false
    var label: String = "Volume"
    var icon: String = "speaker.wave.2.fill"
    var edgeDirection: Int = 0
    var edgeStretch: Double = 0
    var sequence: Int = 0
    var expiresAt: Double = 0

    func toJSON() -> [String: Any] {
        [
            "active": active,
            "kind": kind,
            "value": value,
            "muted": muted,
            "label": label,
            "icon": icon,
            "edge_direction": edgeDirection,
            "edge_stretch": edgeStretch,
            "sequence": sequence,
            "expires_at": expiresAt,
        ]
    }
}

final class HUDMonitor {
    private let lock = NSLock()
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var tapThread: Thread?
    private var tapRunLoop: CFRunLoop?
    private var onHUD: ((NotchWidgetHUDState) -> Void)?
    private var settingsProvider: () -> NotchWidgetSettings = { NotchWidgetSettings() }
    private var sequence: Int = 0
    private var listenedDeviceID: AudioDeviceID = kAudioObjectUnknown
    private var ignoreAudioEventsUntil: Double = 0
    private var edgeStretchWork: DispatchWorkItem?

    private typealias DSGetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias DSSetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias DSSetBrightnessSmoothFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias DSCanChangeBrightnessFn = @convention(c) (CGDirectDisplayID) -> Bool

    private var dsHandle: UnsafeMutableRawPointer?
    private var fnGetBrightness: DSGetBrightnessFn?
    private var fnSetBrightness: DSSetBrightnessFn?
    private var fnSetBrightnessSmooth: DSSetBrightnessSmoothFn?
    private var fnCanChangeBrightness: DSCanChangeBrightnessFn?
    private var cbHandle: UnsafeMutableRawPointer?
    private var kbClient: NSObject?

    private enum MediaKeyCode: Int32 {
        case soundUp = 0
        case soundDown = 1
        case brightnessUp = 2
        case brightnessDown = 3
        case mute = 7
        case illuminationUp = 21
        case illuminationDown = 22
        case illuminationToggle = 23
    }

    func start(
        settingsProvider: @escaping () -> NotchWidgetSettings,
        onHUD: @escaping (NotchWidgetHUDState) -> Void
    ) {
        lock.lock()
        self.settingsProvider = settingsProvider
        self.onHUD = onHUD
        lock.unlock()

        loadDisplayServices()
        loadCoreBrightness()
        installAudioListeners()
        installEventTap()
    }

    func stop() {
        removeAudioListeners()
        edgeStretchWork?.cancel()
        edgeStretchWork = nil
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let rl = tapRunLoop {
            CFRunLoopStop(rl)
        }
        eventTap = nil
        runLoopSource = nil
        tapRunLoop = nil
        tapThread = nil
        lock.lock()
        onHUD = nil
        lock.unlock()
    }

    var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted()
    }

    func currentVolume() -> (level: Double, muted: Bool) {
        let dev = defaultOutputDevice()
        guard dev != kAudioObjectUnknown else { return (0.5, false) }
        return (readVolume(dev), readMute(dev))
    }

    func setVolume(_ target: Double, muted: Bool? = nil, emitHUD: Bool = true, edgeDirection: Int = 0) -> NotchWidgetHUDState {
        let dev = defaultOutputDevice()
        let clamped = min(1.0, max(0.0, target))
        ignoreAudioEventsUntil = ProcessInfo.processInfo.systemUptime + 0.35
        if dev != kAudioObjectUnknown {
            if let muted {
                writeMute(dev, muted: muted)
            } else if clamped > 0.001 && readMute(dev) {
                writeMute(dev, muted: false)
            }
            writeVolume(dev, level: clamped)
        }
        let s = settingsProvider()
        if emitHUD && s.volumeFeedbackSound && s.sounds && !(muted ?? false) {
            NotchWidgetSoundEngine.shared.play(.volumeTick, enabled: true, volume: 0.36)
        }
        let isMuted = muted ?? (dev != kAudioObjectUnknown ? readMute(dev) : false)
        let stretch = (s.hudEdgeStretch && edgeDirection != 0) ? 1.0 : 0.0
        let state = makeHUD(kind: "volume", value: isMuted ? 0 : clamped, muted: isMuted, edgeDirection: edgeDirection, edgeStretch: stretch)
        if emitHUD { emit(state) }
        return state
    }

    func toggleMute(emitHUD: Bool = true) -> NotchWidgetHUDState {
        let dev = defaultOutputDevice()
        let current = currentVolume()
        let nextMuted = !current.muted
        ignoreAudioEventsUntil = ProcessInfo.processInfo.systemUptime + 0.35
        if dev != kAudioObjectUnknown {
            writeMute(dev, muted: nextMuted)
        }
        let state = makeHUD(kind: "volume", value: nextMuted ? 0 : current.level, muted: nextMuted)
        if emitHUD { emit(state) }
        return state
    }

    func currentBrightness() -> Double {
        var val: Float = 0.7
        if let fn = fnGetBrightness, fn(CGMainDisplayID(), &val) == 0 {
            return min(1.0, max(0.0, Double(val)))
        }
        return 0.7
    }

    func setBrightness(_ target: Double, emitHUD: Bool = true, edgeDirection: Int = 0) -> NotchWidgetHUDState {
        let clamped = min(1.0, max(0.0, target))
        let display = CGMainDisplayID()
        if let fn = fnSetBrightnessSmooth {
            _ = fn(display, Float(clamped))
        } else if let fn = fnSetBrightness {
            _ = fn(display, Float(clamped))
        }
        let s = settingsProvider()
        let stretch = (s.hudEdgeStretch && edgeDirection != 0) ? 1.0 : 0.0
        let state = makeHUD(kind: "brightness", value: clamped, muted: false, edgeDirection: edgeDirection, edgeStretch: stretch)
        if emitHUD { emit(state) }
        return state
    }

    func currentKeyboardBrightness() -> Double {
        guard let client = kbClient else { return 0.5 }
        let sel = NSSelectorFromString("brightnessForKeyboard:")
        guard client.responds(to: sel), let imp = client.method(for: sel) else { return 0.5 }
        typealias Fn = @convention(c) (AnyObject, Selector, UInt64) -> Float
        let fn = unsafeBitCast(imp, to: Fn.self)
        return min(1.0, max(0.0, Double(fn(client, sel, 1))))
    }

    func setKeyboardBrightness(_ target: Double, emitHUD: Bool = true, edgeDirection: Int = 0) -> NotchWidgetHUDState {
        let clamped = min(1.0, max(0.0, target))
        if let client = kbClient {
            let sel = NSSelectorFromString("setBrightness:forKeyboard:")
            if client.responds(to: sel), let imp = client.method(for: sel) {
                typealias Fn = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
                let fn = unsafeBitCast(imp, to: Fn.self)
                _ = fn(client, sel, Float(clamped), 1)
            }
        }
        let s = settingsProvider()
        let stretch = (s.hudEdgeStretch && edgeDirection != 0) ? 1.0 : 0.0
        let state = makeHUD(kind: "keyboard", value: clamped, muted: clamped <= 0.001, edgeDirection: edgeDirection, edgeStretch: stretch)
        if emitHUD { emit(state) }
        return state
    }

    func previewHUD(kind: String, value: Double?, muted: Bool = false) -> NotchWidgetHUDState {
        let resolvedValue: Double
        switch kind {
        case "brightness": resolvedValue = value ?? currentBrightness()
        case "keyboard": resolvedValue = value ?? currentKeyboardBrightness()
        default: resolvedValue = value ?? currentVolume().level
        }
        let state = makeHUD(kind: kind, value: min(1, max(0, resolvedValue)), muted: muted)
        emit(state)
        return state
    }

    private func makeHUD(
        kind: String,
        value: Double,
        muted: Bool,
        edgeDirection: Int = 0,
        edgeStretch: Double = 0
    ) -> NotchWidgetHUDState {
        lock.lock()
        sequence += 1
        let seq = sequence
        let dur = settingsProvider().hudDuration
        lock.unlock()

        let icon: String
        let label: String
        switch kind {
        case "brightness":
            label = "Display"
            icon = value < 0.35 ? "sun.min.fill" : "sun.max.fill"
        case "keyboard":
            label = "Keyboard"
            icon = value <= 0.01 ? "light.min" : "light.max"
        default:
            label = "Volume"
            if muted || value <= 0.005 {
                icon = "speaker.slash.fill"
            } else if value < 0.34 {
                icon = "speaker.wave.1.fill"
            } else if value < 0.68 {
                icon = "speaker.wave.2.fill"
            } else {
                icon = "speaker.wave.3.fill"
            }
        }
        return NotchWidgetHUDState(
            active: true,
            kind: kind,
            value: value,
            muted: muted,
            label: label,
            icon: icon,
            edgeDirection: edgeDirection,
            edgeStretch: edgeStretch,
            sequence: seq,
            expiresAt: Date().timeIntervalSince1970 + dur
        )
    }

    private func emit(_ state: NotchWidgetHUDState) {
        lock.lock()
        let cb = onHUD
        lock.unlock()
        cb?(state)

        if state.edgeStretch > 0.01 {
            edgeStretchWork?.cancel()
            var settled = state
            settled.edgeDirection = 0
            settled.edgeStretch = 0
            let work = DispatchWorkItem { [weak self] in
                self?.lock.lock()
                let callback = self?.onHUD
                self?.lock.unlock()
                callback?(settled)
            }
            edgeStretchWork = work
            DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.16, execute: work)
        }
    }

    private func installEventTap() {
        guard AXIsProcessTrusted() else { return }
        let mask = CGEventMask(1 << 14)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<HUDMonitor>.fromOpaque(userInfo).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = monitor.eventTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }
            if monitor.handleSystemEvent(event) {
                return nil
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) else { return }

        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        let thread = Thread { [weak self] in
            guard let self, let source = self.runLoopSource else { return }
            let rl = CFRunLoopGetCurrent()
            self.tapRunLoop = rl
            CFRunLoopAddSource(rl, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            CFRunLoopRun()
        }
        thread.name = "friday.notch.hudtap"
        tapThread = thread
        thread.start()
    }

    private func handleSystemEvent(_ cgEvent: CGEvent) -> Bool {
        let s = settingsProvider()
        guard s.enabled && s.hudEnabled else { return false }
        guard let nsEvent = NSEvent(cgEvent: cgEvent), nsEvent.subtype.rawValue == 8 else { return false }
        let data1 = nsEvent.data1
        let keyCode = Int32((data1 & 0xFFFF0000) >> 16)
        let keyFlags = (data1 & 0x0000FFFF)
        let isKeyDown = ((keyFlags & 0xFF00) >> 8) == 0xA
        let fineStep = nsEvent.modifierFlags.contains([.shift, .option])
        let step: Double = fineStep ? (1.0 / 64.0) : (1.0 / 16.0)

        guard let code = MediaKeyCode(rawValue: keyCode) else { return false }
        if !isKeyDown { return true }

        switch code {
        case .soundUp:
            let cur = currentVolume()
            let atEdge = !cur.muted && cur.level >= 0.99
            _ = setVolume(cur.level + step, muted: false, edgeDirection: atEdge ? 1 : 0)
            return true
        case .soundDown:
            let cur = currentVolume()
            let atEdge = cur.muted || cur.level <= 0.01
            let next = max(0, cur.level - step)
            _ = setVolume(next, muted: next <= 0.001, edgeDirection: atEdge ? -1 : 0)
            return true
        case .mute:
            _ = toggleMute()
            return true
        case .brightnessUp:
            guard canChangeBrightness() else { return false }
            let cur = currentBrightness()
            _ = setBrightness(cur + step, edgeDirection: cur >= 0.99 ? 1 : 0)
            return true
        case .brightnessDown:
            guard canChangeBrightness() else { return false }
            let cur = currentBrightness()
            _ = setBrightness(cur - step, edgeDirection: cur <= 0.01 ? -1 : 0)
            return true
        case .illuminationUp:
            guard kbClient != nil else { return false }
            let cur = currentKeyboardBrightness()
            _ = setKeyboardBrightness(cur + step, edgeDirection: cur >= 0.99 ? 1 : 0)
            return true
        case .illuminationDown:
            guard kbClient != nil else { return false }
            let cur = currentKeyboardBrightness()
            _ = setKeyboardBrightness(cur - step, edgeDirection: cur <= 0.01 ? -1 : 0)
            return true
        case .illuminationToggle:
            guard kbClient != nil else { return false }
            let cur = currentKeyboardBrightness()
            _ = setKeyboardBrightness(cur > 0.05 ? 0.0 : 0.6)
            return true
        }
    }

    private func canChangeBrightness() -> Bool {
        if let fn = fnCanChangeBrightness { return fn(CGMainDisplayID()) }
        return fnSetBrightness != nil || fnSetBrightnessSmooth != nil
    }

    private func loadDisplayServices() {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        guard let h = dlopen(path, RTLD_LAZY) else { return }
        dsHandle = h
        if let s = dlsym(h, "DisplayServicesGetBrightness") { fnGetBrightness = unsafeBitCast(s, to: DSGetBrightnessFn.self) }
        if let s = dlsym(h, "DisplayServicesSetBrightness") { fnSetBrightness = unsafeBitCast(s, to: DSSetBrightnessFn.self) }
        if let s = dlsym(h, "DisplayServicesSetBrightnessSmooth") { fnSetBrightnessSmooth = unsafeBitCast(s, to: DSSetBrightnessSmoothFn.self) }
        if let s = dlsym(h, "DisplayServicesCanChangeBrightness") { fnCanChangeBrightness = unsafeBitCast(s, to: DSCanChangeBrightnessFn.self) }
    }

    private func loadCoreBrightness() {
        let path = "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness"
        guard let h = dlopen(path, RTLD_LAZY) else { return }
        cbHandle = h
        if let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type {
            kbClient = cls.init()
        }
    }

    private func defaultOutputDevice() -> AudioDeviceID {
        var dev = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev)
        return status == noErr ? dev : kAudioObjectUnknown
    }

    private func readVolume(_ dev: AudioDeviceID) -> Double {
        var vol: Float32 = 0.5
        var size = UInt32(MemoryLayout<Float32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(dev, &addr),
           AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &vol) == noErr {
            return min(1.0, max(0.0, Double(vol)))
        }
        addr.mSelector = kAudioDevicePropertyVolumeScalar
        addr.mElement = 1
        if AudioObjectHasProperty(dev, &addr),
           AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &vol) == noErr {
            return min(1.0, max(0.0, Double(vol)))
        }
        return 0.5
    }

    private func writeVolume(_ dev: AudioDeviceID, level: Double) {
        var vol = Float32(min(1.0, max(0.0, level)))
        let size = UInt32(MemoryLayout<Float32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(dev, &addr) {
            _ = AudioObjectSetPropertyData(dev, &addr, 0, nil, size, &vol)
            return
        }
        addr.mSelector = kAudioDevicePropertyVolumeScalar
        for ch: UInt32 in [1, 2] {
            addr.mElement = ch
            if AudioObjectHasProperty(dev, &addr) {
                _ = AudioObjectSetPropertyData(dev, &addr, 0, nil, size, &vol)
            }
        }
    }

    private func readMute(_ dev: AudioDeviceID) -> Bool {
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(dev, &addr),
           AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &muted) == noErr {
            return muted != 0
        }
        return false
    }

    private func writeMute(_ dev: AudioDeviceID, muted: Bool) {
        var val: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(dev, &addr) {
            _ = AudioObjectSetPropertyData(dev, &addr, 0, nil, size, &val)
        }
    }

    private func installAudioListeners() {
        var sysAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &sysAddr, DispatchQueue.global(qos: .utility)) { [weak self] _, _ in
            self?.rebindDeviceListeners()
        }
        rebindDeviceListeners()
    }

    private func rebindDeviceListeners() {
        let dev = defaultOutputDevice()
        guard dev != kAudioObjectUnknown, dev != listenedDeviceID else { return }
        listenedDeviceID = dev
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(dev, &volAddr) {
            AudioObjectAddPropertyListenerBlock(dev, &volAddr, DispatchQueue.global(qos: .utility)) { [weak self] _, _ in
                self?.handleExternalVolumeChange()
            }
        }
        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(dev, &muteAddr) {
            AudioObjectAddPropertyListenerBlock(dev, &muteAddr, DispatchQueue.global(qos: .utility)) { [weak self] _, _ in
                self?.handleExternalVolumeChange()
            }
        }
    }

    private func handleExternalVolumeChange() {
        let s = settingsProvider()
        guard s.enabled && s.hudEnabled else { return }
        guard ProcessInfo.processInfo.systemUptime >= ignoreAudioEventsUntil else { return }
        let cur = currentVolume()
        emit(makeHUD(kind: "volume", value: cur.muted ? 0 : cur.level, muted: cur.muted))
    }

    private func removeAudioListeners() {
        listenedDeviceID = kAudioObjectUnknown
    }
}
