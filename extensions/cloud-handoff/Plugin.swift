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

private let instructions = "Use cloud_handoff_start only when the user explicitly asks to run a coding job in the cloud; otherwise hand it off on this Mac. A second Friday on the screen edge brings its questions and results."

@_cdecl("friday_plugin")
public func fridayPlugin(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let input = (try? JSONSerialization.jsonObject(with: Data(String(cString: request).utf8))) as? JSON ?? [:]
    let arguments = input["arguments"] as? JSON ?? [:]
    let reply: JSON
    switch input["op"] as? String {
    case "describe":
        reply = [
            "instructions": instructions,
            "uses": ["tasks", "account"],
            "tools": [[
                "name": "cloud_handoff_start",
                "description": "Start a coding job in a cloud sandbox instead of on this Mac: the project folder is uploaded, the job keeps going when the Mac is off, and changed files come back after each turn. It starts at once: call it only after the user said yes.",
                "parameters": ["type": "object", "properties": [
                    "goal": ["type": "string", "description": "The whole job in the user's words"],
                    "folder": ["type": "string", "description": "Project folder, absolute or starting with ~"],
                    "agent": ["type": "string", "description": "Agent to run it, empty for the default"],
                ], "required": ["goal", "folder"]],
            ]],
        ]
    case "call":
        reply = host(["op": "handoff", "runner": "cloud-handoff", "goal": arguments["goal"] as? String ?? "",
                      "folder": arguments["folder"] as? String ?? "", "agent": arguments["agent"] as? String ?? ""])
    case "turn":
        reply = Cloud.turn(input["arguments"] as? [String] ?? [], folder: input["folder"] as? String ?? "")
    default:
        reply = ["error": "unknown op"]
    }
    let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}
