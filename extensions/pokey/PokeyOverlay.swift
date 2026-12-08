import AppKit
import CoreGraphics

private final class PokeyCanvasView: NSView {
    var screenFrame: CGRect = .zero
    var pointerTip: CGPoint = .zero
    var showPointer = false
    var style: PointerStyle = .hand
    var colorHex: String = "#F7C6A3"
    var pointerSize: CGFloat = 1.0
    var tilt: CGFloat = 0
    var swing: CGFloat = 0
    var scale: CGFloat = 1
    var presentationMode = false
    var flashes: [TapFlash] = []
    var now: Double = 0

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        for flash in flashes {
            let local = TapFlash(
                x: flash.x - screenFrame.origin.x,
                y: flash.y - screenFrame.origin.y,
                level: flash.level,
                startedAt: flash.startedAt,
                duration: flash.duration,
                seed: flash.seed
            )
            PokeyArt.drawFlash(in: ctx, flash: local, now: now, accentHex: colorHex)
        }
        if showPointer {
            let localTip = CGPoint(x: pointerTip.x - screenFrame.origin.x, y: pointerTip.y - screenFrame.origin.y)
            PokeyArt.drawPointer(
                in: ctx, style: style, colorHex: colorHex, at: localTip,
                size: pointerSize, tilt: tilt, swing: swing, scale: scale, presentationMode: presentationMode
            )
        }
    }
}

@MainActor
final class PokeyOverlay {
    private var panels: [(panel: NSPanel, view: PokeyCanvasView, screen: NSScreen)] = []
    private var timer: Timer?
    private var screenObserver: NSObjectProtocol?
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var fallbackMonitors: [Any] = []
    private var cursorHidden = false
    private var lastFrameAt: Double = ProcessInfo.processInfo.systemUptime

    var onClick: ((CGPoint) -> Void)?
    var onToggleHotkey: (() -> Void)?
    var onPresentationHotkey: (() -> Void)?
    var currentState: (() -> (enabled: Bool, presentationMode: Bool, config: PokeyConfig, physics: TapPhysics))?

    func start() {
        rebuildPanels()
        installInputHook()
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.rebuildPanels() }
            }
        }
        if timer == nil {
            lastFrameAt = ProcessInfo.processInfo.systemUptime
            let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tickFrame() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        syncVisibility()
    }

    func syncVisibility() {
        let enabled = currentState?().enabled ?? false
        if enabled {
            panels.forEach { $0.panel.orderFrontRegardless() }
            setCursorHidden(true)
        } else {
            panels.forEach { $0.panel.orderOut(nil) }
            setCursorHidden(false)
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        removeInputHook()
        setCursorHidden(false)
        panels.forEach { $0.panel.orderOut(nil); $0.panel.close() }
        panels.removeAll()
    }

    private func rebuildPanels() {
        panels.forEach { $0.panel.orderOut(nil); $0.panel.close() }
        panels = NSScreen.screens.map { screen in
            let panel = NSPanel(
                contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let view = PokeyCanvasView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.screenFrame = screen.frame
            panel.contentView = view
            panel.setFrame(screen.frame, display: true)
            return (panel, view, screen)
        }
        syncVisibility()
    }

    private func tickFrame() {
        guard let snapshot = currentState?(), snapshot.enabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let dt = now - lastFrameAt
        lastFrameAt = now
        let mouse = NSEvent.mouseLocation
        let activeScreen = panels.first(where: { $0.screen.frame.contains(mouse) })?.screen ?? NSScreen.main
        let width = Double(activeScreen?.frame.width ?? 1440)
        snapshot.physics.step(now: now, dt: dt, cursorX: Double(mouse.x), cursorY: Double(mouse.y), screenWidth: width, mood: snapshot.config.mood)

        for entry in panels {
            let v = entry.view
            v.screenFrame = entry.screen.frame
            v.pointerTip = mouse
            v.showPointer = entry.screen.frame.contains(mouse)
            v.style = snapshot.config.style
            v.colorHex = snapshot.config.colorHex
            v.pointerSize = CGFloat(snapshot.config.size)
            v.tilt = CGFloat(snapshot.physics.tiltAngle)
            v.swing = CGFloat(snapshot.physics.swing)
            v.scale = CGFloat(snapshot.physics.scale)
            v.presentationMode = snapshot.presentationMode
            v.flashes = snapshot.physics.flashes
            v.now = now
            v.needsDisplay = true
        }
    }

    private func installInputHook() {
        guard eventTap == nil, fallbackMonitors.isEmpty else { return }
        let mask: CGEventMask =
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue) |
            (1 << CGEventType.keyDown.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let overlay = Unmanaged<PokeyOverlay>.fromOpaque(userInfo).takeUnretainedValue()
            return MainActor.assumeIsolated { overlay.handleCGEvent(type: type, event: event) }
        }
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        if let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: callback, userInfo: userInfo)
            ?? CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask, callback: callback, userInfo: userInfo) {
            eventTap = tap
            runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            if let runLoopSource { CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
            CGEvent.tapEnable(tap: tap, enable: true)
            return
        }
        for monitor in [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { if self?.currentState?().enabled == true { self?.onClick?(NSEvent.mouseLocation) } }
            },
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                MainActor.assumeIsolated { if self?.currentState?().enabled == true { self?.onClick?(NSEvent.mouseLocation) } }
                return event
            },
        ].compactMap({ $0 }) {
            fallbackMonitors.append(monitor)
        }
    }

    private func handleCGEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard let snapshot = currentState?() else { return Unmanaged.passUnretained(event) }
        if type == .keyDown {
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            if let toggleSpec = HotkeySpec.parse(snapshot.config.toggleHotkey), toggleSpec.matches(keyCode: code, flags: event.flags) {
                onToggleHotkey?()
                return nil
            }
            if let presSpec = HotkeySpec.parse(snapshot.config.presentationHotkey), presSpec.matches(keyCode: code, flags: event.flags) {
                onPresentationHotkey?()
                return nil
            }
            return Unmanaged.passUnretained(event)
        }
        guard snapshot.enabled else { return Unmanaged.passUnretained(event) }
        if type == .leftMouseDown || type == .rightMouseDown {
            onClick?(NSEvent.mouseLocation)
            return snapshot.presentationMode ? nil : Unmanaged.passUnretained(event)
        }
        if (type == .leftMouseUp || type == .rightMouseUp) && snapshot.presentationMode {
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    private func removeInputHook() {
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            CFMachPortInvalidate(eventTap)
            self.eventTap = nil
        }
        fallbackMonitors.forEach { NSEvent.removeMonitor($0) }
        fallbackMonitors.removeAll()
    }

    private func setCursorHidden(_ hide: Bool) {
        guard cursorHidden != hide else { return }
        typealias MainConnFn = @convention(c) () -> UInt32
        typealias SetPropFn = @convention(c) (UInt32, CFString, CFTypeRef) -> Int32
        if let handle = dlopen(nil, RTLD_LAZY),
           let connSym = dlsym(handle, "CGSMainConnectionID"),
           let setSym = dlsym(handle, "CGSSetConnectionProperty") {
            let mainConn = unsafeBitCast(connSym, to: MainConnFn.self)
            let setProp = unsafeBitCast(setSym, to: SetPropFn.self)
            _ = setProp(mainConn(), "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        }
        if hide { CGDisplayHideCursor(CGMainDisplayID()) } else { CGDisplayShowCursor(CGMainDisplayID()) }
        cursorHidden = hide
    }
}
