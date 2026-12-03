import Foundation

private let lock = NSLock()
private var endsAt: Date?

@_cdecl("friday_plugin")
public func fridayPlugin(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let input = (try? JSONSerialization.jsonObject(with: Data(String(cString: request).utf8))) as? [String: Any] ?? [:]
    let reply = handle(input)
    let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}

private func handle(_ input: [String: Any]) -> [String: Any] {
    lock.lock()
    defer { lock.unlock() }
    switch input["op"] as? String {
    case "describe":
        return [
            "instructions": "When the user wants to focus or start a pomodoro, call focus_timer_start with the minutes (25 if they say none). focus_timer_status says how long is left; focus_timer_stop ends it.",
            "tick": 60,
            "tools": [
                ["name": "focus_timer_start", "description": "Start a focus session.",
                 "parameters": ["type": "object", "properties": ["minutes": ["type": "integer", "description": "Length in minutes"]], "required": ["minutes"]]],
                ["name": "focus_timer_status", "description": "How long is left in the focus session."],
                ["name": "focus_timer_stop", "description": "End the focus session early."],
            ],
        ]
    case "call":
        let arguments = input["arguments"] as? [String: Any] ?? [:]
        switch input["tool"] as? String {
        case "focus_timer_start":
            let minutes = max(1, (arguments["minutes"] as? NSNumber)?.intValue ?? 25)
            endsAt = Date().addingTimeInterval(Double(minutes) * 60)
            return ["note": "Focus session started for \(minutes) minutes."]
        case "focus_timer_status":
            guard let endsAt else { return ["note": "No focus session is running."] }
            return ["minutes_left": max(0, Int(endsAt.timeIntervalSinceNow / 60 + 0.5))]
        case "focus_timer_stop":
            endsAt = nil
            return ["note": "Focus session stopped."]
        default:
            return ["error": "Unknown tool"]
        }
    case "tick":
        guard let ends = endsAt, ends <= Date() else { return [:] }
        endsAt = nil
        return ["note": "Focus time is up. Take a short break."]
    default:
        return ["error": "Unknown op"]
    }
}
