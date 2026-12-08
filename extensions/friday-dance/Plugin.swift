import AppKit
import Foundation

typealias JSON = [String: Any]

private let instructions = "When the user wants to dance, play Just Dance, import a dance video or YouTube choreography, check their dance songs, or hear their latest dance score, call the friday_dance_* tools. Use friday_dance_play to launch Friday Dance.app with a song (defaulting to Friday Dopamine Re-Edit if none is named) and optional player count (1 to 4). Use friday_dance_import for a YouTube URL or local video path."

private func appSupportDir() -> URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    return base.appendingPathComponent("Friday Dance", isDirectory: true)
}

private func appBundleURL() -> URL {
    URL(fileURLWithPath: "/Applications/Friday Dance.app")
}

private func openDanceURL(_ urlString: String) -> JSON {
    guard FileManager.default.fileExists(atPath: appBundleURL().path) else {
        return ["error": "Friday Dance.app is not installed in /Applications yet."]
    }
    guard let url = URL(string: urlString) else {
        return ["error": "Invalid friday-dance command URL."]
    }
    let ok = NSWorkspace.shared.open(url)
    return ok ? ["ok": true, "launched": urlString] : ["error": "Could not open Friday Dance.app."]
}

private func listSongs() -> JSON {
    let root = appSupportDir().appendingPathComponent("songs", isDirectory: true)
    var songs: [JSON] = []
    if let dirs = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
        for dir in dirs {
            let file = dir.appendingPathComponent("song.json")
            guard let data = try? Data(contentsOf: file),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? JSON else { continue }
            songs.append([
                "id": obj["id"] as? String ?? dir.lastPathComponent,
                "title": obj["title"] as? String ?? dir.lastPathComponent,
                "artist": obj["artist"] as? String ?? "",
                "bpm": obj["bpm"] ?? 122,
                "duration": obj["duration"] ?? 0,
            ])
        }
    }
    songs.append([
        "id": "friday-neon-warmup",
        "title": "Friday Neon Warmup (Built-in)",
        "artist": "FRIDAY Synth Groove",
        "bpm": 122,
        "duration": 48,
    ])
    return ["songs": songs, "count": songs.count]
}

private func readLastResults() -> JSON {
    let url = appSupportDir().appendingPathComponent("last-result.json")
    guard let data = try? Data(contentsOf: url),
          let obj = try? JSONSerialization.jsonObject(with: data) as? JSON else {
        return ["message": "No completed dance session recorded yet."]
    }
    return obj
}

@_cdecl("friday_plugin")
public func fridayPlugin(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let input = (try? JSONSerialization.jsonObject(with: Data(String(cString: request).utf8))) as? JSON ?? [:]
    let args = input["arguments"] as? JSON ?? [:]
    let reply: JSON

    switch input["op"] as? String {
    case "describe":
        reply = [
            "instructions": instructions,
            "tools": [
                [
                    "name": "friday_dance_play",
                    "description": "Open Friday Dance.app and start a real-time 3D multiplayer dance session.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "song": ["type": "string", "description": "Song title or id to dance to, e.g. Friday (Dopamine Re-Edit)"],
                            "players": ["type": "integer", "description": "Number of players (1 to 4)"],
                        ],
                    ],
                ],
                [
                    "name": "friday_dance_import",
                    "description": "Import a dance video from a YouTube URL or local video path into Friday Dance and extract its 3D choreography.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "url": ["type": "string", "description": "YouTube URL of a dance routine"],
                            "file": ["type": "string", "description": "Local path to an .mp4 or .mov dance video"],
                        ],
                    ],
                ],
                [
                    "name": "friday_dance_songs",
                    "description": "List the songs currently available in Friday Dance.",
                    "parameters": ["type": "object", "properties": [:]],
                ],
                [
                    "name": "friday_dance_results",
                    "description": "Read the scores, star rankings, and winner from the latest finished Friday Dance session.",
                    "parameters": ["type": "object", "properties": [:]],
                ],
            ],
        ]
    case "call":
        switch input["tool"] as? String {
        case "friday_dance_play":
            var comps = URLComponents()
            comps.scheme = "friday-dance"
            comps.host = "play"
            var items: [URLQueryItem] = []
            if let song = args["song"] as? String, !song.isEmpty {
                items.append(URLQueryItem(name: "song", value: song))
            }
            if let players = args["players"] as? Int {
                items.append(URLQueryItem(name: "players", value: String(max(1, min(4, players)))))
            }
            if !items.isEmpty { comps.queryItems = items }
            reply = openDanceURL(comps.string ?? "friday-dance://play")
        case "friday_dance_import":
            var comps = URLComponents()
            comps.scheme = "friday-dance"
            comps.host = "import"
            var items: [URLQueryItem] = []
            if let url = args["url"] as? String, !url.isEmpty {
                items.append(URLQueryItem(name: "url", value: url))
            }
            if let file = args["file"] as? String, !file.isEmpty {
                items.append(URLQueryItem(name: "file", value: file))
            }
            guard !items.isEmpty else {
                reply = ["error": "Provide a YouTube url or local file path to import."]
                break
            }
            comps.queryItems = items
            reply = openDanceURL(comps.string ?? "friday-dance://import")
        case "friday_dance_songs":
            reply = listSongs()
        case "friday_dance_results":
            reply = readLastResults()
        default:
            reply = ["error": "Unknown friday-dance tool."]
        }
    case "unload", "stop":
        reply = [:]
    default:
        reply = ["error": "Unknown op."]
    }

    let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}
