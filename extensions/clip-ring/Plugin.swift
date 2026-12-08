import Foundation

public typealias HostCallback = @convention(c) (UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

private let hostLock = NSLock()
nonisolated(unsafe) private var hostCallback: HostCallback?

private let clipRingInstructions = "When the user asks about their clipboard history, copied text/links/images/files, clipboard collections, pinned clips, floating Reference windows, extracting fields from something they copied, transforming or pasting a previous clipboard item, or configuring Clip Ring (Cmd+V ring, sounds, hints, screenshot auto-copy, excluded apps), call the clip_ring_* tools. Use clip_ring_history to search or list copied items, clip_ring_details to extract fields from a copied item, clip_ring_paste to stage, transform, or paste an item or field, clip_ring_manage to pin, group, delete, promote, switch collections, or open the ring/Reference panel, clip_ring_configure for settings, and clip_ring_status to inspect current state."

@_cdecl("friday_plugin_host")
public func fridayPluginHost(_ callback: @escaping HostCallback) {
    hostLock.withLock { hostCallback = callback }
    ClipRingController.shared.callHost = { request in
        callFridayHost(request)
    }
}

private func callFridayHost(_ request: JSON) -> JSON {
    guard let callback = hostLock.withLock({ hostCallback }),
          let data = try? JSONSerialization.data(withJSONObject: request),
          let reply = String(decoding: data, as: UTF8.self).withCString({ callback($0) }) else {
        return ["error": "Friday host is not connected."]
    }
    defer { free(reply) }
    return (try? JSONSerialization.jsonObject(with: Data(String(cString: reply).utf8))) as? JSON ?? [:]
}

private func describeReply() -> JSON {
    [
        "instructions": clipRingInstructions,
        "uses": ["model"],
        "tools": [
            [
                "name": "clip_ring_status",
                "description": "Inspect Clip Ring state: enabled flag, Accessibility permission, active Cmd+V event tap, item counts, collections, pinned count, active Reference windows, recent previews, and settings.",
                "parameters": ["type": "object", "properties": [:]],
            ],
            [
                "name": "clip_ring_history",
                "description": "Search, filter, or list items in the clipboard ring by text query, content tag (text, code, url, color, json, image, pdf, file, group, email, phone, markdown, latex, table), collection, or pinned status.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Optional text search query."],
                        "collection": ["type": "string", "description": "Collection name or 'All'."],
                        "tag": ["type": "string", "description": "Content tag filter such as code, url, color, json, image, pdf, file, group."],
                        "pinned_only": ["type": "boolean", "description": "Return only pinned items."],
                        "limit": ["type": "integer", "description": "Maximum number of items to return (1–100, default 20)."],
                    ],
                ],
            ],
            [
                "name": "clip_ring_paste",
                "description": "Stage or paste a clipboard ring item, apply a contextual transform (e.g. text.uppercase, text.json-pretty, text.base64-encode, color.rgb, image.ocr, image.remove-background, pdf.extract-all-text, marked.json-array, marked.quote-join), paste a single extracted detail field, or list available transforms.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "item_id": ["type": "string", "description": "Target clipboard item ID."],
                        "index": ["type": "integer", "description": "0-based index in the active ring view."],
                        "item_ids": ["type": "array", "items": ["type": "string"], "description": "Multiple item IDs for multi-paste or marked transforms."],
                        "transform": ["type": "string", "description": "Transform ID to apply before pasting."],
                        "detail_field": ["type": "string", "description": "Extracted field key to paste on its own."],
                        "list_transforms": ["type": "boolean", "description": "Return the list of available transforms for this item without pasting."],
                        "stage_only": ["type": "boolean", "description": "Copy to clipboard without posting synthetic Cmd+V."],
                    ],
                ],
            ],
            [
                "name": "clip_ring_manage",
                "description": "Manage clipboard items, groups, collections (1-9), Reference floating windows, similar items, or the ring popup.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "action": [
                            "type": "string",
                            "description": "Action: pin, unpin, toggle_pin, promote, delete, group, ungroup, create_collection, rename_collection, delete_collection, switch_collection, remember_forever, move_to_collection, share_to_collection, similar, reference_add, reference_close, open_ring, close_ring, clear_history, add_item, key_action.",
                        ],
                        "item_id": ["type": "string", "description": "Target item ID."],
                        "index": ["type": "integer", "description": "Target 0-based index."],
                        "item_ids": ["type": "array", "items": ["type": "string"], "description": "Item IDs for grouping."],
                        "name": ["type": "string", "description": "Collection name."],
                        "old_name": ["type": "string", "description": "Existing collection name when renaming."],
                        "new_name": ["type": "string", "description": "New collection name when renaming."],
                        "number": ["type": "integer", "description": "Collection slot 1-9 (1 = All, 2-9 = collections)."],
                        "keep_pinned": ["type": "boolean", "description": "Keep pinned items when clearing history."],
                        "pinned": ["type": "boolean", "description": "Pin the ring popup open when using open_ring."],
                    ],
                    "required": ["action"],
                ],
            ],
            [
                "name": "clip_ring_details",
                "description": "Extract structured key-value fields from a copied clipboard item using instant local detection (prices, dates, emails, phones, addresses, invoice/reference IDs, JSON, labeled lines) plus optional Friday AI structuring.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "item_id": ["type": "string", "description": "Target clipboard item ID."],
                        "index": ["type": "integer", "description": "0-based index in the active ring view."],
                        "use_ai": ["type": "boolean", "description": "Allow Friday AI structuring fallback when instant extraction finds few fields."],
                        "force_ai": ["type": "boolean", "description": "Always run Friday AI extraction in addition to instant extraction."],
                    ],
                ],
            ],
            [
                "name": "clip_ring_configure",
                "description": "Configure Clip Ring settings: enable/disable, ring limit, unlimited ring, interaction sounds, popup hints, screenshot auto-capture, plain-text paste default, open delay, auto-dismiss, Reference app affinity, AI Details, excluded apps, or open Accessibility settings.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "enabled": ["type": "boolean", "description": "Enable or disable Clip Ring."],
                        "ring_limit": ["type": "integer", "description": "Maximum non-pinned items kept in ring (10-2000)."],
                        "unlimited_ring": ["type": "boolean", "description": "Keep unlimited items in the ring."],
                        "interaction_sounds": ["type": "boolean", "description": "Play subtle audio tones for ring gestures."],
                        "show_hints": ["type": "boolean", "description": "Show keyboard hint strip inside the ring popup."],
                        "screenshot_capture": ["type": "boolean", "description": "Automatically add new macOS screenshots to the clipboard ring."],
                        "paste_plain_default": ["type": "boolean", "description": "Paste rich text as plain text by default."],
                        "capture_rich_text": ["type": "boolean", "description": "Capture RTF and HTML alongside plain text."],
                        "capture_files": ["type": "boolean", "description": "Capture copied Finder files and folders."],
                        "show_color_swatches": ["type": "boolean", "description": "Display color swatches next to hex colors."],
                        "advance_after_mark": ["type": "boolean", "description": "Advance to the next item after holding V to mark."],
                        "open_delay_ms": ["type": "integer", "description": "Hold delay in milliseconds before Cmd+V opens the ring (0-600)."],
                        "auto_dismiss_seconds": ["type": "integer", "description": "Auto-dismiss idle popup after N seconds (0 disables)."],
                        "reference_app_affinity": ["type": "boolean", "description": "Auto-surface floating Reference panels when returning to their source app."],
                        "ai_details_enabled": ["type": "boolean", "description": "Allow Friday AI structuring for Details (D) extraction."],
                        "excluded_apps": ["type": "array", "items": ["type": "string"], "description": "Bundle IDs whose copies are never captured."],
                        "paste_blocked_apps": ["type": "array", "items": ["type": "string"], "description": "Bundle IDs where Cmd+V passes through untouched."],
                        "open_accessibility_settings": ["type": "boolean", "description": "Open macOS Accessibility settings."],
                    ],
                ],
            ],
        ],
    ]
}

@_cdecl("friday_plugin")
public func fridayPlugin(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let input = (try? JSONSerialization.jsonObject(with: Data(String(cString: request).utf8))) as? JSON ?? [:]
    let args = input["arguments"] as? JSON ?? [:]
    let reply: JSON

    switch input["op"] as? String {
    case "describe":
        reply = describeReply()
    case "load":
        reply = ClipRingController.shared.load()
    case "unload":
        reply = ClipRingController.shared.unload()
    case "stop":
        reply = ClipRingController.shared.stop()
    case "settings":
        reply = ClipRingController.shared.settingsReply()
    case "set":
        let key = input["key"] as? String ?? ""
        reply = ClipRingController.shared.setSetting(key: key, value: input["value"])
    case "call":
        switch input["tool"] as? String {
        case "clip_ring_status":
            reply = ClipRingController.shared.status()
        case "clip_ring_history":
            reply = ClipRingController.shared.historyTool(args)
        case "clip_ring_paste":
            reply = ClipRingController.shared.pasteTool(args)
        case "clip_ring_manage":
            reply = ClipRingController.shared.manageTool(args)
        case "clip_ring_details":
            reply = ClipRingController.shared.detailsTool(args)
        case "clip_ring_configure":
            reply = ClipRingController.shared.configureTool(args)
        default:
            reply = ["error": "Unknown clip-ring tool '\(input["tool"] as? String ?? "")'."]
        }
    default:
        reply = [:]
    }

    let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}
