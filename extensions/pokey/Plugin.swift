import Foundation

typealias JSON = [String: Any]

@_cdecl("friday_plugin")
public func fridayPlugin(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let input = (try? JSONSerialization.jsonObject(with: Data(String(cString: request).utf8))) as? JSON ?? [:]
    let reply: JSON

    switch input["op"] as? String {
    case "describe":
        reply = ["tools": []]
    case "load":
        reply = PokeyEngine.shared.load()
    case "settings":
        reply = PokeyEngine.shared.settingsReply()
    case "set":
        let key = input["key"] as? String ?? ""
        reply = PokeyEngine.shared.setSetting(key: key, value: input["value"])
    case "event":
        let name = input["name"] as? String ?? ""
        let payload = input["payload"] as? JSON ?? [:]
        switch name {
        case "pokey_status":
            reply = PokeyEngine.shared.status()
        case "pokey_toggle":
            reply = PokeyEngine.shared.toggle(
                enabled: payload["enabled"] as? Bool,
                presentationMode: payload["presentation_mode"] as? Bool
            )
        case "pokey_configure":
            reply = PokeyEngine.shared.configure(payload)
        case "pokey_poke":
            reply = PokeyEngine.shared.poke(payload)
        default:
            reply = [:]
        }
    case "unload", "stop":
        PokeyEngine.shared.unload()
        reply = [:]
    default:
        reply = [:]
    }

    let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}
