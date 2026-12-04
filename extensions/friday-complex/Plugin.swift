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

private let instructions = "Jobs you handed off to Friday Complex: when the user asks how one is going, what it turned in or what it asks, call friday_complex_tasks (with an id to read its latest messages) and tell them in plain words. Send their follow-up with friday_complex_reply. Answer its question with friday_complex_answer only with what the user says, never on your own; read the question and its options to them first."

@_cdecl("friday_plugin")
public func fridayPlugin(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let input = (try? JSONSerialization.jsonObject(with: Data(String(cString: request).utf8))) as? JSON ?? [:]
    let arguments = input["arguments"] as? JSON ?? [:]
    let id = arguments["id"] as? String ?? ""
    let reply: JSON
    switch input["op"] as? String {
    case "describe":
        reply = [
            "instructions": instructions,
            "uses": ["tasks"],
            "tools": [
                [
                    "name": "friday_complex_tasks",
                    "description": "The jobs handed off to Friday Complex: title, project, stage (working, question, result, problem), what was last asked, the summary of what it turned in, and open questions with their options. Give an id to also read that job's latest messages.",
                    "voice": true,
                    "parameters": ["type": "object", "properties": [
                        "id": ["type": "string", "description": "A job id from the list, to read its latest messages"],
                    ]],
                ],
                [
                    "name": "friday_complex_reply",
                    "description": "Send the user's follow-up to a handed-off job: it steers a job that is working, or starts the next turn after a result or a problem.",
                    "voice": true,
                    "parameters": ["type": "object", "properties": [
                        "id": ["type": "string", "description": "Job id from friday_complex_tasks"],
                        "text": ["type": "string", "description": "The follow-up in the user's words"],
                    ], "required": ["id", "text"]],
                ],
                [
                    "name": "friday_complex_answer",
                    "description": "Answer a handed-off job's open question with what the user said: picked option labels, or their own words.",
                    "voice": true,
                    "parameters": ["type": "object", "properties": [
                        "id": ["type": "string", "description": "Job id from friday_complex_tasks"],
                        "answers": ["type": "array", "items": ["type": "object", "properties": [
                            "question_id": ["type": "string", "description": "Question id; leave empty when there is one question"],
                            "selected": ["type": "array", "items": ["type": "string"], "description": "Option labels the user picked"],
                            "text": ["type": "string", "description": "The user's own words, when no option fits"],
                        ]]],
                    ], "required": ["id", "answers"]],
                ],
            ],
        ]
    case "call":
        switch input["tool"] as? String {
        case "friday_complex_tasks":
            reply = id.isEmpty ? host(["op": "tasks"]) : host(["op": "read", "id": id, "limit": 8])
        case "friday_complex_reply":
            reply = host(["op": "reply", "id": id, "text": arguments["text"] as? String ?? ""])
        case "friday_complex_answer":
            reply = host(["op": "answer", "id": id, "answers": arguments["answers"] as? [JSON] ?? []])
        default:
            reply = ["error": "unknown tool"]
        }
    default:
        reply = ["error": "unknown op"]
    }
    let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}
