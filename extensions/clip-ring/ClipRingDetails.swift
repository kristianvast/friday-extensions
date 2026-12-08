import Foundation

enum ClipDetailsExtractor {
    static func extractInstant(from item: ClipItem, storage: ClipRingStorage) -> [ClipDetailField] {
        var fields: [ClipDetailField] = []
        var seen = Set<String>()

        func add(_ key: String, _ value: String, source: String = "instant") {
            let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanVal = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanKey.isEmpty, !cleanVal.isEmpty else { return }
            let dedupe = "\(cleanKey.lowercased())::\(cleanVal.lowercased())"
            if seen.insert(dedupe).inserted {
                fields.append(ClipDetailField(key: cleanKey, value: cleanVal, source: source))
            }
        }

        if let existing = item.aiFields {
            for f in existing {
                add(f.key, f.value, source: f.source)
            }
        }

        if let hex = item.detectedColorHex, let rgb = ClipTransformRegistry.hexToRGB(hex) {
            add("hex", hex)
            add("rgb", "rgb(\(Int((rgb.r * 255).rounded())), \(Int((rgb.g * 255).rounded())), \(Int((rgb.b * 255).rounded())))")
        }

        if !item.filePaths.isEmpty {
            for (i, path) in item.filePaths.prefix(8).enumerated() {
                let url = URL(fileURLWithPath: path)
                add(item.filePaths.count == 1 ? "file_name" : "file_\(i + 1)", url.lastPathComponent)
                add(item.filePaths.count == 1 ? "file_path" : "path_\(i + 1)", path)
            }
        }

        guard let text = ClipTransformRegistry.extractPlainText(item, storage: storage), !text.isEmpty else {
            return fields
        }

        if item.tags.contains(.json),
           let data = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for (k, v) in obj.sorted(by: { $0.key < $1.key }).prefix(20) {
                if let s = v as? String { add(k, s) }
                else if let n = v as? NSNumber { add(k, n.stringValue) }
            }
        }

        extractRegex(
            #"(?m)^[ \t]*([A-Za-z][A-Za-z0-9 /_&.'-]{1,36}?)[ \t]*:[ \t]*(?!//)([^\r\n]{1,200})$"#,
            in: text
        ) { match, ns in
            let rawKey = ns.substring(with: match.range(at: 1))
            let val = ns.substring(with: match.range(at: 2))
            if rawKey.lowercased() != "http" && rawKey.lowercased() != "https" {
                add(rawKey, val)
            }
        }

        extractRegex(
            #"([$€£¥₹]\s?\d[\d,]*(?:\.\d{1,2})?|\b\d[\d,]*(?:\.\d{2})?\s?(?:USD|EUR|GBP|NOK|INR|JPY|AUD|CAD)\b)"#,
            in: text
        ) { match, ns in
            add("amount", ns.substring(with: match.range(at: 1)))
        }

        extractRegex(
            #"\b((?:INV|ORD|REF|SKU|ID|PO|CASE|TKT|PR|BUG)-[A-Z0-9-]{2,20}|(?=[A-Z0-9-]{6,22}\b)(?=[A-Z-]*\d)(?=\d*[A-Z])[A-Z]{2,6}-?\d[A-Z0-9-]{2,14})\b"#,
            in: text
        ) { match, ns in
            add("reference_code", ns.substring(with: match.range(at: 1)))
        }

        extractRegex(#"\b([A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,})\b"#, in: text) { match, ns in
            add("email", ns.substring(with: match.range(at: 1)))
        }

        extractRegex(#"\b(\d{1,2}:\d{2}(?::\d{2})?\s?(?:[AaPp]\.?[Mm]\.?)?)\b"#, in: text) { match, ns in
            add("time", ns.substring(with: match.range(at: 1)))
        }

        extractRegex(#"\b(\d+(?:\.\d+)?\s?%)"#, in: text) { match, ns in
            add("percent", ns.substring(with: match.range(at: 1)))
        }

        extractRegex(
            #"\b(\d+(?:\.\d+)?\s?(?:kg|g|mg|lb|oz|km|cm|mm|mi|ft|GB|MB|KB|TB|hrs?|hours?|mins?|minutes?|days?|weeks?|months?|years?))\b"#,
            in: text
        ) { match, ns in
            add("measurement", ns.substring(with: match.range(at: 1)))
        }

        let detectorTypes: NSTextCheckingResult.CheckingType = [.date, .phoneNumber, .link, .address]
        if let detector = try? NSDataDetector(types: detectorTypes.rawValue) {
            let ns = text as NSString
            let range = NSRange(location: 0, length: min(ns.length, 4000))
            let matches = detector.matches(in: text, options: [], range: range)
            for m in matches.prefix(24) {
                let raw = ns.substring(with: m.range)
                switch m.resultType {
                case .date: add("date", raw)
                case .phoneNumber: add("phone", m.phoneNumber ?? raw)
                case .link:
                    if let url = m.url {
                        if url.scheme == "mailto" {
                            add("email", raw)
                        } else {
                            add("url", url.absoluteString)
                        }
                    }
                case .address: add("address", raw)
                default: break
                }
            }
        }

        return Array(fields.prefix(32))
    }

    static func extractWithFridayAI(
        item: ClipItem,
        storage: ClipRingStorage,
        callHost: (JSON) -> JSON
    ) -> (description: String?, fields: [ClipDetailField], error: String?) {
        guard let text = ClipTransformRegistry.extractPlainText(item, storage: storage),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (nil, [], "No readable text to analyze.")
        }
        let clipped = String(text.prefix(4000))
        let systemPrompt = """
            You read copied clipboard content and extract every concrete reusable piece of data into one flat JSON object.
            Return valid JSON only with:
            - "description": one short sentence describing what the item is.
            - "fields": an array of objects {"key": "short_snake_case_name", "value": "exact literal value from content"}.
            Rules:
            - Name each key specifically for what the value is (invoice_number, total, due_date, vendor, email, phone, url, tracking_id, meeting_time, address, code_symbol, etc.).
            - Keep values exact as written in the content. Never invent values not present in the content.
            - Return up to 16 most useful fields.
            """
        let body: JSON = [
            "systemInstruction": ["parts": [["text": systemPrompt]]],
            "contents": [["role": "user", "parts": [["text": "Extract structured fields from this clipboard item:\n\n\(clipped)"]]]],
            "generationConfig": [
                "responseMimeType": "application/json",
                "thinkingConfig": ["thinkingLevel": "LOW"],
            ],
        ]
        let reply = callHost(["op": "generate", "body": body])
        if let err = reply["error"] as? String {
            return (nil, [], err)
        }
        let parts = (reply["turn"] as? JSON)?["parts"] as? [JSON] ?? []
        let raw = parts.filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined()
        return parseAIJSON(raw)
    }

    static func parseAIJSON(_ raw: String) -> (description: String?, fields: [ClipDetailField], error: String?) {
        guard let start = raw.firstIndex(of: "{"), let end = raw.lastIndex(of: "}"), start <= end,
              let obj = (try? JSONSerialization.jsonObject(with: Data(raw[start...end].utf8))) as? JSON else {
            return (nil, [], "Model did not return valid JSON.")
        }
        let desc = (obj["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var parsed: [ClipDetailField] = []
        if let arr = obj["fields"] as? [JSON] {
            for row in arr {
                guard let k = row["key"] as? String, !k.isEmpty else { continue }
                let v: String
                if let s = row["value"] as? String { v = s }
                else if let n = row["value"] as? NSNumber { v = n.stringValue }
                else { continue }
                if !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    parsed.append(ClipDetailField(key: k, value: v, source: "ai"))
                }
            }
        } else {
            for (k, v) in obj.sorted(by: { $0.key < $1.key }) where k != "description" && k != "keywords" {
                if let s = v as? String, !s.isEmpty {
                    parsed.append(ClipDetailField(key: k, value: s, source: "ai"))
                } else if let n = v as? NSNumber {
                    parsed.append(ClipDetailField(key: k, value: n.stringValue, source: "ai"))
                }
            }
        }
        return (desc, parsed, nil)
    }

    static func findSimilar(to target: ClipItem, in items: [ClipItem], limit: Int = 8) -> [ClipItem] {
        let targetTokens = tokenize(target.searchableText)
        let targetTags = Set(target.tags)
        var scored: [(ClipItem, Double)] = []

        for candidate in items where candidate.id != target.id {
            var score = 0.0
            let candTokens = tokenize(candidate.searchableText)
            if !targetTokens.isEmpty && !candTokens.isEmpty {
                let inter = targetTokens.intersection(candTokens).count
                let union = targetTokens.union(candTokens).count
                if union > 0 { score += (Double(inter) / Double(union)) * 0.72 }
            }
            let tagOverlap = targetTags.intersection(candidate.tags).count
            if tagOverlap > 0 {
                score += (Double(tagOverlap) / Double(max(1, targetTags.union(candidate.tags).count))) * 0.20
            }
            if let srcA = target.sourceBundleID, let srcB = candidate.sourceBundleID, srcA == srcB {
                score += 0.08
            }
            if score >= 0.14 {
                scored.append((candidate, score))
            }
        }

        return scored
            .sorted { a, b in
                if abs(a.1 - b.1) > 0.01 { return a.1 > b.1 }
                return a.0.timestamp > b.0.timestamp
            }
            .prefix(limit)
            .map(\.0)
    }

    private static func tokenize(_ text: String) -> Set<String> {
        let stop: Set<String> = ["the", "and", "for", "with", "that", "this", "from", "are", "was", "have", "your", "text", "file"]
        let words = text
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 && !stop.contains($0) }
        return Set(words)
    }

    private static func extractRegex(
        _ pattern: String,
        in text: String,
        handler: (NSTextCheckingResult, NSString) -> Void
    ) {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return }
        let ns = text as NSString
        let range = NSRange(location: 0, length: min(ns.length, 4000))
        for match in regex.matches(in: text, options: [], range: range).prefix(20) {
            handler(match, ns)
        }
    }
}
