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

private let instructions = "When the user wants to text Friday from their phone or connect iMessage, call text_friday_connect and tell them exactly which code to text to which address, and that it works for 10 minutes. Texting STOP to Friday disconnects."
private let memoryTools = ["friday_core_memory", "friday_recall", "friday_remember", "friday_today", "friday_snapshots", "friday_chronicle"]

private func post(_ url: URL, token: String, body: JSON) -> (status: Int, json: JSON) {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.httpBody = try? JSONSerialization.data(withJSONObject: body)
    request.timeoutInterval = 30
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var result: (Data?, URLResponse?)
    URLSession.shared.dataTask(with: request) { data, response, _ in
        result = (data, response)
        done.signal()
    }.resume()
    done.wait()
    let json = (result.0.flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? JSON ?? [:]
    return ((result.1 as? HTTPURLResponse)?.statusCode ?? 0, json)
}

private func message(_ json: JSON, _ fallback: String) -> String {
    (json["error"] as? JSON)?["message"] as? String ?? json["error"] as? String ?? fallback
}

private func connect() -> JSON {
    let account = host(["op": "account"])
    guard let gateway = (account["gateway"] as? String).flatMap(URL.init(string:)), let token = account["token"] as? String else {
        return ["error": account["error"] as? String ?? "Sign in to Friday Cloud first."]
    }
    var context = ""
    if let name = gateway.host, name.hasPrefix("gateway."), var parts = URLComponents(url: gateway, resolvingAgainstBaseURL: false) {
        parts.host = "context." + name.dropFirst("gateway.".count)
        if let url = parts.url?.appendingPathComponent("v1/context/tokens") {
            let minted = post(url, token: token, body: ["name": "Text Friday", "tools": memoryTools, "write": true, "days": 365])
            context = minted.json["token"] as? String ?? ""
        }
    }
    let linked = post(gateway.appendingPathComponent("v1/imessage/link"), token: token, body: ["context": context])
    guard linked.status == 200, let code = linked.json["code"] as? String, let address = linked.json["address"] as? String else {
        return ["error": message(linked.json, "Texting Friday is not available right now (\(linked.status)).")]
    }
    return [
        "code": code,
        "address": address,
        "memory": !context.isEmpty,
        "note": "Text \(code) to \(address) from your phone within 10 minutes." + (context.isEmpty ? " Turn on Cloud context first if you want Friday to remember you there." : ""),
    ]
}

@_cdecl("friday_plugin")
public func fridayPlugin(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let input = (try? JSONSerialization.jsonObject(with: Data(String(cString: request).utf8))) as? JSON ?? [:]
    let reply: JSON
    switch input["op"] as? String {
    case "describe":
        reply = [
            "instructions": instructions,
            "uses": ["account"],
            "tools": [[
                "name": "text_friday_connect",
                "description": "Connect the user's phone to Friday over iMessage: returns a one-time code and the address to text it to. Their memory comes along when Cloud context is on.",
                "parameters": ["type": "object", "properties": [String: Any]()],
            ]],
        ]
    case "call":
        reply = connect()
    default:
        reply = ["error": "unknown op"]
    }
    let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}
