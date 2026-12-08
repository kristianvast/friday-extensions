import AppKit
import CryptoKit
import Foundation
import UniformTypeIdentifiers

typealias JSON = [String: Any]

enum ClipTag: String, Codable, CaseIterable, Hashable {
    case group
    case image
    case gif
    case pdf
    case svg
    case file
    case files
    case video
    case audio
    case model3D
    case document
    case archive
    case url
    case json
    case markdown
    case latex
    case table
    case email
    case phone
    case address
    case code
    case color
    case richText
    case html
    case text

    var label: String {
        switch self {
        case .group: return "Group"
        case .image: return "Image"
        case .gif: return "GIF"
        case .pdf: return "PDF"
        case .svg: return "SVG"
        case .file: return "File"
        case .files: return "Files"
        case .video: return "Video"
        case .audio: return "Audio"
        case .model3D: return "3D"
        case .document: return "Doc"
        case .archive: return "Archive"
        case .url: return "URL"
        case .json: return "JSON"
        case .markdown: return "Markdown"
        case .latex: return "LaTeX"
        case .table: return "Table"
        case .email: return "Email"
        case .phone: return "Phone"
        case .address: return "Address"
        case .code: return "Code"
        case .color: return "Color"
        case .richText: return "Rich"
        case .html: return "HTML"
        case .text: return "Text"
        }
    }

    var symbolName: String {
        switch self {
        case .group: return "square.stack.3d.up.fill"
        case .image, .gif: return "photo"
        case .pdf: return "doc.richtext.fill"
        case .svg: return "scribble.variable"
        case .file: return "doc"
        case .files: return "doc.on.doc"
        case .video: return "film"
        case .audio: return "waveform"
        case .model3D: return "cube.transparent"
        case .document: return "doc.text"
        case .archive: return "archivebox"
        case .url: return "link"
        case .json: return "curlybraces"
        case .markdown: return "text.badge.checkmark"
        case .latex: return "x.squareroot"
        case .table: return "tablecells"
        case .email: return "envelope"
        case .phone: return "phone"
        case .address: return "mappin.and.ellipse"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .color: return "paintpalette"
        case .richText: return "doc.richtext"
        case .html: return "globe"
        case .text: return "text.alignleft"
        }
    }
}

enum ClipContentKind: String, Codable {
    case text
    case richText
    case html
    case image
    case file
    case files
    case svg
    case group
}

struct ClipDetailField: Codable, Equatable, Identifiable {
    var id: String { "\(key)::\(value)" }
    let key: String
    let value: String
    let source: String

    func toJSON() -> JSON {
        ["key": key, "value": value, "source": source]
    }
}

struct ClipItem: Codable, Equatable, Identifiable {
    let id: String
    var timestamp: Double
    var kind: ClipContentKind
    var text: String?
    var rtfBase64: String?
    var html: String?
    var blobFile: String?
    var filePaths: [String]
    var groupChildren: [ClipItem]
    var primaryTag: ClipTag
    var tags: [ClipTag]
    var detectedColorHex: String?
    var isPinned: Bool
    var collections: [String]
    var sourceAppName: String?
    var sourceBundleID: String?
    var ocrText: String?
    var aiFields: [ClipDetailField]?
    var aiDescription: String?
    var pasteCount: Int
    var lastPastedAt: Double?
    var userNote: String?

    var titlePreview: String {
        switch kind {
        case .group:
            let names = groupChildren.prefix(3).map { $0.singleLineSnippet(limit: 24) }
            let joined = names.joined(separator: " · ")
            return "Group (\(groupChildren.count)): \(joined)"
        case .image:
            if let ocr = ocrText?.trimmingCharacters(in: .whitespacesAndNewlines), !ocr.isEmpty {
                return "Image · \(ocr.replacingOccurrences(of: "\n", with: " ").prefix(64))"
            }
            return "Image"
        case .file:
            if let first = filePaths.first {
                return URL(fileURLWithPath: first).lastPathComponent
            }
            return "File"
        case .files:
            let first = filePaths.first.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Files"
            return filePaths.count > 1 ? "\(first) + \(filePaths.count - 1) more" : first
        case .svg:
            return "SVG Graphic"
        case .text, .richText, .html:
            return singleLineSnippet(limit: 96)
        }
    }

    func singleLineSnippet(limit: Int = 96) -> String {
        let raw = (text ?? html ?? filePaths.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let compact = raw.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        if compact.count <= limit { return compact.isEmpty ? primaryTag.label : compact }
        return String(compact.prefix(limit)) + "…"
    }

    var searchableText: String {
        var parts: [String] = [primaryTag.label]
        parts.append(contentsOf: tags.map(\.label))
        if let text { parts.append(text) }
        if let ocrText { parts.append(ocrText) }
        if let aiDescription { parts.append(aiDescription) }
        if let aiFields { parts.append(contentsOf: aiFields.map { "\($0.key) \($0.value)" }) }
        if let userNote { parts.append(userNote) }
        if let sourceAppName { parts.append(sourceAppName) }
        parts.append(contentsOf: filePaths.map { URL(fileURLWithPath: $0).lastPathComponent })
        if kind == .group {
            parts.append(contentsOf: groupChildren.map(\.searchableText))
        }
        return parts.joined(separator: " ").lowercased()
    }

    func fingerprint() -> String {
        var hasher = SHA256()
        hasher.update(data: Data(kind.rawValue.utf8))
        if let text { hasher.update(data: Data(text.utf8)) }
        if let blobFile { hasher.update(data: Data(blobFile.utf8)) }
        if !filePaths.isEmpty { hasher.update(data: Data(filePaths.joined(separator: "\n").utf8)) }
        if kind == .group {
            for child in groupChildren {
                hasher.update(data: Data(child.id.utf8))
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func toSummaryJSON(index: Int? = nil) -> JSON {
        var out: JSON = [
            "id": id,
            "kind": kind.rawValue,
            "tag": primaryTag.rawValue,
            "tags": tags.map(\.rawValue),
            "preview": titlePreview,
            "pinned": isPinned,
            "collections": collections,
            "timestamp": timestamp,
            "paste_count": pasteCount,
        ]
        if let index { out["index"] = index }
        if let detectedColorHex { out["color"] = detectedColorHex }
        if let sourceAppName { out["source_app"] = sourceAppName }
        if let sourceBundleID { out["source_bundle_id"] = sourceBundleID }
        if !filePaths.isEmpty { out["file_paths"] = filePaths }
        if kind == .group { out["group_count"] = groupChildren.count }
        if let aiFields { out["ai_fields_count"] = aiFields.count }
        if let ocrText, !ocrText.isEmpty { out["has_ocr"] = true }
        return out
    }
}

struct ClipSettings: Codable, Equatable {
    var enabled: Bool = true
    var ringLimit: Int = 200
    var unlimitedRing: Bool = false
    var interactionSounds: Bool = true
    var showHints: Bool = true
    var screenshotCapture: Bool = false
    var pastePlainDefault: Bool = false
    var captureRichText: Bool = true
    var captureFiles: Bool = true
    var showColorSwatches: Bool = true
    var advanceAfterMark: Bool = true
    var openDelayMs: Int = 140
    var autoDismissSeconds: Int = 0
    var referenceAppAffinity: Bool = true
    var aiDetailsEnabled: Bool = true
    var excludedBundleIDs: [String] = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "com.apple.keychainaccess",
    ]
    var pasteBlockedBundleIDs: [String] = []

    func toJSON() -> JSON {
        [
            "enabled": enabled,
            "ring_limit": ringLimit,
            "unlimited_ring": unlimitedRing,
            "interaction_sounds": interactionSounds,
            "show_hints": showHints,
            "screenshot_capture": screenshotCapture,
            "paste_plain_default": pastePlainDefault,
            "capture_rich_text": captureRichText,
            "capture_files": captureFiles,
            "show_color_swatches": showColorSwatches,
            "advance_after_mark": advanceAfterMark,
            "open_delay_ms": openDelayMs,
            "auto_dismiss_seconds": autoDismissSeconds,
            "reference_app_affinity": referenceAppAffinity,
            "ai_details_enabled": aiDetailsEnabled,
            "excluded_apps": excludedBundleIDs,
            "paste_blocked_apps": pasteBlockedBundleIDs,
        ]
    }
}

struct ClipStorePayload: Codable {
    var items: [ClipItem] = []
    var collections: [String] = []
    var activeCollection: String? = nil
    var rememberForeverCollections: [String] = []
}

enum SidePanelStage: String {
    case none
    case preview
    case transform
    case details
    case similar
}

enum SmartBackContext: String {
    case mainList
    case category
    case pinned
    case transform
    case details
    case similar
}

enum ContentDetector {
    static let concealedPasteboardTypes: Set<String> = [
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword",
        "de.petermaurer.TransientPasteboardType",
        "com.typeit4me.clipping",
    ]

    static func shouldIgnorePasteboard(types: [NSPasteboard.PasteboardType]) -> Bool {
        for t in types where concealedPasteboardTypes.contains(t.rawValue) {
            return true
        }
        return false
    }

    static func detectText(
        _ raw: String,
        hasRichText: Bool = false,
        hasHTML: Bool = false
    ) -> (primary: ClipTag, tags: [ClipTag], colorHex: String?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var tags: [ClipTag] = []
        var colorHex: String? = nil

        if let hex = parseHexColor(trimmed) {
            colorHex = hex
            tags.append(.color)
        }

        if isSingleURL(trimmed) {
            tags.append(.url)
        }

        if isJSON(trimmed) {
            tags.append(.json)
        }

        if isEmail(trimmed) {
            tags.append(.email)
        }

        if isPhone(trimmed) {
            tags.append(.phone)
        }

        if isLaTeX(trimmed) {
            tags.append(.latex)
        }

        if isTable(trimmed) {
            tags.append(.table)
        }

        if isCode(trimmed) {
            tags.append(.code)
        }

        if isMarkdown(trimmed) {
            tags.append(.markdown)
        }

        if hasHTML { tags.append(.html) }
        if hasRichText { tags.append(.richText) }
        if tags.isEmpty { tags.append(.text) }

        let priority: [ClipTag] = [
            .color, .url, .json, .email, .phone, .latex, .table, .code, .markdown, .html, .richText, .text,
        ]
        let primary = priority.first { tags.contains($0) } ?? .text
        return (primary, deduplicated(tags), colorHex)
    }

    static func detectFiles(_ paths: [String]) -> (primary: ClipTag, tags: [ClipTag]) {
        guard !paths.isEmpty else { return (.file, [.file]) }
        if paths.count > 1 {
            var tags: [ClipTag] = [.files]
            let firstTags = detectSingleFile(paths[0]).tags
            tags.append(contentsOf: firstTags)
            return (.files, deduplicated(tags))
        }
        return detectSingleFile(paths[0])
    }

    private static func detectSingleFile(_ path: String) -> (primary: ClipTag, tags: [ClipTag]) {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        switch ext {
        case "pdf": return (.pdf, [.pdf, .file])
        case "gif": return (.gif, [.gif, .image, .file])
        case "svg": return (.svg, [.svg, .image, .file])
        case "png", "jpg", "jpeg", "webp", "heic", "tiff", "bmp", "avif": return (.image, [.image, .file])
        case "mp4", "mov", "mkv", "webm", "m4v", "avi": return (.video, [.video, .file])
        case "mp3", "wav", "m4a", "flac", "aac", "ogg": return (.audio, [.audio, .file])
        case "usdz", "obj", "glb", "gltf", "stl", "dae", "fbx": return (.model3D, [.model3D, .file])
        case "zip", "tar", "gz", "tgz", "7z", "rar", "xz", "dmg": return (.archive, [.archive, .file])
        case "doc", "docx", "pages", "rtf", "odt", "txt", "md", "csv", "xlsx", "numbers", "pptx", "key":
            return (.document, [.document, .file])
        case "swift", "ts", "tsx", "js", "jsx", "py", "rs", "go", "c", "cpp", "h", "java", "kt", "rb", "sh", "sql":
            return (.code, [.code, .file])
        case "json":
            return (.json, [.json, .file])
        default:
            return (.file, [.file])
        }
    }

    static func parseHexColor(_ s: String) -> String? {
        let cleaned = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.hasPrefix("#") else { return nil }
        let hex = String(cleaned.dropFirst())
        guard hex.count == 3 || hex.count == 6 || hex.count == 8,
              hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        if hex.count == 3 {
            let expanded = hex.map { "\($0)\($0)" }.joined()
            return "#" + expanded.uppercased()
        }
        return "#" + hex.uppercased()
    }

    static func isSingleURL(_ s: String) -> Bool {
        guard !s.contains("\n"), !s.contains(" "),
              let url = URL(string: s),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "ftp", "ssh", "file"].contains(scheme),
              url.host != nil || scheme == "file" else { return false }
        return true
    }

    static func isJSON(_ s: String) -> Bool {
        guard (s.hasPrefix("{") && s.hasSuffix("}")) || (s.hasPrefix("[") && s.hasSuffix("]")) else { return false }
        guard let data = s.data(using: .utf8) else { return false }
        return (try? JSONSerialization.jsonObject(with: data)) != nil
    }

    static func isEmail(_ s: String) -> Bool {
        let pattern = #"^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$"#
        return s.range(of: pattern, options: .regularExpression) != nil
    }

    static func isPhone(_ s: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "+0123456789()-. ")
        guard !s.isEmpty, s.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        let digits = s.filter(\.isNumber)
        return digits.count >= 7 && digits.count <= 15 && s.range(of: #"^\d{1,4}[.\-/]\d{1,2}[.\-/]\d{2,4}$"#, options: .regularExpression) == nil
    }

    static func isLaTeX(_ s: String) -> Bool {
        let markers = ["\\begin{", "\\frac{", "\\sum_", "\\int_", "$$", "\\alpha", "\\beta", "\\sqrt{"]
        return markers.contains { s.contains($0) }
    }

    static func isTable(_ s: String) -> Bool {
        let lines = s.split(separator: "\n", omittingEmptySubsequences: true)
        guard lines.count >= 2 else { return false }
        let tabCounts = lines.prefix(6).map { $0.filter { $0 == "\t" }.count }
        if let first = tabCounts.first, first >= 1, tabCounts.allSatisfy({ $0 == first }) { return true }
        let commaCounts = lines.prefix(6).map { $0.filter { $0 == "," }.count }
        if let first = commaCounts.first, first >= 2, commaCounts.allSatisfy({ $0 == first }) { return true }
        return false
    }

    static func isCode(_ s: String) -> Bool {
        let cues = [
            "func ", "import ", "struct ", "class ", "enum ", "const ", "let ", "var ",
            "function ", "def ", "return ", "async ", "await ", "=>", "public static void",
            "System.out.println", "#include", "SELECT ", "CREATE TABLE", "interface ", "export ",
            "#!/", "package ", "fn ", "impl ", "match ",
        ]
        var hits = 0
        for cue in cues where s.contains(cue) { hits += 1 }
        if hits >= 2 { return true }
        if hits == 1 && (s.contains("{") || s.contains("}") || s.contains("->") || s.contains("():")) { return true }
        return false
    }

    static func isMarkdown(_ s: String) -> Bool {
        if s.range(of: #"\[[^\]\n]+\]\([^)\n]+\)"#, options: .regularExpression) != nil { return true }
        if s.range(of: #"(?m)^#{1,6}\s+\S+"#, options: .regularExpression) != nil { return true }
        if s.contains("```") { return true }
        let bullets = s.split(separator: "\n").filter { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("- ") || t.hasPrefix("* ")
        }
        return bullets.count >= 2
    }

    private static func deduplicated(_ tags: [ClipTag]) -> [ClipTag] {
        var seen = Set<ClipTag>()
        return tags.filter { seen.insert($0).inserted }
    }
}

final class ClipRingStorage {
    let baseDir: URL
    let blobsDir: URL
    let convertedDir: URL
    let historyURL: URL
    let settingsURL: URL

    init(baseDir: URL? = nil) {
        if let baseDir {
            self.baseDir = baseDir
        } else if let envDir = ProcessInfo.processInfo.environment["FRIDAY_CLIP_RING_DIR"], !envDir.isEmpty {
            self.baseDir = URL(fileURLWithPath: envDir, isDirectory: true)
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            self.baseDir = support.appendingPathComponent("Friday/clip-ring", isDirectory: true)
        }
        self.blobsDir = self.baseDir.appendingPathComponent("blobs", isDirectory: true)
        self.convertedDir = self.baseDir.appendingPathComponent("converted", isDirectory: true)
        self.historyURL = self.baseDir.appendingPathComponent("history.json")
        self.settingsURL = self.baseDir.appendingPathComponent("settings.json")
        ensureDirs()
    }

    func ensureDirs() {
        let fm = FileManager.default
        try? fm.createDirectory(at: baseDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: blobsDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: convertedDir, withIntermediateDirectories: true)
    }

    func loadPayload() -> ClipStorePayload {
        guard let data = try? Data(contentsOf: historyURL),
              let payload = try? JSONDecoder().decode(ClipStorePayload.self, from: data) else {
            return ClipStorePayload()
        }
        return payload
    }

    func savePayload(_ payload: ClipStorePayload) {
        ensureDirs()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        guard let data = try? encoder.encode(payload) else { return }
        try? data.write(to: historyURL, options: .atomic)
    }

    func loadSettings() -> ClipSettings {
        guard let data = try? Data(contentsOf: settingsURL),
              let decoded = try? JSONDecoder().decode(ClipSettings.self, from: data) else {
            return ClipSettings()
        }
        return decoded
    }

    func saveSettings(_ settings: ClipSettings) {
        ensureDirs()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(settings) else { return }
        try? data.write(to: settingsURL, options: .atomic)
    }

    func writeBlob(_ data: Data, ext: String) -> String? {
        ensureDirs()
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let filename = "\(digest.prefix(24)).\(ext)"
        let url = blobsDir.appendingPathComponent(filename)
        if !FileManager.default.fileExists(atPath: url.path) {
            do { try data.write(to: url, options: .atomic) }
            catch { return nil }
        }
        return filename
    }

    func readBlob(_ filename: String) -> Data? {
        try? Data(contentsOf: blobsDir.appendingPathComponent(filename))
    }

    func blobURL(_ filename: String) -> URL {
        blobsDir.appendingPathComponent(filename)
    }

    func purgeOrphanBlobs(keeping items: [ClipItem]) {
        var keep = Set<String>()
        func collect(_ item: ClipItem) {
            if let f = item.blobFile { keep.insert(f) }
            for child in item.groupChildren { collect(child) }
        }
        items.forEach(collect)
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: blobsDir.path) else { return }
        for f in files where !keep.contains(f) {
            try? FileManager.default.removeItem(at: blobsDir.appendingPathComponent(f))
        }
    }
}
