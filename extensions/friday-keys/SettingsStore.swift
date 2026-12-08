import Foundation

struct KeysSettings: Codable {
    var enabled: Bool = true
    var activeSwitch: String = SwitchCatalog.defaultSlug
    var volume: Double = 0.75
    var pitchVariation: Double = 0.35
    var spatialAudio: Bool = true
    var mouseClicks: Bool = true
    var scrollSounds: Bool = true
    var scrollHaptics: Bool = true
    var sleepOnVoice: Bool = true
    var sleepOnMic: Bool = true
    var sleepOnScreenShare: Bool = true
    var sleepOnFocus: Bool = false
    var sleepOnMedia: Bool = false
    var outputDevice: String = ""

    func toJSON() -> [String: Any] {
        [
            "enabled": enabled,
            "switch": activeSwitch,
            "volume": volume,
            "pitch_variation": pitchVariation,
            "spatial_audio": spatialAudio,
            "mouse_clicks": mouseClicks,
            "scroll_sounds": scrollSounds,
            "scroll_haptics": scrollHaptics,
            "sleep_on_voice": sleepOnVoice,
            "sleep_on_mic": sleepOnMic,
            "sleep_on_screen_share": sleepOnScreenShare,
            "sleep_on_focus": sleepOnFocus,
            "sleep_on_media": sleepOnMedia,
            "output_device": outputDevice
        ]
    }
}

struct KeysStats: Codable {
    var day: String = KeysStats.todayKey()
    var todayKeystrokes: Int = 0
    var totalKeystrokes: Int = 0
    var todayClicks: Int = 0
    var totalClicks: Int = 0
    var todayScrolls: Int = 0
    var totalScrolls: Int = 0
    var perSwitch: [String: Int] = [:]

    static func todayKey() -> String {
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: Date())
    }

    mutating func rolloverIfNeeded() {
        let today = Self.todayKey()
        if day != today {
            day = today
            todayKeystrokes = 0
            todayClicks = 0
            todayScrolls = 0
        }
    }

    func toJSON() -> [String: Any] {
        let favorite = perSwitch.max(by: { $0.value < $1.value })?.key ?? SwitchCatalog.defaultSlug
        return [
            "day": day,
            "today_keystrokes": todayKeystrokes,
            "total_keystrokes": totalKeystrokes,
            "today_clicks": todayClicks,
            "total_clicks": totalClicks,
            "today_scrolls": todayScrolls,
            "total_scrolls": totalScrolls,
            "favorite_switch": favorite,
            "per_switch": perSwitch
        ]
    }
}

struct CustomPackInfo {
    let id: String
    let name: String
    let directory: URL
    let wavCount: Int
    let format: String

    func toJSON() -> [String: Any] {
        [
            "slug": id,
            "brand": "Custom",
            "name": name,
            "full_name": name,
            "description": "Custom WAV sound pack (\(wavCount) audio files, \(format)).",
            "colors": ["#a7f3d0", "#34d399"],
            "is_new": false,
            "tactile": false,
            "custom": true,
            "path": directory.path,
            "wav_count": wavCount
        ]
    }
}

final class SettingsStore {
    let rootDir: URL
    let packsDir: URL
    private let settingsURL: URL
    private let statsURL: URL
    private let lock = NSLock()
    private var lastStatsSave = Date.distantPast

    var settings: KeysSettings
    var stats: KeysStats

    init(rootDir: URL? = nil) {
        let base: URL
        if let rootDir {
            base = rootDir
        } else if let envDir = ProcessInfo.processInfo.environment["FRIDAY_KEYS_HOME"], !envDir.isEmpty {
            base = URL(fileURLWithPath: envDir)
        } else {
            base = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".friday")
                .appendingPathComponent("friday-keys")
        }
        self.rootDir = base
        self.packsDir = base.appendingPathComponent("packs")
        self.settingsURL = base.appendingPathComponent("settings.json")
        self.statsURL = base.appendingPathComponent("stats.json")
        try? FileManager.default.createDirectory(at: packsDir, withIntermediateDirectories: true)
        self.settings = Self.load(KeysSettings.self, from: settingsURL) ?? KeysSettings()
        self.stats = Self.load(KeysStats.self, from: statsURL) ?? KeysStats()
        self.stats.rolloverIfNeeded()
    }

    func saveSettings() {
        lock.lock()
        let snap = settings
        lock.unlock()
        Self.write(snap, to: settingsURL)
    }

    func recordKeystroke(switchID: String) {
        lock.lock()
        stats.rolloverIfNeeded()
        stats.todayKeystrokes += 1
        stats.totalKeystrokes += 1
        stats.perSwitch[switchID, default: 0] += 1
        let shouldFlush = Date().timeIntervalSince(lastStatsSave) >= 8
        let snap = shouldFlush ? stats : nil
        if shouldFlush { lastStatsSave = Date() }
        lock.unlock()
        if let snap { Self.write(snap, to: statsURL) }
    }

    func recordClick() {
        lock.lock()
        stats.rolloverIfNeeded()
        stats.todayClicks += 1
        stats.totalClicks += 1
        lock.unlock()
    }

    func recordScroll() {
        lock.lock()
        stats.rolloverIfNeeded()
        stats.todayScrolls += 1
        stats.totalScrolls += 1
        lock.unlock()
    }

    func flushStats() {
        lock.lock()
        let snap = stats
        lastStatsSave = Date()
        lock.unlock()
        Self.write(snap, to: statsURL)
    }

    func resetStats() -> KeysStats {
        lock.lock()
        stats = KeysStats()
        let snap = stats
        lastStatsSave = Date()
        lock.unlock()
        Self.write(snap, to: statsURL)
        return snap
    }

    func listCustomPacks() -> [CustomPackInfo] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: packsDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var packs: [CustomPackInfo] = []
        for dir in entries {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            let wavs = files.filter { ["wav", "caf", "aiff", "m4a", "mp3"].contains($0.pathExtension.lowercased()) }
            guard !wavs.isEmpty else { continue }
            let configURL = dir.appendingPathComponent("config.json")
            var displayName = dir.lastPathComponent
            var format = "wav-folder"
            if let data = try? Data(contentsOf: configURL),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let n = obj["name"] as? String, !n.isEmpty { displayName = n }
                format = "mechvibes"
            }
            packs.append(CustomPackInfo(
                id: SwitchCatalog.normalize(dir.lastPathComponent),
                name: displayName,
                directory: dir,
                wavCount: wavs.count,
                format: format
            ))
        }
        return packs.sorted { $0.id < $1.id }
    }

    func importPack(from sourcePath: String, id requestedID: String?) throws -> CustomPackInfo {
        let fm = FileManager.default
        let expanded = (sourcePath as NSString).expandingTildeInPath
        let srcURL = URL(fileURLWithPath: expanded)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: srcURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw NSError(domain: "Friday Keys", code: 1, userInfo: [NSLocalizedDescriptionKey: "Pack folder not found at \(sourcePath)."])
        }
        let files = (try? fm.contentsOfDirectory(at: srcURL, includingPropertiesForKeys: nil)) ?? []
        let audioFiles = files.filter { ["wav", "caf", "aiff", "m4a", "mp3"].contains($0.pathExtension.lowercased()) }
        guard !audioFiles.isEmpty else {
            throw NSError(domain: "Friday Keys", code: 2, userInfo: [NSLocalizedDescriptionKey: "No audio files (.wav/.caf/.aiff/.m4a/.mp3) found in \(sourcePath)."])
        }
        let packID = SwitchCatalog.normalize(requestedID?.isEmpty == false ? requestedID! : srcURL.lastPathComponent)
        guard !packID.isEmpty, SwitchCatalog.resolve(packID) == nil else {
            throw NSError(domain: "Friday Keys", code: 3, userInfo: [NSLocalizedDescriptionKey: "Pack id '\(packID)' is empty or collides with a built-in switch."])
        }
        let dest = packsDir.appendingPathComponent(packID)
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        try fm.copyItem(at: srcURL, to: dest)
        guard let info = listCustomPacks().first(where: { $0.id == packID }) else {
            throw NSError(domain: "Friday Keys", code: 4, userInfo: [NSLocalizedDescriptionKey: "Imported pack could not be verified."])
        }
        return info
    }

    private static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func write<T: Encodable>(_ value: T, to url: URL) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
