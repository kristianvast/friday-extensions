import CoreGraphics
import Foundation

final class InputHold {
    var escape: () -> Void = {}
    var moved: () -> Void = {}
    private var port: CFMachPort?
    private var source: CFRunLoopSource?

    static func verdict(type: CGEventType, own: Bool, key: Int64, still: Bool) -> (pass: Bool, escape: Bool, moved: Bool) {
        if own { return (true, false, false) }
        let pointer = type == .mouseMoved || type == .leftMouseDragged || type == .rightMouseDragged
        return (false, type == .keyDown && key == 53, pointer && !still)
    }

    func start() -> Bool {
        guard port == nil else { return true }
        let kinds: [CGEventType] = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .mouseMoved,
                                    .leftMouseDragged, .rightMouseDragged, .keyDown, .keyUp, .scrollWheel]
        let mask = kinds.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let hold = Unmanaged<InputHold>.fromOpaque(info).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let port = hold.port { CGEvent.tapEnable(tap: port, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            let verdict = InputHold.verdict(type: type, own: event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid()),
                                            key: event.getIntegerValueField(.keyboardEventKeycode),
                                            still: event.getIntegerValueField(.mouseEventDeltaX) == 0 && event.getIntegerValueField(.mouseEventDeltaY) == 0)
            if verdict.escape { hold.escape() }
            if verdict.moved { hold.moved() }
            return verdict.pass ? Unmanaged.passUnretained(event) : nil
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
                                           callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.port = port
        self.source = source
        return true
    }

    func stop() {
        if let port { CGEvent.tapEnable(tap: port, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        port = nil
        source = nil
    }
}
