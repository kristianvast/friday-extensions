import Foundation

enum StudioFiles {
    static var baseDir: URL {
        if let custom = ProcessInfo.processInfo.environment["FRIDAY_ABLETON_STUDIO_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Music/Ableton/User Library/Friday Studio", isDirectory: true)
    }

    static var presetsDir: URL { baseDir.appendingPathComponent("Presets", isDirectory: true) }
    static var templatesDir: URL { baseDir.appendingPathComponent("Templates", isDirectory: true) }
    static var midiDir: URL { baseDir.appendingPathComponent("MIDI", isDirectory: true) }
    static var audioDir: URL { baseDir.appendingPathComponent("Audio", isDirectory: true) }

    static var abletonTemplatesDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Music/Ableton/User Library/Templates", isDirectory: true)
    }

    private static let blockedRoots = [".ssh", ".gnupg", ".aws", ".kube"]

    static func resolveFolder(_ input: String?, defaultDir: URL) throws -> URL {
        guard let raw = input?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return defaultDir
        }
        let url: URL
        if raw.hasPrefix("/") || raw.hasPrefix("~") {
            url = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        } else {
            url = defaultDir.appendingPathComponent(raw, isDirectory: true).standardizedFileURL
        }
        try validateSafePath(url)
        return url
    }

    static func resolveFile(_ input: String, defaultDir: URL) throws -> URL {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "StudioFiles", code: 1, userInfo: [NSLocalizedDescriptionKey: "Path cannot be empty."])
        }
        let url: URL
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
            url = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath).standardizedFileURL
        } else {
            url = defaultDir.appendingPathComponent(trimmed).standardizedFileURL
        }
        try validateSafePath(url)
        return url
    }

    private static func validateSafePath(_ url: URL) throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).standardizedFileURL.path
        let path = url.standardizedFileURL.path
        let inHome = path == home || path.hasPrefix(home + "/")
        let inTmp = path.hasPrefix(tmp) || path.hasPrefix("/tmp/") || path.hasPrefix("/private/tmp/") || path.hasPrefix("/var/folders/") || path.hasPrefix("/private/var/folders/")
        guard inHome || inTmp else {
            throw NSError(domain: "StudioFiles", code: 2, userInfo: [NSLocalizedDescriptionKey: "Path must be inside your home directory (e.g. ~/Music/Ableton/...)."])
        }
        for blocked in blockedRoots {
            let bpath = home + "/" + blocked
            if path == bpath || path.hasPrefix(bpath + "/") {
                throw NSError(domain: "StudioFiles", code: 3, userInfo: [NSLocalizedDescriptionKey: "Refusing to access protected folder \(blocked)."])
            }
        }
    }

    static func sanitizeFilename(_ name: String, fallback: String = "untitled") -> String {
        let cleaned = name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\0", with: "")
        return cleaned.isEmpty ? fallback : cleaned
    }

    static func createFolder(path: String, subfolders: [String] = []) -> JSON {
        do {
            let root = try resolveFolder(path, defaultDir: baseDir)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            var created: [String] = [root.path]
            for sub in subfolders where !sub.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let child = root.appendingPathComponent(sub, isDirectory: true).standardizedFileURL
                try validateSafePath(child)
                try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
                created.append(child.path)
            }
            return ["ok": true, "folder": root.path, "created": created]
        } catch {
            return ["error": error.localizedDescription]
        }
    }

    static func listFolder(path: String?) -> JSON {
        do {
            let dir = try resolveFolder(path, defaultDir: baseDir)
            guard FileManager.default.fileExists(atPath: dir.path) else {
                return ["folder": dir.path, "exists": false, "folders": [], "files": []]
            }
            let urls = try FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            )
            var folders: [String] = []
            var files: [JSON] = []
            for url in urls.sorted(by: { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }) {
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                if values?.isDirectory == true {
                    folders.append(url.lastPathComponent)
                } else {
                    files.append([
                        "name": url.lastPathComponent,
                        "path": url.path,
                        "ext": url.pathExtension.lowercased(),
                        "bytes": values?.fileSize ?? 0,
                    ])
                }
            }
            return ["folder": dir.path, "exists": true, "folders": folders, "files": files]
        } catch {
            return ["error": error.localizedDescription]
        }
    }

    static func savePreset(name: String, folder: String?, data: JSON) -> JSON {
        do {
            let dir = try resolveFolder(folder, defaultDir: presetsDir)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let safe = sanitizeFilename(name, fallback: "preset")
            let fileName = safe.lowercased().hasSuffix(".json") ? safe : safe + ".json"
            let url = dir.appendingPathComponent(fileName)
            var record = data
            record["name"] = name
            record["saved_at"] = ISO8601DateFormatter().string(from: Date())
            let json = try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
            try json.write(to: url, options: .atomic)
            let devices = (data["devices"] as? [JSON]) ?? []
            return [
                "ok": true,
                "name": name,
                "path": url.path,
                "scope": data["scope"] ?? "chain",
                "device_count": devices.count,
                "devices": devices.compactMap { $0["name"] as? String },
            ]
        } catch {
            return ["error": error.localizedDescription]
        }
    }

    static func loadPresetFile(name: String, folder: String?) throws -> (url: URL, data: JSON) {
        let dir = try resolveFolder(folder, defaultDir: presetsDir)
        let direct = try resolveFile(name, defaultDir: dir)
        let candidates = [
            direct,
            direct.pathExtension.isEmpty ? direct.appendingPathExtension("json") : direct,
            dir.appendingPathComponent(sanitizeFilename(name) + ".json"),
        ]
        for candidate in candidates where FileManager.default.fileExists(atPath: candidate.path) {
            let raw = try Data(contentsOf: candidate)
            if let obj = try JSONSerialization.jsonObject(with: raw) as? JSON {
                return (candidate, obj)
            }
        }
        if let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) {
            let needle = name.lowercased().replacingOccurrences(of: ".json", with: "")
            for case let file as URL in enumerator where file.pathExtension.lowercased() == "json" {
                let stem = file.deletingPathExtension().lastPathComponent.lowercased()
                if stem == needle || stem.contains(needle) {
                    let raw = try Data(contentsOf: file)
                    if let obj = try JSONSerialization.jsonObject(with: raw) as? JSON {
                        return (file, obj)
                    }
                }
            }
        }
        throw NSError(domain: "StudioFiles", code: 4, userInfo: [NSLocalizedDescriptionKey: "Preset '\(name)' not found in \(dir.path)."])
    }

    static func listJSONLibrary(root: URL, folder: String?) -> JSON {
        do {
            let dir = try resolveFolder(folder, defaultDir: root)
            guard FileManager.default.fileExists(atPath: dir.path) else {
                return ["folder": dir.path, "items": []]
            }
            var items: [JSON] = []
            if let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) {
                for case let file as URL in enumerator where file.pathExtension.lowercased() == "json" {
                    let rel = file.path.replacingOccurrences(of: dir.path + "/", with: "")
                    let obj = (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? JSON }
                    var entry: JSON = [
                        "name": obj?["name"] as? String ?? file.deletingPathExtension().lastPathComponent,
                        "relative_path": rel,
                        "path": file.path,
                    ]
                    if let scope = obj?["scope"] { entry["scope"] = scope }
                    if let devices = obj?["devices"] as? [JSON] { entry["devices"] = devices.compactMap { $0["name"] as? String } }
                    if let tracks = obj?["tracks"] as? [JSON] { entry["track_count"] = tracks.count }
                    if let tempo = obj?["tempo"] { entry["tempo"] = tempo }
                    items.append(entry)
                }
            }
            items.sort { ($0["name"] as? String ?? "").lowercased() < ($1["name"] as? String ?? "").lowercased() }
            return ["folder": dir.path, "count": items.count, "items": items]
        } catch {
            return ["error": error.localizedDescription]
        }
    }

    static func saveTemplate(name: String, folder: String?, data: JSON) -> JSON {
        do {
            let dir = try resolveFolder(folder, defaultDir: templatesDir)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let safe = sanitizeFilename(name, fallback: "template")
            let fileName = safe.lowercased().hasSuffix(".json") ? safe : safe + ".json"
            let url = dir.appendingPathComponent(fileName)
            var record = data
            record["name"] = name
            record["saved_at"] = ISO8601DateFormatter().string(from: Date())
            let json = try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
            try json.write(to: url, options: .atomic)
            let tracks = (data["tracks"] as? [JSON]) ?? []
            return [
                "ok": true,
                "name": name,
                "path": url.path,
                "tempo": data["tempo"] ?? 120,
                "track_count": tracks.count,
            ]
        } catch {
            return ["error": error.localizedDescription]
        }
    }

    static func loadTemplateFile(name: String, folder: String?) throws -> (url: URL, data: JSON) {
        let dir = try resolveFolder(folder, defaultDir: templatesDir)
        let direct = try resolveFile(name, defaultDir: dir)
        let candidates = [
            direct,
            direct.pathExtension.isEmpty ? direct.appendingPathExtension("json") : direct,
            dir.appendingPathComponent(sanitizeFilename(name) + ".json"),
        ]
        for candidate in candidates where FileManager.default.fileExists(atPath: candidate.path) {
            let raw = try Data(contentsOf: candidate)
            if let obj = try JSONSerialization.jsonObject(with: raw) as? JSON {
                return (candidate, obj)
            }
        }
        if let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) {
            let needle = name.lowercased().replacingOccurrences(of: ".json", with: "")
            for case let file as URL in enumerator where file.pathExtension.lowercased() == "json" {
                let stem = file.deletingPathExtension().lastPathComponent.lowercased()
                if stem == needle || stem.contains(needle) {
                    let raw = try Data(contentsOf: file)
                    if let obj = try JSONSerialization.jsonObject(with: raw) as? JSON {
                        return (file, obj)
                    }
                }
            }
        }
        throw NSError(domain: "StudioFiles", code: 5, userInfo: [NSLocalizedDescriptionKey: "Template '\(name)' not found in \(dir.path)."])
    }

    static func deleteLibraryFile(name: String, folder: String?, root: URL) -> JSON {
        do {
            let found = root == presetsDir
                ? try loadPresetFile(name: name, folder: folder).url
                : try loadTemplateFile(name: name, folder: folder).url
            try FileManager.default.removeItem(at: found)
            return ["ok": true, "deleted": found.path]
        } catch {
            return ["error": error.localizedDescription]
        }
    }

    static func writeMidiFile(
        notes rawNotes: [JSON],
        tempo: Double,
        signatureNumerator: Int,
        signatureDenominator: Int,
        folder: String?,
        filename: String
    ) -> JSON {
        do {
            let dir = try resolveFolder(folder, defaultDir: midiDir)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let safe = sanitizeFilename(filename, fallback: "clip")
            let name = safe.lowercased().hasSuffix(".mid") || safe.lowercased().hasSuffix(".midi") ? safe : safe + ".mid"
            let url = dir.appendingPathComponent(name)

            let notes: [MidiNote] = rawNotes.compactMap { item in
                guard let pitch = (item["pitch"] as? NSNumber)?.intValue else { return nil }
                let start = (item["start"] as? NSNumber)?.doubleValue ?? (item["start_time"] as? NSNumber)?.doubleValue ?? 0.0
                let duration = (item["duration"] as? NSNumber)?.doubleValue ?? 0.5
                let velocity = (item["velocity"] as? NSNumber)?.intValue ?? 100
                let mute = item["mute"] as? Bool ?? false
                return MidiNote(pitch: pitch, start: start, duration: duration, velocity: velocity, mute: mute)
            }

            let data = MidiCodec.encode(
                notes: notes,
                tempo: tempo,
                signatureNumerator: signatureNumerator,
                signatureDenominator: signatureDenominator,
                trackName: (name as NSString).deletingPathExtension
            )
            try data.write(to: url, options: .atomic)
            return ["ok": true, "path": url.path, "note_count": notes.count, "bytes": data.count]
        } catch {
            return ["error": error.localizedDescription]
        }
    }

    static func copyFileToFolder(sourcePath: String, folder: String?, filename: String?, defaultDir: URL) -> JSON {
        do {
            let src = URL(fileURLWithPath: (sourcePath as NSString).expandingTildeInPath).standardizedFileURL
            guard FileManager.default.fileExists(atPath: src.path) else {
                return ["error": "Source file not found: \(src.path)"]
            }
            let dir = try resolveFolder(folder, defaultDir: defaultDir)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let ext = src.pathExtension
            let destName: String
            if let custom = filename?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                let safe = sanitizeFilename(custom)
                destName = (!ext.isEmpty && !safe.lowercased().hasSuffix("." + ext.lowercased())) ? "\(safe).\(ext)" : safe
            } else {
                destName = src.lastPathComponent
            }
            let dest = dir.appendingPathComponent(destName)
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: src, to: dest)
            let attrs = try? FileManager.default.attributesOfItem(atPath: dest.path)
            return [
                "ok": true,
                "source": src.path,
                "path": dest.path,
                "bytes": (attrs?[.size] as? NSNumber)?.intValue ?? 0,
            ]
        } catch {
            return ["error": error.localizedDescription]
        }
    }
}
