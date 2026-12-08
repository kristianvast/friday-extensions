import AppKit
import CoreImage
import Foundation
import PDFKit
import Vision

enum TransformOutput {
    case text(String)
    case richText(plain: String, rtf: Data?, html: String?)
    case image(Data, ext: String)
    case files([URL])
    case status(String)
    case ungroup(String)
    case moveToCollection(String)
    case shareToCollection(String)
    case error(String)
}

struct ClipTransform {
    let id: String
    let icon: String
    let label: String
    let subtitle: String
    let group: String
    let run: () -> TransformOutput

    func toJSON() -> JSON {
        ["id": id, "icon": icon, "label": label, "subtitle": subtitle, "group": group]
    }
}

enum ClipTransformRegistry {
    static func transforms(
        for item: ClipItem,
        storage: ClipRingStorage,
        collections: [String],
        activeCollection: String?
    ) -> [ClipTransform] {
        var list: [ClipTransform] = []

        switch item.kind {
        case .text, .richText, .html:
            let text = item.text ?? ""
            if item.kind == .richText || item.kind == .html || item.rtfBase64 != nil || item.html != nil {
                list.append(ClipTransform(
                    id: "text.paste-plain",
                    icon: "doc.plaintext",
                    label: "Paste as Plain Text",
                    subtitle: "Strip formatting and styles",
                    group: "Paste",
                    run: { .text(text) }
                ))
                list.append(ClipTransform(
                    id: "text.paste-formatted",
                    icon: "doc.richtext",
                    label: "Paste with Formatting",
                    subtitle: "Keep original rich text / HTML",
                    group: "Paste",
                    run: {
                        let rtf = item.rtfBase64.flatMap { Data(base64Encoded: $0) }
                        return .richText(plain: text, rtf: rtf, html: item.html)
                    }
                ))
            }

            if let hex = item.detectedColorHex ?? ContentDetector.parseHexColor(text) {
                list.append(contentsOf: colorTransforms(hex: hex))
            }

            if item.tags.contains(.json) {
                list.append(ClipTransform(
                    id: "text.json-pretty",
                    icon: "curlybraces",
                    label: "Pretty Print JSON",
                    subtitle: "Format with indentation and sorted keys",
                    group: "JSON",
                    run: { formatJSON(text, pretty: true) }
                ))
                list.append(ClipTransform(
                    id: "text.json-minify",
                    icon: "curlybraces.square",
                    label: "Minify JSON",
                    subtitle: "Compact into one line",
                    group: "JSON",
                    run: { formatJSON(text, pretty: false) }
                ))
            }

            list.append(ClipTransform(
                id: "text.uppercase",
                icon: "textformat.size.larger",
                label: "UPPERCASE",
                subtitle: String(text.uppercased().prefix(48)),
                group: "Case",
                run: { .text(text.uppercased()) }
            ))
            list.append(ClipTransform(
                id: "text.lowercase",
                icon: "textformat.size.smaller",
                label: "lowercase",
                subtitle: String(text.lowercased().prefix(48)),
                group: "Case",
                run: { .text(text.lowercased()) }
            ))
            list.append(ClipTransform(
                id: "text.title-case",
                icon: "textformat",
                label: "Title Case",
                subtitle: String(text.capitalized.prefix(48)),
                group: "Case",
                run: { .text(text.capitalized) }
            ))
            list.append(ClipTransform(
                id: "text.camel-case",
                icon: "chevron.left.forwardslash.chevron.right",
                label: "camelCase",
                subtitle: String(toCamelCase(text).prefix(48)),
                group: "Case",
                run: { .text(toCamelCase(text)) }
            ))
            list.append(ClipTransform(
                id: "text.pascal-case",
                icon: "square.2.layers.3d",
                label: "PascalCase",
                subtitle: String(toPascalCase(text).prefix(48)),
                group: "Case",
                run: { .text(toPascalCase(text)) }
            ))
            list.append(ClipTransform(
                id: "text.snake-case",
                icon: "minus",
                label: "snake_case",
                subtitle: String(toDelimitedCase(text, sep: "_").prefix(48)),
                group: "Case",
                run: { .text(toDelimitedCase(text, sep: "_")) }
            ))
            list.append(ClipTransform(
                id: "text.kebab-case",
                icon: "minus",
                label: "kebab-case",
                subtitle: String(toDelimitedCase(text, sep: "-").prefix(48)),
                group: "Case",
                run: { .text(toDelimitedCase(text, sep: "-")) }
            ))

            if text.contains("\n") {
                list.append(ClipTransform(
                    id: "text.sort-lines",
                    icon: "arrow.up.arrow.down",
                    label: "Sort Lines A–Z",
                    subtitle: "Alphabetical line sort",
                    group: "Lines",
                    run: {
                        let lines = text.components(separatedBy: .newlines).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
                        return .text(lines.joined(separator: "\n"))
                    }
                ))
                list.append(ClipTransform(
                    id: "text.dedupe-lines",
                    icon: "line.3.horizontal.decrease",
                    label: "Dedupe Lines",
                    subtitle: "Keep first occurrence of each line",
                    group: "Lines",
                    run: {
                        var seen = Set<String>()
                        let out = text.components(separatedBy: .newlines).filter { seen.insert($0).inserted }
                        return .text(out.joined(separator: "\n"))
                    }
                ))
                list.append(ClipTransform(
                    id: "text.remove-blank-lines",
                    icon: "arrow.up.to.line.compact",
                    label: "Remove Blank Lines",
                    subtitle: "Drop empty lines",
                    group: "Lines",
                    run: {
                        let out = text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                        return .text(out.joined(separator: "\n"))
                    }
                ))
            }

            list.append(ClipTransform(
                id: "text.trim",
                icon: "scissors",
                label: "Trim Whitespace",
                subtitle: "Strip leading/trailing spaces",
                group: "Clean",
                run: { .text(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            ))
            list.append(ClipTransform(
                id: "text.base64-encode",
                icon: "lock.doc",
                label: "Base64 Encode",
                subtitle: "Encode UTF-8 text to Base64",
                group: "Encode",
                run: { .text(Data(text.utf8).base64EncodedString()) }
            ))
            if let decoded = decodeBase64UTF8(text) {
                list.append(ClipTransform(
                    id: "text.base64-decode",
                    icon: "lock.open",
                    label: "Base64 Decode",
                    subtitle: String(decoded.prefix(48)),
                    group: "Encode",
                    run: { .text(decoded) }
                ))
            }
            list.append(ClipTransform(
                id: "text.url-encode",
                icon: "link.badge.plus",
                label: "URL Encode",
                subtitle: "Percent-encode query value",
                group: "Encode",
                run: { .text(text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? text) }
            ))
            if let unescaped = text.removingPercentEncoding, unescaped != text {
                list.append(ClipTransform(
                    id: "text.url-decode",
                    icon: "link",
                    label: "URL Decode",
                    subtitle: String(unescaped.prefix(48)),
                    group: "Encode",
                    run: { .text(unescaped) }
                ))
            }
            if text.contains("<") && text.contains(">") {
                list.append(ClipTransform(
                    id: "text.strip-html",
                    icon: "chevron.left.forwardslash.chevron.right",
                    label: "Strip HTML Tags",
                    subtitle: "Plain text without markup",
                    group: "Clean",
                    run: { .text(stripHTML(text)) }
                ))
            }
            list.append(ClipTransform(
                id: "text.word-count",
                icon: "number",
                label: "Paste Word & Char Count",
                subtitle: wordCountSummary(text),
                group: "Info",
                run: { .text(wordCountSummary(text)) }
            ))

        case .image:
            list.append(ClipTransform(
                id: "image.ocr",
                icon: "doc.text.viewfinder",
                label: "Extract Text (OCR)",
                subtitle: "Recognize text using Vision",
                group: "Image",
                run: { extractImageOCR(item: item, storage: storage) }
            ))
            list.append(ClipTransform(
                id: "image.remove-background",
                icon: "person.crop.rectangle.badge.xmark",
                label: "Remove Background",
                subtitle: "Cut out subject with transparent PNG",
                group: "Image",
                run: { removeBackground(item: item, storage: storage) }
            ))
            list.append(ClipTransform(
                id: "image.reduce-size",
                icon: "arrow.down.right.and.arrow.up.left",
                label: "Reduce Image Size",
                subtitle: "Compressed JPEG copy (max 1440px)",
                group: "Image",
                run: { reduceImageSize(item: item, storage: storage) }
            ))
            list.append(ClipTransform(
                id: "image.info",
                icon: "info.circle",
                label: "Paste Image Info",
                subtitle: "Dimensions and byte size",
                group: "Image",
                run: { imageInfo(item: item, storage: storage) }
            ))

        case .svg:
            let svgText = item.text ?? (item.blobFile.flatMap { storage.readBlob($0) }.flatMap { String(data: $0, encoding: .utf8) } ?? "")
            list.append(ClipTransform(
                id: "svg.paste-source",
                icon: "chevron.left.forwardslash.chevron.right",
                label: "Paste SVG Markup",
                subtitle: "Raw SVG XML text",
                group: "SVG",
                run: { .text(svgText) }
            ))

        case .file, .files:
            let urls = item.filePaths.map { URL(fileURLWithPath: $0) }
            if let first = urls.first, first.pathExtension.lowercased() == "pdf" {
                list.append(ClipTransform(
                    id: "pdf.extract-all-text",
                    icon: "doc.text",
                    label: "Extract All Text",
                    subtitle: "Extract text from every PDF page",
                    group: "PDF",
                    run: { extractPDFText(url: first, firstPageOnly: false) }
                ))
                list.append(ClipTransform(
                    id: "pdf.first-page-text",
                    icon: "doc.text.below.ecg",
                    label: "Extract First Page Text",
                    subtitle: "Text from page 1 only",
                    group: "PDF",
                    run: { extractPDFText(url: first, firstPageOnly: true) }
                ))
                list.append(ClipTransform(
                    id: "pdf.pages-as-png",
                    icon: "photo.on.rectangle.angled",
                    label: "Pages as PNG Images",
                    subtitle: "Render pages to PNG files",
                    group: "PDF",
                    run: { renderPDFPagesAsPNG(url: first, storage: storage) }
                ))
                list.append(ClipTransform(
                    id: "pdf.info",
                    icon: "info.circle",
                    label: "Paste PDF Info",
                    subtitle: "Filename, page count, file size",
                    group: "PDF",
                    run: { pdfInfo(url: first) }
                ))
            }
            if let first = urls.first, ["png", "jpg", "jpeg", "webp", "heic", "tiff", "bmp"].contains(first.pathExtension.lowercased()) {
                list.append(ClipTransform(
                    id: "image.ocr",
                    icon: "doc.text.viewfinder",
                    label: "Extract Text (OCR)",
                    subtitle: "Recognize text from image file",
                    group: "Image",
                    run: { extractImageOCRFromURL(first) }
                ))
                list.append(ClipTransform(
                    id: "image.remove-background",
                    icon: "person.crop.rectangle.badge.xmark",
                    label: "Remove Background",
                    subtitle: "Cut out subject to PNG",
                    group: "Image",
                    run: { removeBackgroundFromURL(first) }
                ))
            }
            list.append(ClipTransform(
                id: "file.paste-paths",
                icon: "folder",
                label: "Paste File Path(s)",
                subtitle: urls.first?.path ?? "",
                group: "File",
                run: { .text(item.filePaths.joined(separator: "\n")) }
            ))
            if urls.count == 1, let first = urls.first {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: first.path, isDirectory: &isDir) {
                    if isDir.boolValue {
                        list.append(ClipTransform(
                            id: "file.flatten-folder",
                            icon: "square.stack.3d.up",
                            label: "Paste Individual Files",
                            subtitle: "Flatten files inside folder",
                            group: "File",
                            run: { flattenFolder(first) }
                        ))
                    } else {
                        list.append(ClipTransform(
                            id: "file.paste-contents",
                            icon: "doc.plaintext",
                            label: "Paste File Contents",
                            subtitle: "Read text contents of file",
                            group: "File",
                            run: {
                                guard let text = try? String(contentsOf: first, encoding: .utf8) else {
                                    return .error("Could not read file as UTF-8 text.")
                                }
                                return .text(text)
                            }
                        ))
                    }
                    list.append(ClipTransform(
                        id: "file.show-in-finder",
                        icon: "magnifyingglass",
                        label: "Show in Finder",
                        subtitle: first.lastPathComponent,
                        group: "File",
                        run: {
                            DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting([first]) }
                            return .status("Shown in Finder.")
                        }
                    ))
                }
            }

        case .group:
            list.append(ClipTransform(
                id: "group.paste-text",
                icon: "doc.text",
                label: "Paste Combined Text",
                subtitle: "Join all text items in group",
                group: "Group",
                run: {
                    let parts = item.groupChildren.compactMap { extractPlainText($0, storage: storage) }
                    return parts.isEmpty ? .error("No text items in group.") : .text(parts.joined(separator: "\n"))
                }
            ))
            if item.groupChildren.contains(where: { $0.kind == .image }) {
                list.append(ClipTransform(
                    id: "group.paste-images",
                    icon: "photo",
                    label: "Paste First Image",
                    subtitle: "Stage first image from group",
                    group: "Group",
                    run: {
                        guard let img = item.groupChildren.first(where: { $0.kind == .image }),
                              let blob = img.blobFile,
                              let data = storage.readBlob(blob) else { return .error("Image unavailable.") }
                        return .image(data, ext: URL(fileURLWithPath: blob).pathExtension)
                    }
                ))
            }
            if item.groupChildren.contains(where: { !$0.filePaths.isEmpty }) {
                list.append(ClipTransform(
                    id: "group.paste-files",
                    icon: "doc.on.doc",
                    label: "Paste Files Only",
                    subtitle: "Stage file URLs from group",
                    group: "Group",
                    run: {
                        let urls = item.groupChildren.flatMap(\.filePaths).map { URL(fileURLWithPath: $0) }
                        return urls.isEmpty ? .error("No files in group.") : .files(urls)
                    }
                ))
            }
            list.append(ClipTransform(
                id: "group.ungroup",
                icon: "square.stack.3d.up.slash.fill",
                label: "Ungroup",
                subtitle: "Split back into individual items",
                group: "Group",
                run: { .ungroup(item.id) }
            ))
        }

        for col in collections where col != activeCollection {
            if !item.collections.contains(col) {
                list.append(ClipTransform(
                    id: "collection.move.\(col)",
                    icon: "arrow.right.circle",
                    label: "Move to \(col)",
                    subtitle: "File under \(col)",
                    group: "Collections",
                    run: { .moveToCollection(col) }
                ))
                list.append(ClipTransform(
                    id: "collection.share.\(col)",
                    icon: "plus.circle",
                    label: "Also file in \(col)",
                    subtitle: "Keep here and add to \(col)",
                    group: "Collections",
                    run: { .shareToCollection(col) }
                ))
            }
        }

        return list
    }

    static func markedTransforms(for items: [ClipItem], storage: ClipRingStorage) -> [ClipTransform] {
        guard items.count >= 2 else { return [] }
        var list: [ClipTransform] = []

        let texts = items.compactMap { extractPlainText($0, storage: storage) }
        if !texts.isEmpty {
            list.append(ClipTransform(
                id: "marked.merge-lines",
                icon: "text.alignleft",
                label: "Merge as One Text",
                subtitle: "\(items.count) items, one per line",
                group: "Multi-Paste",
                run: { .text(texts.joined(separator: "\n")) }
            ))
            list.append(ClipTransform(
                id: "marked.numbered-list",
                icon: "list.number",
                label: "Paste as Numbered List",
                subtitle: "1. … 2. … (\(texts.count) items)",
                group: "Multi-Paste",
                run: { .text(texts.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")) }
            ))
            list.append(ClipTransform(
                id: "marked.bulleted-list",
                icon: "list.bullet",
                label: "Paste as Bulleted List",
                subtitle: "• … (\(texts.count) items)",
                group: "Multi-Paste",
                run: { .text(texts.map { "- \($0)" }.joined(separator: "\n")) }
            ))
            list.append(ClipTransform(
                id: "marked.json-array",
                icon: "curlybraces.square",
                label: "Paste as JSON Array",
                subtitle: "[\"…\", \"…\"] — \(texts.count) items",
                group: "Multi-Paste",
                run: {
                    guard let data = try? JSONSerialization.data(withJSONObject: texts, options: [.prettyPrinted]),
                          let str = String(data: data, encoding: .utf8) else { return .error("JSON encoding failed.") }
                    return .text(str)
                }
            ))
            list.append(ClipTransform(
                id: "marked.dedupe-merge",
                icon: "line.3.horizontal.decrease",
                label: "Merge + Dedupe Lines",
                subtitle: "Drop duplicate lines across items",
                group: "Multi-Paste",
                run: {
                    var seen = Set<String>()
                    let lines = texts.flatMap { $0.components(separatedBy: .newlines) }.filter { seen.insert($0).inserted }
                    return .text(lines.joined(separator: "\n"))
                }
            ))
            list.append(ClipTransform(
                id: "marked.quote-join",
                icon: "quote.closing",
                label: "Quote + Comma Join",
                subtitle: "'a', 'b', 'c' — SQL IN (…) style",
                group: "Multi-Paste",
                run: {
                    let quoted = texts.map { "'\($0.replacingOccurrences(of: "'", with: "''"))'" }
                    return .text(quoted.joined(separator: ", "))
                }
            ))
        }

        let images = items.compactMap { loadNSImage($0, storage: storage) }
        if images.count >= 2 {
            list.append(ClipTransform(
                id: "marked.stitch-vertical",
                icon: "rectangle.split.1x2",
                label: "Stitch Vertically",
                subtitle: "One tall image from \(images.count) images",
                group: "Images",
                run: { stitchImages(images, vertical: true) }
            ))
            list.append(ClipTransform(
                id: "marked.stitch-horizontal",
                icon: "rectangle.split.2x1",
                label: "Stitch Horizontally",
                subtitle: "One wide image from \(images.count) images",
                group: "Images",
                run: { stitchImages(images, vertical: false) }
            ))
            list.append(ClipTransform(
                id: "marked.images-to-pdf",
                icon: "doc.richtext",
                label: "Combine into One PDF",
                subtitle: "\(images.count) pages in mark order",
                group: "Images",
                run: { combineImagesToPDF(images, storage: storage) }
            ))
            list.append(ClipTransform(
                id: "marked.ocr-all",
                icon: "doc.text.viewfinder",
                label: "OCR All → One Text",
                subtitle: "Extract text from all \(images.count) images",
                group: "Images",
                run: { ocrMultipleImages(images) }
            ))
        }

        let pdfURLs = items.flatMap(\.filePaths).map { URL(fileURLWithPath: $0) }.filter { $0.pathExtension.lowercased() == "pdf" }
        if pdfURLs.count >= 2 {
            list.append(ClipTransform(
                id: "marked.merge-pdfs",
                icon: "doc.on.doc",
                label: "Merge into One PDF",
                subtitle: "\(pdfURLs.count) PDFs in mark order",
                group: "PDFs",
                run: { mergePDFs(pdfURLs, storage: storage) }
            ))
            list.append(ClipTransform(
                id: "marked.pdf-text-all",
                icon: "doc.text",
                label: "Extract Text from All PDFs",
                subtitle: "\(pdfURLs.count) PDFs with headers",
                group: "PDFs",
                run: {
                    let blocks: [String] = pdfURLs.compactMap { url in
                        guard let doc = PDFDocument(url: url), let t = doc.string, !t.isEmpty else { return nil }
                        return "--- \(url.lastPathComponent) ---\n\(t)"
                    }
                    return blocks.isEmpty ? .error("No text found in PDFs.") : .text(blocks.joined(separator: "\n\n"))
                }
            ))
        }

        let fileURLs = items.flatMap(\.filePaths).map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        if fileURLs.count >= 2 {
            list.append(ClipTransform(
                id: "marked.paste-paths",
                icon: "folder",
                label: "Paste File Paths",
                subtitle: "\(fileURLs.count) paths, one per line",
                group: "Files",
                run: { .text(fileURLs.map(\.path).joined(separator: "\n")) }
            ))
            list.append(ClipTransform(
                id: "marked.zip-files",
                icon: "archivebox",
                label: "Zip Marked Files",
                subtitle: "Create a single ZIP archive",
                group: "Files",
                run: { zipFiles(fileURLs, storage: storage) }
            ))
        }

        return list
    }

    static func extractPlainText(_ item: ClipItem, storage: ClipRingStorage) -> String? {
        if let t = item.text, !t.isEmpty { return t }
        if let ocr = item.ocrText, !ocr.isEmpty { return ocr }
        if !item.filePaths.isEmpty { return item.filePaths.joined(separator: "\n") }
        if item.kind == .group {
            let joined = item.groupChildren.compactMap { extractPlainText($0, storage: storage) }.joined(separator: "\n")
            return joined.isEmpty ? nil : joined
        }
        return nil
    }

    private static func colorTransforms(hex: String) -> [ClipTransform] {
        guard let rgb = hexToRGB(hex) else { return [] }
        let r255 = Int((rgb.r * 255).rounded())
        let g255 = Int((rgb.g * 255).rounded())
        let b255 = Int((rgb.b * 255).rounded())
        let hsl = rgbToHSL(r: rgb.r, g: rgb.g, b: rgb.b)
        let rgbStr = "rgb(\(r255), \(g255), \(b255))"
        let hslStr = "hsl(\(Int(hsl.h.rounded())), \(Int((hsl.s * 100).rounded()))%, \(Int((hsl.l * 100).rounded()))%)"
        let swiftStr = String(format: "Color(red: %.3f, green: %.3f, blue: %.3f)", rgb.r, rgb.g, rgb.b)
        let invHex = String(format: "#%02X%02X%02X", 255 - r255, 255 - g255, 255 - b255)
        return [
            ClipTransform(id: "color.rgb", icon: "paintpalette", label: "Convert to RGB", subtitle: rgbStr, group: "Color", run: { .text(rgbStr) }),
            ClipTransform(id: "color.hsl", icon: "slider.horizontal.3", label: "Convert to HSL", subtitle: hslStr, group: "Color", run: { .text(hslStr) }),
            ClipTransform(id: "color.swiftui", icon: "swift", label: "SwiftUI Color", subtitle: swiftStr, group: "Color", run: { .text(swiftStr) }),
            ClipTransform(id: "color.invert", icon: "circle.lefthalf.filled", label: "Invert Color", subtitle: invHex, group: "Color", run: { .text(invHex) }),
        ]
    }

    static func hexToRGB(_ hex: String) -> (r: Double, g: Double, b: Double, a: Double)? {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        guard Scanner(string: cleaned).scanHexInt64(&value) else { return nil }
        switch cleaned.count {
        case 6:
            return (
                Double((value >> 16) & 0xFF) / 255.0,
                Double((value >> 8) & 0xFF) / 255.0,
                Double(value & 0xFF) / 255.0,
                1.0
            )
        case 8:
            return (
                Double((value >> 24) & 0xFF) / 255.0,
                Double((value >> 16) & 0xFF) / 255.0,
                Double((value >> 8) & 0xFF) / 255.0,
                Double(value & 0xFF) / 255.0
            )
        default:
            return nil
        }
    }

    private static func rgbToHSL(r: Double, g: Double, b: Double) -> (h: Double, s: Double, l: Double) {
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let l = (maxC + minC) / 2.0
        guard maxC != minC else { return (0, 0, l) }
        let d = maxC - minC
        let s = l > 0.5 ? d / (2.0 - maxC - minC) : d / (maxC + minC)
        var h: Double
        if maxC == r { h = (g - b) / d + (g < b ? 6 : 0) }
        else if maxC == g { h = (b - r) / d + 2 }
        else { h = (r - g) / d + 4 }
        h *= 60
        return (h, s, l)
    }

    private static func formatJSON(_ raw: String, pretty: Bool) -> TransformOutput {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) else {
            return .error("Not valid JSON.")
        }
        let opts: JSONSerialization.WritingOptions = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        guard let out = try? JSONSerialization.data(withJSONObject: obj, options: opts),
              let str = String(data: out, encoding: .utf8) else {
            return .error("Could not format JSON.")
        }
        return .text(str)
    }

    private static func splitWords(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        for ch in text {
            if ch.isLetter || ch.isNumber {
                if ch.isUppercase, let last = current.last, last.isLowercase {
                    words.append(current)
                    current = String(ch)
                } else {
                    current.append(ch)
                }
            } else if !current.isEmpty {
                words.append(current)
                current = ""
            }
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    private static func toCamelCase(_ text: String) -> String {
        let words = splitWords(text)
        guard let first = words.first else { return text }
        return first.lowercased() + words.dropFirst().map { $0.capitalized }.joined()
    }

    private static func toPascalCase(_ text: String) -> String {
        splitWords(text).map { $0.capitalized }.joined()
    }

    private static func toDelimitedCase(_ text: String, sep: String) -> String {
        splitWords(text).map { $0.lowercased() }.joined(separator: sep)
    }

    private static func decodeBase64UTF8(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4, trimmed.count % 4 == 0,
              let data = Data(base64Encoded: trimmed),
              let str = String(data: data, encoding: .utf8),
              !str.isEmpty,
              str.unicodeScalars.allSatisfy({ $0.value >= 9 }) else { return nil }
        return str
    }

    private static func stripHTML(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: #"<script[\s\S]*?</script>"#, with: "", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"<style[\s\S]*?</style>"#, with: "", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"</(p|div|br|li|tr|h[1-6])[^>]*>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func wordCountSummary(_ text: String) -> String {
        let words = text.split { $0.isWhitespace || $0.isNewline }.count
        let lines = text.isEmpty ? 0 : text.components(separatedBy: .newlines).count
        return "\(words) words · \(text.count) chars · \(lines) lines"
    }

    static func loadNSImage(_ item: ClipItem, storage: ClipRingStorage) -> NSImage? {
        if let blob = item.blobFile, let data = storage.readBlob(blob) {
            return NSImage(data: data)
        }
        if let path = item.filePaths.first {
            return NSImage(contentsOfFile: path)
        }
        return nil
    }

    static func recognizeText(cgImage: CGImage) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return joined.isEmpty ? nil : joined
        } catch {
            return nil
        }
    }

    private static func extractImageOCR(item: ClipItem, storage: ClipRingStorage) -> TransformOutput {
        guard let image = loadNSImage(item, storage: storage),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return .error("Could not decode image.")
        }
        guard let text = recognizeText(cgImage: cg) else {
            return .error("No text found in image.")
        }
        return .text(text)
    }

    private static func extractImageOCRFromURL(_ url: URL) -> TransformOutput {
        guard let image = NSImage(contentsOf: url),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return .error("Could not decode image file.")
        }
        guard let text = recognizeText(cgImage: cg) else {
            return .error("No text found in image.")
        }
        return .text(text)
    }

    private static func removeBackground(item: ClipItem, storage: ClipRingStorage) -> TransformOutput {
        guard let image = loadNSImage(item, storage: storage),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return .error("Could not decode image.")
        }
        return removeBackgroundCG(cg)
    }

    private static func removeBackgroundFromURL(_ url: URL) -> TransformOutput {
        guard let image = NSImage(contentsOf: url),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return .error("Could not decode image file.")
        }
        return removeBackgroundCG(cg)
    }

    private static func removeBackgroundCG(_ cg: CGImage) -> TransformOutput {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try handler.perform([request])
            guard let obs = request.results?.first else {
                return .error("Could not find a clear subject to cut out.")
            }
            let pixelBuf = try obs.generateMaskedImage(ofInstances: obs.allInstances, from: handler, croppedToInstancesExtent: false)
            let ci = CIImage(cvPixelBuffer: pixelBuf)
            let ctx = CIContext()
            guard let outCG = ctx.createCGImage(ci, from: ci.extent) else {
                return .error("Could not render cutout image.")
            }
            let rep = NSBitmapImageRep(cgImage: outCG)
            guard let png = rep.representation(using: .png, properties: [:]) else {
                return .error("Could not encode PNG.")
            }
            return .image(png, ext: "png")
        } catch {
            return .error("Background removal failed: \(error.localizedDescription)")
        }
    }

    private static func reduceImageSize(item: ClipItem, storage: ClipRingStorage) -> TransformOutput {
        guard let image = loadNSImage(item, storage: storage) else {
            return .error("Could not decode image.")
        }
        let maxDim: CGFloat = 1440
        let size = image.size
        let scale = min(1.0, maxDim / max(1, max(size.width, size.height)))
        let target = NSSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: max(1, Int(target.width)),
            pixelsHigh: max(1, Int(target.height)),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return .error("Could not resize image.") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: target))
        NSGraphicsContext.restoreGraphicsState()
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else {
            return .error("Could not encode reduced JPEG.")
        }
        return .image(jpeg, ext: "jpg")
    }

    private static func imageInfo(item: ClipItem, storage: ClipRingStorage) -> TransformOutput {
        guard let image = loadNSImage(item, storage: storage) else {
            return .error("Image unavailable.")
        }
        let bytes = item.blobFile.flatMap { storage.readBlob($0)?.count } ?? 0
        let kb = String(format: "%.1f KB", Double(bytes) / 1024.0)
        return .text("\(Int(image.size.width))×\(Int(image.size.height)) px · \(kb)")
    }

    private static func extractPDFText(url: URL, firstPageOnly: Bool) -> TransformOutput {
        guard let doc = PDFDocument(url: url), doc.pageCount > 0 else {
            return .error("Could not open PDF.")
        }
        let text: String?
        if firstPageOnly {
            text = doc.page(at: 0)?.string
        } else {
            text = doc.string
        }
        let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? .error("No text found in PDF.") : .text(trimmed)
    }

    private static func renderPDFPagesAsPNG(url: URL, storage: ClipRingStorage) -> TransformOutput {
        guard let doc = PDFDocument(url: url), doc.pageCount > 0 else {
            return .error("Could not open PDF.")
        }
        storage.ensureDirs()
        let outDir = storage.convertedDir.appendingPathComponent("pdf-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        var outputs: [URL] = []
        let limit = min(doc.pageCount, 20)
        for idx in 0..<limit {
            guard let page = doc.page(at: idx) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            let img = page.thumbnail(of: NSSize(width: min(1600, bounds.width * 2), height: min(2200, bounds.height * 2)), for: .mediaBox)
            guard let tiff = img.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { continue }
            let fileURL = outDir.appendingPathComponent("page-\(idx + 1).png")
            if (try? png.write(to: fileURL)) != nil { outputs.append(fileURL) }
        }
        return outputs.isEmpty ? .error("Could not render PDF pages.") : .files(outputs)
    }

    private static func pdfInfo(url: URL) -> TransformOutput {
        guard let doc = PDFDocument(url: url) else { return .error("Could not open PDF.") }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let bytes = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        let kb = String(format: "%.1f KB", Double(bytes) / 1024.0)
        return .text("\(url.lastPathComponent) · \(doc.pageCount) pages · \(kb)")
    }

    private static func flattenFolder(_ url: URL) -> TransformOutput {
        guard let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else {
            return .error("Could not read folder.")
        }
        var found: [URL] = []
        for case let file as URL in en {
            if (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                found.append(file)
                if found.count >= 200 { break }
            }
        }
        return found.isEmpty ? .error("No files found inside folder.") : .files(found)
    }

    private static func stitchImages(_ images: [NSImage], vertical: Bool) -> TransformOutput {
        let totalW: CGFloat
        let totalH: CGFloat
        if vertical {
            totalW = images.map(\.size.width).max() ?? 1
            totalH = images.map(\.size.height).reduce(0, +)
        } else {
            totalW = images.map(\.size.width).reduce(0, +)
            totalH = images.map(\.size.height).max() ?? 1
        }
        guard totalW > 0, totalH > 0,
              let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(totalW),
                pixelsHigh: Int(totalH),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
              ) else { return .error("Could not allocate stitched image.") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        var cursor: CGFloat = vertical ? totalH : 0
        for img in images {
            if vertical {
                cursor -= img.size.height
                img.draw(in: NSRect(x: 0, y: cursor, width: img.size.width, height: img.size.height))
            } else {
                img.draw(in: NSRect(x: cursor, y: 0, width: img.size.width, height: img.size.height))
                cursor += img.size.width
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else {
            return .error("Could not encode stitched PNG.")
        }
        return .image(png, ext: "png")
    }

    private static func combineImagesToPDF(_ images: [NSImage], storage: ClipRingStorage) -> TransformOutput {
        let pdf = PDFDocument()
        for (i, img) in images.enumerated() {
            if let page = PDFPage(image: img) { pdf.insert(page, at: i) }
        }
        storage.ensureDirs()
        let out = storage.convertedDir.appendingPathComponent("combined-\(UUID().uuidString.prefix(8)).pdf")
        guard pdf.write(to: out) else { return .error("Could not write combined PDF.") }
        return .files([out])
    }

    private static func mergePDFs(_ urls: [URL], storage: ClipRingStorage) -> TransformOutput {
        let outDoc = PDFDocument()
        for url in urls {
            guard let doc = PDFDocument(url: url) else { continue }
            for idx in 0..<doc.pageCount {
                if let page = doc.page(at: idx) { outDoc.insert(page, at: outDoc.pageCount) }
            }
        }
        guard outDoc.pageCount > 0 else { return .error("Could not merge PDFs.") }
        storage.ensureDirs()
        let out = storage.convertedDir.appendingPathComponent("merged-\(UUID().uuidString.prefix(8)).pdf")
        guard outDoc.write(to: out) else { return .error("Could not write merged PDF.") }
        return .files([out])
    }

    private static func ocrMultipleImages(_ images: [NSImage]) -> TransformOutput {
        var parts: [String] = []
        for img in images {
            guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let text = recognizeText(cgImage: cg) else { continue }
            parts.append(text)
        }
        return parts.isEmpty ? .error("No text found in any image.") : .text(parts.joined(separator: "\n\n"))
    }

    private static func zipFiles(_ urls: [URL], storage: ClipRingStorage) -> TransformOutput {
        storage.ensureDirs()
        let staging = storage.convertedDir.appendingPathComponent("zip-stage-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let zipURL = storage.convertedDir.appendingPathComponent("clip-ring-\(UUID().uuidString.prefix(8)).zip")
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        for u in urls {
            let dest = staging.appendingPathComponent(u.lastPathComponent)
            try? FileManager.default.copyItem(at: u, to: dest)
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-c", "-k", staging.path, zipURL.path]
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return .error("Could not create ZIP archive.") }
            return .files([zipURL])
        } catch {
            return .error("Could not run ditto: \(error.localizedDescription)")
        }
    }
}
