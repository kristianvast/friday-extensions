import Foundation

typealias JSON = [String: Any]
public typealias Host = @convention(c) (UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

nonisolated(unsafe) private var hostCallback: Host?

@_cdecl("friday_plugin_host")
public func fridayPluginHost(_ callback: @escaping Host) {
    hostCallback = callback
}

func host(_ request: JSON) -> JSON {
    guard let hostCallback, let data = try? JSONSerialization.data(withJSONObject: request),
          let reply = String(decoding: data, as: UTF8.self).withCString({ hostCallback($0) }) else { return ["error": "Friday is not connected."] }
    defer { free(reply) }
    return (try? JSONSerialization.jsonObject(with: Data(String(cString: reply).utf8))) as? JSON ?? [:]
}

private let instructions = "Anything that acts on the screen, from one click to a job with several steps, opening an app or a page included: call computer_use_drive with the goal in the user's words and every detail they gave, and nothing they did not ask for. By voice it starts at once: say a brief 2 to 4 word intro and stop; its progress shows on screen and you speak the result when it arrives, without calling other tools. In text chat use it for a job with several steps on screen; a card asks the user first."

@_cdecl("friday_plugin")
public func fridayPlugin(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let input = (try? JSONSerialization.jsonObject(with: Data(String(cString: request).utf8))) as? JSON ?? [:]
    let reply: JSON
    switch input["op"] as? String {
    case "describe":
        reply = [
            "instructions": instructions,
            "uses": ["screen", "input", "model", "voice"],
            "tools": [[
                "name": "computer_use_drive",
                "description": "Hand an action on the screen to the driver: clicking, typing, shortcuts, scrolling, opening apps or pages, or a job with several steps. It holds the mouse and keyboard while it works and reports back.",
                "narrates": true,
                "parameters": ["type": "object", "properties": ["goal": ["type": "string", "description": "What to do, in the user's words, with every detail they gave"]], "required": ["goal"]],
            ]],
        ]
    case "call":
        let goal = ((input["arguments"] as? JSON)?["goal"] as? String) ?? ""
        reply = Drive.shared.run(goal, spoken: input["spoken"] as? Bool ?? false)
    case "stop":
        Drive.shared.stop((input["reason"] as? String) ?? "Friday stopped it")
        reply = [:]
    default:
        reply = ["error": "unknown op"]
    }
    let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}
