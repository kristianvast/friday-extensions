import AppKit
import CoreGraphics
import Foundation
import QuartzCore

final class KeysEventMonitor {
    struct Handlers {
        let onKey: (_ keyCode: Int64, _ isDown: Bool) -> Void
        let onMouse: (_ isDown: Bool) -> Void
        let onScroll: () -> Void
        let shouldHapticScroll: () -> Bool
    }

    private let lock = NSLock()
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var tap: CFMachPort?
    private var lastModifierFlags: CGEventFlags = []
    private var lastScrollTime: CFTimeInterval = 0
    private var handlers: Handlers?
    private(set) var isRunning = false

    static var hasInputMonitoringPermission: Bool {
        CGPreflightListenEventAccess()
    }

    static func openInputMonitoringSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            DispatchQueue.main.async {
                NSWorkspace.shared.open(url)
            }
        }
    }

    func start(handlers: Handlers) -> Bool {
        lock.lock()
        if isRunning {
            lock.unlock()
            return true
        }
        guard Self.hasInputMonitoringPermission else {
            lock.unlock()
            return false
        }
        self.handlers = handlers
        lock.unlock()

        let ready = DispatchSemaphore(value: 0)
        var started = false

        let worker = Thread { [weak self] in
            guard let self else { ready.signal(); return }
            let mask: CGEventMask =
                (1 << CGEventType.keyDown.rawValue)
                | (1 << CGEventType.keyUp.rawValue)
                | (1 << CGEventType.flagsChanged.rawValue)
                | (1 << CGEventType.leftMouseDown.rawValue)
                | (1 << CGEventType.leftMouseUp.rawValue)
                | (1 << CGEventType.rightMouseDown.rawValue)
                | (1 << CGEventType.rightMouseUp.rawValue)
                | (1 << CGEventType.scrollWheel.rawValue)

            let userInfo = Unmanaged.passUnretained(self).toOpaque()
            guard let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .listenOnly,
                eventsOfInterest: mask,
                callback: { _, type, event, refcon in
                    guard let refcon else { return Unmanaged.passUnretained(event) }
                    let monitor = Unmanaged<KeysEventMonitor>.fromOpaque(refcon).takeUnretainedValue()
                    monitor.handle(type: type, event: event)
                    return Unmanaged.passUnretained(event)
                },
                userInfo: userInfo
            ) else {
                ready.signal()
                return
            }

            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
            let loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(loop, source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)

            self.lock.lock()
            self.tap = port
            self.runLoop = loop
            self.isRunning = true
            self.lock.unlock()

            started = true
            ready.signal()
            CFRunLoopRun()

            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
            self.lock.lock()
            self.tap = nil
            self.runLoop = nil
            self.isRunning = false
            self.lock.unlock()
        }
        worker.name = "friday.keys.event-tap"
        worker.qualityOfService = .userInteractive
        lock.lock()
        thread = worker
        lock.unlock()
        worker.start()
        _ = ready.wait(timeout: .now() + 1.0)
        return started
    }

    func stop() {
        lock.lock()
        let loop = runLoop
        let port = tap
        thread = nil
        lock.unlock()
        if let port { CGEvent.tapEnable(tap: port, enable: false) }
        if let loop { CFRunLoopStop(loop) }
    }

    private func handle(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            let port = tap
            lock.unlock()
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return
        }
        guard let handlers else { return }

        switch type {
        case .keyDown:
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return }
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            handlers.onKey(code, true)
        case .keyUp:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            handlers.onKey(code, false)
        case .flagsChanged:
            let flags = event.flags
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let delta = flags.rawValue ^ lastModifierFlags.rawValue
            let isDown = (flags.rawValue & delta) != 0
            lastModifierFlags = flags
            if delta != 0 {
                handlers.onKey(code, isDown)
            }
        case .leftMouseDown, .rightMouseDown:
            handlers.onMouse(true)
        case .leftMouseUp, .rightMouseUp:
            handlers.onMouse(false)
        case .scrollWheel:
            let dy = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
            let dx = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)
            if abs(dy) < 0.5 && abs(dx) < 0.5 { return }
            let now = CACurrentMediaTime()
            if now - lastScrollTime < 0.022 { return }
            lastScrollTime = now
            handlers.onScroll()
            if handlers.shouldHapticScroll() {
                DispatchQueue.main.async {
                    NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                }
            }
        default:
            break
        }
    }
}
