import CoreGraphics
import Foundation

enum PointerStyle: String, Codable, CaseIterable {
    case hand, paw, middle, arrow, friday

    var displayName: String {
        switch self {
        case .hand: return "Tiny Hand"
        case .paw: return "Cat Paw"
        case .middle: return "Middle Child"
        case .arrow: return "Classic Arrow"
        case .friday: return "Friday"
        }
    }

    static func parse(_ raw: String) -> PointerStyle? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "hand", "tiny_hand", "tiny-hand", "finger": return .hand
        case "paw", "cat_paw", "cat-paw", "cat": return .paw
        case "middle", "middle_child", "middle-child", "bird": return .middle
        case "arrow", "classic", "classic_arrow", "classic-arrow", "cursor": return .arrow
        case "friday", "eyes", "friday_face": return .friday
        default: return nil
        }
    }
}

enum SoundPreset: String, Codable, CaseIterable {
    case none, knock, tap, pop, slap, boop, custom

    static func parse(_ raw: String) -> (SoundPreset, String?)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case "none", "off", "silent", "mute": return (.none, nil)
        case "knock", "wood": return (.knock, nil)
        case "tap", "click": return (.tap, nil)
        case "pop", "bubble": return (.pop, nil)
        case "slap", "smack": return (.slap, nil)
        case "boop", "friday", "synth": return (.boop, nil)
        default:
            let expanded = (trimmed as NSString).expandingTildeInPath
            return FileManager.default.fileExists(atPath: expanded) ? (.custom, expanded) : nil
        }
    }
}

struct HotkeySpec {
    let keyCode: Int64
    let flags: CGEventFlags

    static func parse(_ spec: String) -> HotkeySpec? {
        let parts = spec.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.last, let code = keyCodeMap[key] else { return nil }
        var mask: CGEventFlags = []
        for mod in parts.dropLast() {
            switch mod {
            case "ctrl", "control": mask.insert(.maskControl)
            case "opt", "option", "alt": mask.insert(.maskAlternate)
            case "cmd", "command", "meta": mask.insert(.maskCommand)
            case "shift": mask.insert(.maskShift)
            default: return nil
            }
        }
        return HotkeySpec(keyCode: code, flags: mask)
    }

    func matches(keyCode: Int64, flags: CGEventFlags) -> Bool {
        let relevant: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskShift]
        return self.keyCode == keyCode && flags.intersection(relevant) == self.flags
    }

    private static let keyCodeMap: [String: Int64] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19,
        "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29, "o": 31,
        "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46, "space": 49,
    ]
}

struct PokeyConfig: Codable, Equatable {
    var style: PointerStyle = .hand
    var colorHex: String = "#F7C6A3"
    var size: Double = 1.0
    var mood: Double = 0.45
    var flashesEnabled: Bool = true
    var sound: SoundPreset = .knock
    var customSoundPath: String? = nil
    var volume: Double = 0.75
    var muted: Bool = false
    var toggleHotkey: String = "ctrl+option+p"
    var presentationHotkey: String = "ctrl+option+t"

    static let namedColors: [String: String] = [
        "peach": "#F7C6A3", "warm": "#E8B088", "tan": "#C98D63",
        "brown": "#8E5A3C", "espresso": "#593524", "mint": "#34D399",
        "pink": "#F9A8D4", "white": "#F8FAFC", "black": "#1E293B", "gold": "#FACC15",
    ]

    static func parseColor(_ raw: String) -> String? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let preset = namedColors[key] { return preset }
        let hex = key.hasPrefix("#") ? String(key.dropFirst()) : key
        guard hex.count == 6, UInt32(hex, radix: 16) != nil else { return nil }
        return "#\(hex.uppercased())"
    }

    static func parseMood(_ raw: String) -> Double? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "shy", "shy_finger", "shy-finger": return 0.1
        case "polite", "presentation": return 0.3
        case "playful", "normal": return 0.55
        case "chaotic", "loud": return 0.8
        case "in_your_face", "in-your-face", "wild", "max": return 1.0
        default: return nil
        }
    }

    static func parseSize(_ raw: String) -> Double? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "shy", "tiny", "small": return 0.7
        case "normal", "medium": return 1.0
        case "large", "big": return 1.5
        case "loud", "huge", "in_your_face", "in-your-face": return 2.1
        default: return nil
        }
    }

    static var storageURL: URL {
        if let override = ProcessInfo.processInfo.environment["FRIDAY_POKEY_CONFIG"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".friday", isDirectory: true)
            .appendingPathComponent("pokey.json")
    }

    static func load() -> PokeyConfig {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode(PokeyConfig.self, from: data) else {
            return PokeyConfig()
        }
        return decoded
    }

    func save() {
        let url = Self.storageURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func toJSON() -> [String: Any] {
        var dict: [String: Any] = [
            "style": style.rawValue,
            "color": colorHex,
            "size": (size * 100).rounded() / 100,
            "mood": (mood * 100).rounded() / 100,
            "flashes": flashesEnabled,
            "sound": sound.rawValue,
            "volume": (volume * 100).rounded() / 100,
            "muted": muted,
            "toggle_hotkey": toggleHotkey,
            "presentation_hotkey": presentationHotkey,
        ]
        if let customSoundPath { dict["custom_sound_path"] = customSoundPath }
        return dict
    }
}
