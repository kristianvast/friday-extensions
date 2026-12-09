import AppKit

let lineDefaults = UserDefaults(suiteName: "dev.vastveit.friday-line")!

private typealias JSON = [String: Any]

@MainActor private var app: AppDelegate?

@_cdecl("friday_plugin")
public func fridayPlugin(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let input = (try? JSONSerialization.jsonObject(with: Data(String(cString: request).utf8))) as? JSON ?? [:]
    let reply: JSON
    switch input["op"] as? String {
    case "describe":
        reply = ["tools": []]
    case "load":
        DispatchQueue.main.async {
            guard app == nil else { return }
            Migration.fromTendedero()
            let started = AppDelegate()
            started.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            app = started
        }
        reply = [:]
    case "unload":
        onMain {
            app?.stop()
            app = nil
        }
        reply = [:]
    case "settings":
        reply = ["settings": onMain(settings)]
    case "set":
        reply = ["settings": onMain {
            apply(input["key"] as? String ?? "", input["value"])
            return settings()
        }]
    default:
        reply = [:]
    }
    let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}

private func onMain<T>(_ body: @MainActor () -> T) -> T {
    Thread.isMainThread ? MainActor.assumeIsolated(body) : DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
}

@MainActor private func settings() -> [JSON] {
    func toggle(_ key: String, _ label: String, _ value: Bool, _ section: String) -> JSON {
        ["key": key, "label": label, "type": "toggle", "value": value, "section": section]
    }
    let handling = Inbox.isEnabled && !(app?.inboxUnavailable ?? false)
    return [
        ["key": "show", "label": "Show or hide the line", "type": "button", "section": "Line"],
        toggle("sounds", "Sounds", app?.line.soundOn ?? true, "Line"),
        toggle("menu_bar", "Bring down from the menu bar", AppDelegate.opensFromMenuBar, "Line"),
        toggle("peek", "Show what's new for a moment", AppDelegate.peeksAtNew, "Line"),
        toggle("screenshots", "Handle screenshots", handling, "Screenshots"),
        toggle("images", "Images", ClipboardWatcher.imagesEnabled, "Hang what you copy"),
        toggle("text", "Text", ClipboardWatcher.textEnabled, "Hang what you copy"),
        toggle("links", "Links", ClipboardWatcher.linksEnabled, "Hang what you copy"),
    ]
}

@MainActor private func apply(_ key: String, _ value: Any?) {
    let on = value as? Bool ?? false
    switch key {
    case "show": app?.toggle()
    case "sounds": app?.line.soundOn = on
    case "menu_bar": AppDelegate.opensFromMenuBar = on
    case "peek": AppDelegate.peeksAtNew = on
    case "screenshots": app?.setInbox(on)
    case "images": ClipboardWatcher.imagesEnabled = on; app?.refreshClipboardWatcher()
    case "text": ClipboardWatcher.textEnabled = on; app?.refreshClipboardWatcher()
    case "links": ClipboardWatcher.linksEnabled = on; app?.refreshClipboardWatcher()
    default: break
    }
}

enum Migration {
    private static let domain = "app.tendedero.Tendedero" as CFString
    private static let doneKey = "migratedFromTendedero"

    @MainActor static func fromTendedero() {
        guard !lineDefaults.bool(forKey: doneKey) else { return }
        lineDefaults.set(true, forKey: doneKey)
        let fm = FileManager.default
        let pictures = fm.urls(for: .picturesDirectory, in: .userDomainMask)[0]
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let moves = [
            (pictures.appendingPathComponent("Tendedero"), Inbox.defaultFolder),
            (support.appendingPathComponent("Tendedero"), support.appendingPathComponent("Friday Line")),
        ]
        for (old, new) in moves where fm.fileExists(atPath: old.path) && !fm.fileExists(atPath: new.path) {
            try? fm.moveItem(at: old, to: new)
        }
        let keys = CFPreferencesCopyKeyList(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] ?? []
        for key in keys where lineDefaults.object(forKey: key) == nil {
            guard let value = CFPreferencesCopyAppValue(key as CFString, domain) else { continue }
            lineDefaults.set(renamed(value, moves.map { ($0.0.path, $0.1.path) }), forKey: key)
        }
    }

    private static func renamed(_ value: Any, _ moves: [(String, String)]) -> Any {
        switch value {
        case let path as String:
            return moves.first { path == $0.0 || path.hasPrefix($0.0 + "/") }.map { $0.1 + path.dropFirst($0.0.count) } ?? path
        case let list as [Any]:
            return list.map { renamed($0, moves) }
        case let dict as [String: Any]:
            return dict.mapValues { renamed($0, moves) }
        default:
            return value
        }
    }
}
