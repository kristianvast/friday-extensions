import AppKit
import ApplicationServices
import Carbon
import Foundation

final class ClipRingController: @unchecked Sendable {
    static let shared = ClipRingController()

    private let lock = NSLock()
    private let storage = ClipRingStorage()
    private let tones = ClipRingToneEngine()
    private let screenshotWatcher = ScreenshotFolderWatcher()
    private var payload: ClipStorePayload
    private var settings: ClipSettings
    private var loaded = false

    private var isRingOpen = false
    private var isPinnedOpen = false
    private var selectedIndex = 0
    private var markedIDs: [String] = []
    private var tagFilter: ClipTag? = nil
    private var isSearchActive = false
    private var searchQuery = ""
    private var sideStage: SidePanelStage = .none
    private var lastBackContext: SmartBackContext = .mainList
    private var activeTransforms: [ClipTransform] = []
    private var transformIndex = 0
    private var activeDetails: [ClipDetailField] = []
    private var detailIndex = 0
    private var markedDetailIndices: [Int] = []
    private var detailsAnalyzingAI = false
    private var activeSimilar: [ClipItem] = []
    private var similarIndex = 0
    private var referenceItems: [ClipItem] = []
    private var referenceIndex = 0
    private var referenceOwners: [String: String] = [:]
    private var statusLine = ""

    private var lastChangeCount: Int = NSPasteboard.general.changeCount
    private var isSimulatingPaste = false
    private var pollTimer: Timer?
    private var autoDismissTimer: Timer?
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var appActivationObserver: NSObjectProtocol?

    private var cmdIsDown = false
    private var pendingFirstOpenWork: DispatchWorkItem?
    private var pendingFirstOpen = false
    private var vHoldWork: DispatchWorkItem?
    private var vHoldFired = false
    private var pHoldWork: DispatchWorkItem?
    private var pHoldFired = false
    private var xHoldWork: DispatchWorkItem?
    private var xHoldFired = false
    private var dHoldWork: DispatchWorkItem?
    private var dHoldFired = false
    private var lastSpaceTapAt: TimeInterval = 0

    @MainActor private var windowManager: ClipRingWindowManager?
    var callHost: (JSON) -> JSON = { _ in ["error": "Friday is not connected."] }

    private var isHeadless: Bool {
        if ProcessInfo.processInfo.environment["FRIDAY_CLIP_RING_HEADLESS"] == "1" { return true }
        return NSApp == nil
    }

    private static let tagCycleOrder: [ClipTag?] = [nil, .text, .code, .url, .color, .image, .pdf, .file, .group]
    private static let maxPinnedItems = 5
    private static let maxCollections = 8

    private init() {
        self.payload = storage.loadPayload()
        self.settings = storage.loadSettings()
    }

    func load() -> JSON {
        lock.lock()
        loaded = true
        let cfg = settings
        lock.unlock()

        if !isHeadless {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.ensureWindowManager()
                    self?.startPollingLocked()
                    self?.startEventTapIfPermitted()
                    self?.installAppActivationObserver()
                }
            }
        }
        syncScreenshotWatcher(enabled: cfg.enabled && cfg.screenshotCapture)
        return status()
    }

    func unload() -> JSON {
        lock.lock()
        loaded = false
        isRingOpen = false
        isPinnedOpen = false
        sideStage = .none
        markedIDs.removeAll()
        pendingFirstOpenWork?.cancel()
        pendingFirstOpen = false
        cancelHoldTimersLocked()
        let currentPayload = payload
        let currentSettings = settings
        lock.unlock()

        storage.savePayload(currentPayload)
        storage.saveSettings(currentSettings)
        screenshotWatcher.stop()
        tones.stop()

        if !isHeadless {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.stopPolling()
                    self?.stopEventTap()
                    self?.removeAppActivationObserver()
                    self?.windowManager?.teardown()
                    self?.windowManager = nil
                }
            }
        }
        return [:]
    }

    func stop() -> JSON {
        dismissRing(playTone: false)
        return [:]
    }

    static var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted()
    }

    static func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        DispatchQueue.main.async { NSWorkspace.shared.open(url) }
    }

    func status() -> JSON {
        lock.lock()
        defer { lock.unlock() }
        let visible = filteredItemsLocked()
        return [
            "ok": true,
            "loaded": loaded,
            "enabled": settings.enabled,
            "accessibility": Self.hasAccessibilityPermission,
            "event_tap_active": eventTap != nil,
            "ring_open": isRingOpen,
            "pinned_open": isPinnedOpen,
            "side_stage": sideStage.rawValue,
            "selected_index": selectedIndex,
            "marked_count": markedIDs.count,
            "total_items": payload.items.count,
            "visible_items": visible.count,
            "pinned_count": payload.items.filter(\.isPinned).count,
            "collections": payload.collections,
            "active_collection": payload.activeCollection ?? "All",
            "remember_forever": payload.rememberForeverCollections,
            "tag_filter": tagFilter?.rawValue ?? "all",
            "search_active": isSearchActive,
            "search_query": searchQuery,
            "reference_count": referenceItems.count,
            "reference_index": referenceIndex,
            "last_back_context": lastBackContext.rawValue,
            "settings": settings.toJSON(),
            "recent": Array(visible.prefix(8)).enumerated().map { $0.element.toSummaryJSON(index: $0.offset) },
            "storage_dir": storage.baseDir.path,
        ]
    }

    func historyTool(_ args: JSON) -> JSON {
        lock.lock()
        defer { lock.unlock() }

        let query = ((args["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let collectionArg = args["collection"] as? String
        let tagArg = (args["tag"] as? String).flatMap { ClipTag(rawValue: $0.lowercased()) }
        let pinnedOnly = (args["pinned_only"] as? Bool) ?? false
        let limit = max(1, min(100, (args["limit"] as? NSNumber)?.intValue ?? 20))

        var list = payload.items
        if let col = collectionArg, !col.isEmpty, col.lowercased() != "all" {
            list = list.filter { $0.collections.contains(col) }
        } else if collectionArg == nil, let active = payload.activeCollection {
            list = list.filter { $0.collections.contains(active) }
        }
        if let tagArg {
            list = list.filter { $0.tags.contains(tagArg) || $0.primaryTag == tagArg }
        }
        if pinnedOnly {
            list = list.filter(\.isPinned)
        }
        if !query.isEmpty {
            list = list.filter { $0.searchableText.contains(query) }
        }

        let sliced = Array(list.prefix(limit))
        return [
            "ok": true,
            "count": sliced.count,
            "total_matching": list.count,
            "active_collection": payload.activeCollection ?? "All",
            "collections": payload.collections,
            "items": sliced.enumerated().map { idx, item in
                var row = item.toSummaryJSON(index: idx)
                if let text = item.text { row["text"] = String(text.prefix(500)) }
                return row
            },
        ]
    }

    func detailsTool(_ args: JSON) -> JSON {
        let useAI = (args["use_ai"] as? Bool) ?? true
        guard let item = resolveTargetItem(args) else {
            return ["error": "No matching clipboard item found."]
        }

        var fields = ClipDetailsExtractor.extractInstant(from: item, storage: storage)
        var description = item.aiDescription
        var aiError: String? = nil

        let shouldRunAI = useAI && lock.withLock { settings.aiDetailsEnabled } && (args["force_ai"] as? Bool == true || fields.count < 2)
        if shouldRunAI {
            let aiResult = ClipDetailsExtractor.extractWithFridayAI(item: item, storage: storage, callHost: callHost)
            if let err = aiResult.error {
                aiError = err
            } else {
                if let d = aiResult.description, !d.isEmpty { description = d }
                if !aiResult.fields.isEmpty {
                    var seen = Set(fields.map { "\($0.key.lowercased())::\($0.value.lowercased())" })
                    for f in aiResult.fields {
                        let key = "\(f.key.lowercased())::\(f.value.lowercased())"
                        if seen.insert(key).inserted {
                            fields.append(f)
                        }
                    }
                    lock.withLock {
                        if let idx = payload.items.firstIndex(where: { $0.id == item.id }) {
                            payload.items[idx].aiFields = aiResult.fields
                            payload.items[idx].aiDescription = description
                            persistPayloadLocked()
                        }
                    }
                }
            }
        }

        var out: JSON = [
            "ok": true,
            "item_id": item.id,
            "preview": item.titlePreview,
            "fields": fields.map { $0.toJSON() },
            "count": fields.count,
        ]
        if let description { out["description"] = description }
        if let aiError { out["ai_note"] = aiError }
        return out
    }

    func pasteTool(_ args: JSON) -> JSON {
        let stageOnly = (args["stage_only"] as? Bool) ?? isHeadless
        let transformID = (args["transform"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let detailKey = (args["detail_field"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        if let multiIDs = args["item_ids"] as? [String], multiIDs.count >= 2 {
            let items = lock.withLock {
                multiIDs.compactMap { id in payload.items.first { $0.id == id } }
            }
            guard items.count >= 2 else { return ["error": "Need at least 2 valid item_ids for multi-paste."] }
            let transforms = ClipTransformRegistry.markedTransforms(for: items, storage: storage)
            if let tid = transformID, !tid.isEmpty {
                guard let chosen = transforms.first(where: { $0.id == tid }) else {
                    return ["error": "Unknown marked transform '\(tid)'.", "available": transforms.map(\.id)]
                }
                return applyTransformOutput(chosen.run(), targetItemID: items[0].id, stageOnly: stageOnly, label: chosen.label)
            }
            let merged = items.compactMap { ClipTransformRegistry.extractPlainText($0, storage: storage) }.joined(separator: "\n")
            return deliverText(merged, itemID: items[0].id, stageOnly: stageOnly, note: "Multi-pasted \(items.count) items")
        }

        guard let item = resolveTargetItem(args) else {
            return ["error": "No matching clipboard item found."]
        }

        if let detailKey, !detailKey.isEmpty {
            let fields = ClipDetailsExtractor.extractInstant(from: item, storage: storage)
            guard let field = fields.first(where: { $0.key.caseInsensitiveCompare(detailKey) == .orderedSame }) else {
                return ["error": "Field '\(detailKey)' not found.", "available": fields.map(\.key)]
            }
            return deliverText(field.value, itemID: item.id, stageOnly: stageOnly, note: "Field \(field.key)")
        }

        if let tid = transformID, !tid.isEmpty {
            let (cols, activeCol) = lock.withLock { (payload.collections, payload.activeCollection) }
            let transforms = ClipTransformRegistry.transforms(for: item, storage: storage, collections: cols, activeCollection: activeCol)
            guard let chosen = transforms.first(where: { $0.id == tid }) else {
                return ["error": "Unknown transform '\(tid)' for this item.", "available": transforms.map(\.id)]
            }
            return applyTransformOutput(chosen.run(), targetItemID: item.id, stageOnly: stageOnly, label: chosen.label)
        }

        if args["list_transforms"] as? Bool == true {
            let (cols, activeCol) = lock.withLock { (payload.collections, payload.activeCollection) }
            let transforms = ClipTransformRegistry.transforms(for: item, storage: storage, collections: cols, activeCollection: activeCol)
            return ["ok": true, "item_id": item.id, "transforms": transforms.map { $0.toJSON() }]
        }

        return deliverItem(item, stageOnly: stageOnly)
    }

    func manageTool(_ args: JSON) -> JSON {
        let action = ((args["action"] as? String) ?? "").lowercased()
        switch action {
        case "add_item":
            return addItemFromTool(args)
        case "pin", "unpin", "toggle_pin":
            guard let item = resolveTargetItem(args) else { return ["error": "Item not found."] }
            let force: Bool? = action == "pin" ? true : action == "unpin" ? false : nil
            return setPinned(itemID: item.id, pinned: force)
        case "promote":
            guard let item = resolveTargetItem(args) else { return ["error": "Item not found."] }
            return promoteItem(itemID: item.id)
        case "delete":
            guard let item = resolveTargetItem(args) else { return ["error": "Item not found."] }
            return deleteItem(itemID: item.id)
        case "group":
            let ids = (args["item_ids"] as? [String]) ?? lock.withLock { markedIDs }
            return groupItems(ids: ids)
        case "ungroup":
            guard let item = resolveTargetItem(args) else { return ["error": "Group item not found."] }
            return ungroupItem(itemID: item.id)
        case "create_collection":
            return createCollection(name: (args["name"] as? String) ?? "")
        case "rename_collection":
            return renameCollection(oldName: (args["old_name"] as? String) ?? "", newName: (args["new_name"] as? String) ?? "")
        case "delete_collection":
            return deleteCollection(name: (args["name"] as? String) ?? "")
        case "switch_collection":
            if let num = (args["number"] as? NSNumber)?.intValue {
                return switchCollection(number: num)
            }
            return switchCollection(name: args["name"] as? String)
        case "remember_forever":
            return toggleRememberForever(name: (args["name"] as? String) ?? "", enabled: args["enabled"] as? Bool)
        case "move_to_collection", "share_to_collection":
            guard let item = resolveTargetItem(args) else { return ["error": "Item not found."] }
            guard let name = args["name"] as? String, !name.isEmpty else { return ["error": "Collection name is required."] }
            return fileItem(itemID: item.id, into: name, move: action == "move_to_collection")
        case "similar":
            guard let item = resolveTargetItem(args) else { return ["error": "Item not found."] }
            let sims = lock.withLock { ClipDetailsExtractor.findSimilar(to: item, in: payload.items) }
            return ["ok": true, "item_id": item.id, "similar": sims.enumerated().map { $0.element.toSummaryJSON(index: $0.offset) }]
        case "reference_add":
            guard let item = resolveTargetItem(args) else { return ["error": "Item not found."] }
            addReference(item: item, ownerBundleID: args["owner_bundle_id"] as? String)
            return status()
        case "reference_close":
            closeCurrentReference()
            return status()
        case "open_ring":
            openRing(pinned: (args["pinned"] as? Bool) ?? true)
            return status()
        case "close_ring":
            dismissRing(playTone: false)
            return status()
        case "clear_history":
            let keepPinned = (args["keep_pinned"] as? Bool) ?? true
            lock.withLock {
                payload.items = keepPinned ? payload.items.filter(\.isPinned) : []
                selectedIndex = 0
                markedIDs.removeAll()
                storage.purgeOrphanBlobs(keeping: payload.items)
                persistPayloadLocked()
            }
            syncUI()
            return status()
        case "key_action":
            let key = (args["key"] as? String) ?? ""
            let shift = (args["shift"] as? Bool) ?? false
            let option = (args["option"] as? Bool) ?? false
            let hold = (args["hold"] as? Bool) ?? false
            let doubleTap = (args["double_tap"] as? Bool) ?? false
            let textChar = args["text"] as? String
            return handleSyntheticAction(key: key, shift: shift, option: option, hold: hold, doubleTap: doubleTap, textChar: textChar)
        default:
            return ["error": "Unknown clip_ring_manage action '\(action)'."]
        }
    }

    func configureTool(_ args: JSON) -> JSON {
        if args["open_accessibility_settings"] as? Bool == true {
            Self.openAccessibilitySettings()
            return status()
        }

        if let previewPath = args["render_preview_path"] as? String, !previewPath.isEmpty {
            let ok = ClipRingPreviewRenderer.renderPreviewSheet(to: URL(fileURLWithPath: previewPath), storage: storage)
            if !ok { return ["error": "Failed to render preview PNG to \(previewPath)."] }
        }

        lock.lock()
        if let v = args["enabled"] as? Bool { settings.enabled = v }
        if let v = (args["ring_limit"] as? NSNumber)?.intValue { settings.ringLimit = max(10, min(2000, v)) }
        if let v = args["unlimited_ring"] as? Bool { settings.unlimitedRing = v }
        if let v = args["interaction_sounds"] as? Bool { settings.interactionSounds = v }
        if let v = args["show_hints"] as? Bool { settings.showHints = v }
        if let v = args["screenshot_capture"] as? Bool { settings.screenshotCapture = v }
        if let v = args["paste_plain_default"] as? Bool { settings.pastePlainDefault = v }
        if let v = args["capture_rich_text"] as? Bool { settings.captureRichText = v }
        if let v = args["capture_files"] as? Bool { settings.captureFiles = v }
        if let v = args["show_color_swatches"] as? Bool { settings.showColorSwatches = v }
        if let v = args["advance_after_mark"] as? Bool { settings.advanceAfterMark = v }
        if let v = (args["open_delay_ms"] as? NSNumber)?.intValue { settings.openDelayMs = max(0, min(600, v)) }
        if let v = (args["auto_dismiss_seconds"] as? NSNumber)?.intValue { settings.autoDismissSeconds = max(0, min(120, v)) }
        if let v = args["reference_app_affinity"] as? Bool { settings.referenceAppAffinity = v }
        if let v = args["ai_details_enabled"] as? Bool { settings.aiDetailsEnabled = v }
        if let v = args["excluded_apps"] as? [String] { settings.excludedBundleIDs = v }
        if let v = args["paste_blocked_apps"] as? [String] { settings.pasteBlockedBundleIDs = v }
        let updated = settings
        let isLoaded = loaded
        storage.saveSettings(updated)
        trimRingLocked()
        lock.unlock()

        syncScreenshotWatcher(enabled: isLoaded && updated.enabled && updated.screenshotCapture)
        if !isHeadless && isLoaded {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    if updated.enabled {
                        self?.startEventTapIfPermitted()
                    } else {
                        self?.dismissRing(playTone: false)
                    }
                }
            }
        }
        syncUI()
        return status()
    }

    func settingsReply() -> JSON {
        ["settings": settingsItems()]
    }

    func setSetting(key: String, value: Any?) -> JSON {
        let result: JSON
        switch key {
        case "open_ring":
            result = manageTool(["action": "open_ring", "pinned": true])
        case "clear_history":
            result = manageTool(["action": "clear_history", "keep_pinned": true])
        case "open_accessibility_settings":
            result = configureTool(["open_accessibility_settings": true])
        case "active_collection":
            guard let name = value as? String else {
                return ["settings": settingsItems(), "error": "Active collection must be a string."]
            }
            if name == "All" {
                result = manageTool(["action": "switch_collection", "number": 1])
            } else {
                result = manageTool(["action": "switch_collection", "name": name])
            }
        case "new_collection":
            guard let raw = value as? String else {
                return ["settings": settingsItems(), "error": "Collection name must be a string."]
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return ["settings": settingsItems()]
            }
            result = manageTool(["action": "create_collection", "name": trimmed])
        case "open_delay_ms":
            guard let num = (value as? NSNumber)?.intValue else {
                return ["settings": settingsItems(), "error": "Delay must be a number."]
            }
            result = configureTool(["open_delay_ms": num])
        case "enabled", "interaction_sounds", "show_hints", "screenshot_capture",
             "paste_plain_default", "ai_details_enabled", "reference_app_affinity":
            guard let flag = value as? Bool else {
                return ["settings": settingsItems(), "error": "\(key) must be a boolean."]
            }
            result = configureTool([key: flag])
        default:
            return ["settings": settingsItems(), "error": "Unknown setting '\(key)'."]
        }
        var reply: JSON = ["settings": settingsItems()]
        if let err = result["error"] as? String {
            reply["error"] = err
        }
        return reply
    }

    private func settingsItems() -> [JSON] {
        let (cfg, totalItems, pinnedCount, refCount, cols, activeCol) = lock.withLock {
            (
                settings,
                payload.items.count,
                payload.items.filter(\.isPinned).count,
                referenceItems.count,
                payload.collections,
                payload.activeCollection ?? "All"
            )
        }
        let statusValue = "\(cfg.enabled ? "Active" : "Paused") · \(totalItems) clips · \(pinnedCount) pinned"
            + (refCount > 0 ? " · \(refCount) ref" : "")

        var items: [JSON] = [
            [
                "key": "status",
                "label": "Status",
                "type": "status",
                "value": statusValue,
                "detail": "⌘V cycle · ␣ preview / ×2 ref · X transform · D details · P pin · G group · F search",
            ],
            ["key": "enabled", "label": "Active", "type": "toggle", "value": cfg.enabled],
            ["key": "open_ring", "label": "Open Ring", "type": "button", "detail": "Open the clipboard ring panel"],
            ["key": "clear_history", "label": "Clear", "type": "button", "detail": "Clear history (keeps pinned clips)"],
        ]
        if !Self.hasAccessibilityPermission {
            items.append([
                "key": "open_accessibility_settings",
                "label": "Open Settings",
                "type": "button",
                "detail": "Allow Accessibility so Hold ⌘ + Tap V can cycle your clipboard ring",
            ])
        }

        var colOptions: [JSON] = [["value": "All", "label": "All"]]
        colOptions.append(contentsOf: cols.map { ["value": $0, "label": $0] })
        items.append([
            "key": "active_collection",
            "label": "Active collection",
            "type": "choice",
            "value": activeCol,
            "options": colOptions,
            "section": "Collections",
        ])
        if cols.count < Self.maxCollections {
            items.append([
                "key": "new_collection",
                "label": "New collection",
                "type": "text",
                "value": "",
                "detail": "Type a name to create a collection (slots 2–9).",
                "section": "Collections",
            ])
        }

        items.append(contentsOf: [
            ["key": "interaction_sounds", "label": "Sounds", "type": "toggle", "value": cfg.interactionSounds, "section": "Behavior"],
            ["key": "show_hints", "label": "Hints", "type": "toggle", "value": cfg.showHints, "section": "Behavior"],
            ["key": "screenshot_capture", "label": "Screenshots", "type": "toggle", "value": cfg.screenshotCapture, "section": "Behavior"],
            ["key": "paste_plain_default", "label": "Plain Paste", "type": "toggle", "value": cfg.pastePlainDefault, "section": "Behavior"],
            ["key": "ai_details_enabled", "label": "AI Details", "type": "toggle", "value": cfg.aiDetailsEnabled, "section": "Behavior"],
            ["key": "reference_app_affinity", "label": "Smart Ref", "type": "toggle", "value": cfg.referenceAppAffinity, "section": "Behavior"],
            ["key": "open_delay_ms", "label": "⌘V Delay", "type": "slider", "value": cfg.openDelayMs, "min": 60, "max": 350, "step": 10, "unit": " ms", "section": "Behavior"],
        ])
        return items
    }

    private func addItemFromTool(_ args: JSON) -> JSON {
        if let types = args["pasteboard_types"] as? [String] {
            let pbTypes = types.map { NSPasteboard.PasteboardType($0) }
            if ContentDetector.shouldIgnorePasteboard(types: pbTypes) {
                return ["ok": true, "ignored": true, "reason": "concealed_or_transient"]
            }
        }
        let bundleID = args["source_bundle_id"] as? String
        let appName = args["source_app"] as? String
        if let bundleID, lock.withLock({ settings.excludedBundleIDs.contains(bundleID) }) {
            return ["ok": true, "ignored": true, "reason": "excluded_app"]
        }

        let now = Date().timeIntervalSince1970
        let item: ClipItem
        if let imageBase64 = args["image_base64"] as? String, let data = Data(base64Encoded: imageBase64) {
            let ext = (args["image_ext"] as? String) ?? "png"
            let blob = storage.writeBlob(data, ext: ext)
            item = ClipItem(
                id: UUID().uuidString, timestamp: now, kind: .image, text: nil, rtfBase64: nil, html: nil,
                blobFile: blob, filePaths: [], groupChildren: [], primaryTag: .image, tags: [.image],
                detectedColorHex: nil, isPinned: false, collections: activeCollectionArray(),
                sourceAppName: appName, sourceBundleID: bundleID, ocrText: args["ocr_text"] as? String,
                aiFields: nil, aiDescription: nil, pasteCount: 0, lastPastedAt: nil, userNote: nil
            )
        } else if let paths = args["file_paths"] as? [String], !paths.isEmpty {
            let detected = ContentDetector.detectFiles(paths)
            item = ClipItem(
                id: UUID().uuidString, timestamp: now, kind: paths.count > 1 ? .files : .file, text: nil,
                rtfBase64: nil, html: nil, blobFile: nil, filePaths: paths, groupChildren: [],
                primaryTag: detected.primary, tags: detected.tags, detectedColorHex: nil, isPinned: false,
                collections: activeCollectionArray(), sourceAppName: appName, sourceBundleID: bundleID,
                ocrText: nil, aiFields: nil, aiDescription: nil, pasteCount: 0, lastPastedAt: nil, userNote: nil
            )
        } else if let text = args["text"] as? String, !text.isEmpty {
            let html = args["html"] as? String
            let rtfB64 = args["rtf_base64"] as? String
            let detected = ContentDetector.detectText(text, hasRichText: rtfB64 != nil, hasHTML: html != nil)
            let kind: ClipContentKind = rtfB64 != nil ? .richText : (html != nil ? .html : .text)
            item = ClipItem(
                id: UUID().uuidString, timestamp: now, kind: kind, text: text, rtfBase64: rtfB64, html: html,
                blobFile: nil, filePaths: [], groupChildren: [], primaryTag: detected.primary, tags: detected.tags,
                detectedColorHex: detected.colorHex, isPinned: false, collections: activeCollectionArray(),
                sourceAppName: appName, sourceBundleID: bundleID, ocrText: nil, aiFields: nil, aiDescription: nil,
                pasteCount: 0, lastPastedAt: nil, userNote: nil
            )
        } else {
            return ["error": "Provide text, file_paths, or image_base64."]
        }

        insertCapturedItem(item, showToast: false)
        return ["ok": true, "ignored": false, "item": item.toSummaryJSON(index: 0)]
    }

    private func activeCollectionArray() -> [String] {
        lock.withLock {
            if let active = payload.activeCollection { return [active] }
            return []
        }
    }

    private func insertCapturedItem(_ incoming: ClipItem, showToast: Bool) {
        let fp = incoming.fingerprint()
        lock.lock()
        if let existingIdx = payload.items.firstIndex(where: { $0.fingerprint() == fp }) {
            var existing = payload.items.remove(at: existingIdx)
            existing.timestamp = incoming.timestamp
            if let col = payload.activeCollection, !existing.collections.contains(col) {
                existing.collections.append(col)
            }
            payload.items.insert(existing, at: 0)
        } else {
            payload.items.insert(incoming, at: 0)
        }
        trimRingLocked()
        persistPayloadLocked()
        let soundsOn = settings.interactionSounds
        lock.unlock()

        if showToast && !isHeadless {
            tones.play(.copy, enabled: soundsOn)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.windowManager?.showToast("Copied · \(incoming.primaryTag.label)")
                }
            }
        }
        syncUI()
    }

    private func trimRingLocked() {
        guard !settings.unlimitedRing else { return }
        let limit = max(10, settings.ringLimit)
        let forever = Set(payload.rememberForeverCollections)
        var nonExemptCount = 0
        var kept: [ClipItem] = []
        for item in payload.items {
            let exempt = item.isPinned || item.collections.contains(where: { forever.contains($0) })
            if exempt {
                kept.append(item)
            } else if nonExemptCount < limit {
                kept.append(item)
                nonExemptCount += 1
            }
        }
        if kept.count != payload.items.count {
            payload.items = kept
            storage.purgeOrphanBlobs(keeping: kept)
        }
    }

    private func persistPayloadLocked() {
        storage.savePayload(payload)
    }

    private func filteredItemsLocked() -> [ClipItem] {
        var list = payload.items
        if let col = payload.activeCollection {
            list = list.filter { $0.collections.contains(col) }
        }
        if let tag = tagFilter {
            list = list.filter { $0.tags.contains(tag) || $0.primaryTag == tag }
        }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            list = list.filter { $0.searchableText.contains(q) }
        }
        return list
    }

    private func resolveTargetItem(_ args: JSON) -> ClipItem? {
        lock.lock()
        defer { lock.unlock() }
        if let id = args["item_id"] as? String, !id.isEmpty {
            return payload.items.first { $0.id == id }
        }
        let visible = filteredItemsLocked()
        if let idx = (args["index"] as? NSNumber)?.intValue, idx >= 0 && idx < visible.count {
            return visible[idx]
        }
        if selectedIndex >= 0 && selectedIndex < visible.count {
            return visible[selectedIndex]
        }
        return visible.first
    }

    private func setPinned(itemID: String, pinned: Bool?) -> JSON {
        lock.lock()
        guard let idx = payload.items.firstIndex(where: { $0.id == itemID }) else {
            lock.unlock()
            return ["error": "Item not found."]
        }
        let target = pinned ?? !payload.items[idx].isPinned
        if target && !payload.items[idx].isPinned {
            let currentPins = payload.items.filter(\.isPinned).count
            if currentPins >= Self.maxPinnedItems {
                lock.unlock()
                return ["error": "Up to \(Self.maxPinnedItems) items can be pinned at once."]
            }
        }
        payload.items[idx].isPinned = target
        let item = payload.items[idx]
        statusLine = target ? "Pinned" : "Unpinned"
        let soundsOn = settings.interactionSounds
        persistPayloadLocked()
        lock.unlock()

        tones.play(.pin, enabled: soundsOn)
        syncUI()
        return ["ok": true, "item_id": item.id, "pinned": item.isPinned]
    }

    private func promoteItem(itemID: String) -> JSON {
        lock.lock()
        guard let idx = payload.items.firstIndex(where: { $0.id == itemID }) else {
            lock.unlock()
            return ["error": "Item not found."]
        }
        var item = payload.items.remove(at: idx)
        item.timestamp = Date().timeIntervalSince1970
        payload.items.insert(item, at: 0)
        statusLine = "Moved to front"
        let soundsOn = settings.interactionSounds
        persistPayloadLocked()
        lock.unlock()

        tones.play(.cycle, enabled: soundsOn)
        syncUI()
        return ["ok": true, "item_id": item.id, "index": 0]
    }

    private func deleteItem(itemID: String) -> JSON {
        lock.lock()
        guard let idx = payload.items.firstIndex(where: { $0.id == itemID }) else {
            lock.unlock()
            return ["error": "Item not found."]
        }
        payload.items.remove(at: idx)
        markedIDs.removeAll { $0 == itemID }
        let visible = filteredItemsLocked()
        if selectedIndex >= visible.count { selectedIndex = max(0, visible.count - 1) }
        storage.purgeOrphanBlobs(keeping: payload.items)
        statusLine = "Deleted"
        let soundsOn = settings.interactionSounds
        persistPayloadLocked()
        lock.unlock()

        tones.play(.delete, enabled: soundsOn)
        syncUI()
        return ["ok": true, "deleted_id": itemID, "remaining": visible.count]
    }

    private func groupItems(ids: [String]) -> JSON {
        lock.lock()
        var children: [ClipItem] = []
        var firstPos = Int.max
        for id in ids {
            if let idx = payload.items.firstIndex(where: { $0.id == id }) {
                firstPos = min(firstPos, idx)
                children.append(payload.items[idx])
            }
        }
        guard children.count >= 2 else {
            lock.unlock()
            return ["error": "Mark or provide at least 2 items to group."]
        }
        let idSet = Set(children.map(\.id))
        payload.items.removeAll { idSet.contains($0.id) }
        let insertAt = min(firstPos, payload.items.count)
        let sharedCols = Array(Set(children.flatMap(\.collections)))
        let group = ClipItem(
            id: UUID().uuidString,
            timestamp: Date().timeIntervalSince1970,
            kind: .group,
            text: nil,
            rtfBase64: nil,
            html: nil,
            blobFile: nil,
            filePaths: [],
            groupChildren: children,
            primaryTag: .group,
            tags: [.group],
            detectedColorHex: nil,
            isPinned: children.contains(where: \.isPinned),
            collections: sharedCols,
            sourceAppName: "Group",
            sourceBundleID: nil,
            ocrText: nil,
            aiFields: nil,
            aiDescription: nil,
            pasteCount: 0,
            lastPastedAt: nil,
            userNote: nil
        )
        payload.items.insert(group, at: insertAt)
        markedIDs.removeAll()
        selectedIndex = min(insertAt, max(0, filteredItemsLocked().count - 1))
        statusLine = "Grouped \(children.count) items"
        let soundsOn = settings.interactionSounds
        persistPayloadLocked()
        lock.unlock()

        tones.play(.mark, enabled: soundsOn)
        syncUI()
        return ["ok": true, "group": group.toSummaryJSON(index: insertAt)]
    }

    private func ungroupItem(itemID: String) -> JSON {
        lock.lock()
        guard let idx = payload.items.firstIndex(where: { $0.id == itemID }),
              payload.items[idx].kind == .group else {
            lock.unlock()
            return ["error": "Item is not a group."]
        }
        let children = payload.items[idx].groupChildren
        payload.items.remove(at: idx)
        payload.items.insert(contentsOf: children, at: idx)
        statusLine = "Ungrouped \(children.count) items"
        persistPayloadLocked()
        lock.unlock()
        syncUI()
        return ["ok": true, "ungrouped_count": children.count]
    }

    private func createCollection(name raw: String) -> JSON {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 32 else { return ["error": "Collection name must be 1–32 characters."] }
        guard name.lowercased() != "all" else { return ["error": "'All' is reserved."] }
        lock.lock()
        defer { lock.unlock() }
        if payload.collections.count >= Self.maxCollections {
            return ["error": "Only \(Self.maxCollections) custom collections can exist at once (1 = All, 2–9 = collections)."]
        }
        if payload.collections.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            return ["error": "Collection '\(name)' already exists."]
        }
        payload.collections.append(name)
        persistPayloadLocked()
        syncUIAfterUnlock()
        return ["ok": true, "collections": payload.collections, "number": payload.collections.count + 1]
    }

    private func renameCollection(oldName: String, newName raw: String) -> JSON {
        let newName = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, newName.count <= 32 else { return ["error": "New collection name must be 1–32 characters."] }
        lock.lock()
        defer { lock.unlock() }
        guard let idx = payload.collections.firstIndex(of: oldName) else {
            return ["error": "Collection '\(oldName)' not found."]
        }
        payload.collections[idx] = newName
        if payload.activeCollection == oldName { payload.activeCollection = newName }
        for i in payload.items.indices {
            payload.items[i].collections = payload.items[i].collections.map { $0 == oldName ? newName : $0 }
        }
        payload.rememberForeverCollections = payload.rememberForeverCollections.map { $0 == oldName ? newName : $0 }
        persistPayloadLocked()
        syncUIAfterUnlock()
        return ["ok": true, "collections": payload.collections]
    }

    private func deleteCollection(name: String) -> JSON {
        lock.lock()
        defer { lock.unlock() }
        guard let idx = payload.collections.firstIndex(of: name) else {
            return ["error": "Collection '\(name)' not found."]
        }
        payload.collections.remove(at: idx)
        if payload.activeCollection == name { payload.activeCollection = nil }
        payload.rememberForeverCollections.removeAll { $0 == name }
        for i in payload.items.indices {
            payload.items[i].collections.removeAll { $0 == name }
        }
        persistPayloadLocked()
        syncUIAfterUnlock()
        return ["ok": true, "collections": payload.collections, "active_collection": payload.activeCollection ?? "All"]
    }

    private func switchCollection(number: Int) -> JSON {
        lock.lock()
        defer { lock.unlock() }
        if number == 1 {
            payload.activeCollection = nil
            selectedIndex = 0
            statusLine = "Collection: All"
            persistPayloadLocked()
            syncUIAfterUnlock()
            return ["ok": true, "active_collection": "All"]
        }
        let idx = number - 2
        guard idx >= 0 && idx < payload.collections.count else {
            return ["error": "No collection assigned to slot \(number)."]
        }
        let name = payload.collections[idx]
        payload.activeCollection = name
        selectedIndex = 0
        statusLine = "Collection: \(name)"
        persistPayloadLocked()
        syncUIAfterUnlock()
        return ["ok": true, "active_collection": name]
    }

    private func switchCollection(name: String?) -> JSON {
        lock.lock()
        defer { lock.unlock() }
        if name == nil || name?.isEmpty == true || name?.lowercased() == "all" {
            payload.activeCollection = nil
        } else if let name, payload.collections.contains(name) {
            payload.activeCollection = name
        } else {
            return ["error": "Collection '\(name ?? "")' not found."]
        }
        selectedIndex = 0
        statusLine = "Collection: \(payload.activeCollection ?? "All")"
        persistPayloadLocked()
        syncUIAfterUnlock()
        return ["ok": true, "active_collection": payload.activeCollection ?? "All"]
    }

    private func toggleRememberForever(name: String, enabled: Bool?) -> JSON {
        lock.lock()
        defer { lock.unlock() }
        guard payload.collections.contains(name) else { return ["error": "Collection '\(name)' not found."] }
        let isOn = payload.rememberForeverCollections.contains(name)
        let target = enabled ?? !isOn
        if target && !isOn { payload.rememberForeverCollections.append(name) }
        else if !target { payload.rememberForeverCollections.removeAll { $0 == name } }
        persistPayloadLocked()
        return ["ok": true, "remember_forever": payload.rememberForeverCollections]
    }

    private func fileItem(itemID: String, into collection: String, move: Bool) -> JSON {
        lock.lock()
        defer { lock.unlock() }
        guard payload.collections.contains(collection) else { return ["error": "Collection '\(collection)' not found."] }
        guard let idx = payload.items.firstIndex(where: { $0.id == itemID }) else { return ["error": "Item not found."] }
        if move {
            payload.items[idx].collections = [collection]
        } else if !payload.items[idx].collections.contains(collection) {
            payload.items[idx].collections.append(collection)
        }
        persistPayloadLocked()
        syncUIAfterUnlock()
        return ["ok": true, "item_id": itemID, "collections": payload.items[idx].collections]
    }

    private func applyTransformOutput(_ output: TransformOutput, targetItemID: String, stageOnly: Bool, label: String) -> JSON {
        switch output {
        case .text(let s):
            return deliverText(s, itemID: targetItemID, stageOnly: stageOnly, note: label)
        case .richText(let plain, let rtf, let html):
            stageRichText(plain: plain, rtf: rtf, html: html)
            if !stageOnly { simulatePasteCommand() }
            recordPaste(itemID: targetItemID)
            return ["ok": true, "transform": label, "output_kind": "rich_text", "text": plain, "pasted": !stageOnly]
        case .image(let data, let ext):
            stageImage(data)
            if !stageOnly { simulatePasteCommand() }
            recordPaste(itemID: targetItemID)
            return ["ok": true, "transform": label, "output_kind": "image", "ext": ext, "bytes": data.count, "pasted": !stageOnly]
        case .files(let urls):
            stageFiles(urls)
            if !stageOnly { simulatePasteCommand() }
            recordPaste(itemID: targetItemID)
            return ["ok": true, "transform": label, "output_kind": "files", "paths": urls.map(\.path), "pasted": !stageOnly]
        case .status(let msg):
            return ["ok": true, "transform": label, "message": msg]
        case .ungroup(let id):
            return ungroupItem(itemID: id)
        case .moveToCollection(let col):
            return fileItem(itemID: targetItemID, into: col, move: true)
        case .shareToCollection(let col):
            return fileItem(itemID: targetItemID, into: col, move: false)
        case .error(let msg):
            return ["error": msg]
        }
    }

    private func deliverText(_ text: String, itemID: String, stageOnly: Bool, note: String) -> JSON {
        stagePlainText(text)
        if !stageOnly { simulatePasteCommand() }
        recordPaste(itemID: itemID)
        return ["ok": true, "output_kind": "text", "text": text, "note": note, "pasted": !stageOnly]
    }

    private func deliverItem(_ item: ClipItem, stageOnly: Bool) -> JSON {
        let plainDefault = lock.withLock { settings.pastePlainDefault }
        switch item.kind {
        case .text:
            return deliverText(item.text ?? "", itemID: item.id, stageOnly: stageOnly, note: "Pasted text")
        case .richText, .html:
            if plainDefault {
                return deliverText(item.text ?? "", itemID: item.id, stageOnly: stageOnly, note: "Pasted plain text")
            }
            let rtf = item.rtfBase64.flatMap { Data(base64Encoded: $0) }
            stageRichText(plain: item.text ?? "", rtf: rtf, html: item.html)
            if !stageOnly { simulatePasteCommand() }
            recordPaste(itemID: item.id)
            return ["ok": true, "output_kind": "rich_text", "text": item.text ?? "", "pasted": !stageOnly]
        case .image:
            guard let blob = item.blobFile, let data = storage.readBlob(blob) else {
                return ["error": "Image blob missing."]
            }
            stageImage(data)
            if !stageOnly { simulatePasteCommand() }
            recordPaste(itemID: item.id)
            return ["ok": true, "output_kind": "image", "bytes": data.count, "pasted": !stageOnly]
        case .svg:
            return deliverText(item.text ?? "", itemID: item.id, stageOnly: stageOnly, note: "Pasted SVG")
        case .file, .files:
            let urls = item.filePaths.map { URL(fileURLWithPath: $0) }
            stageFiles(urls)
            if !stageOnly { simulatePasteCommand() }
            recordPaste(itemID: item.id)
            return ["ok": true, "output_kind": "files", "paths": item.filePaths, "pasted": !stageOnly]
        case .group:
            let texts = item.groupChildren.compactMap { ClipTransformRegistry.extractPlainText($0, storage: storage) }
            if !texts.isEmpty {
                return deliverText(texts.joined(separator: "\n"), itemID: item.id, stageOnly: stageOnly, note: "Pasted group (\(item.groupChildren.count))")
            }
            let urls = item.groupChildren.flatMap(\.filePaths).map { URL(fileURLWithPath: $0) }
            if !urls.isEmpty {
                stageFiles(urls)
                if !stageOnly { simulatePasteCommand() }
                recordPaste(itemID: item.id)
                return ["ok": true, "output_kind": "files", "paths": urls.map(\.path), "pasted": !stageOnly]
            }
            return ["error": "Group has no pasteable content."]
        }
    }

    private func stagePlainText(_ text: String) {
        guard !isHeadless else { return }
        lock.withLock { isSimulatingPaste = true }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        lock.withLock {
            lastChangeCount = pb.changeCount
            isSimulatingPaste = false
        }
    }

    private func stageRichText(plain: String, rtf: Data?, html: String?) {
        guard !isHeadless else { return }
        lock.withLock { isSimulatingPaste = true }
        let pb = NSPasteboard.general
        pb.clearContents()
        if let rtf { pb.setData(rtf, forType: .rtf) }
        if let html, let hdata = html.data(using: .utf8) { pb.setData(hdata, forType: .html) }
        pb.setString(plain, forType: .string)
        lock.withLock {
            lastChangeCount = pb.changeCount
            isSimulatingPaste = false
        }
    }

    private func stageImage(_ data: Data) {
        guard !isHeadless else { return }
        lock.withLock { isSimulatingPaste = true }
        let pb = NSPasteboard.general
        pb.clearContents()
        if let img = NSImage(data: data) {
            pb.writeObjects([img])
        } else {
            pb.setData(data, forType: .png)
        }
        lock.withLock {
            lastChangeCount = pb.changeCount
            isSimulatingPaste = false
        }
    }

    private func stageFiles(_ urls: [URL]) {
        guard !isHeadless else { return }
        lock.withLock { isSimulatingPaste = true }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
        lock.withLock {
            lastChangeCount = pb.changeCount
            isSimulatingPaste = false
        }
    }

    private func simulatePasteCommand() {
        guard !isHeadless else { return }
        lock.withLock { isSimulatingPaste = true }
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.03) { [weak self] in
            let src = CGEventSource(stateID: .combinedSessionState)
            if let down = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true),
               let up = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false) {
                down.flags = .maskCommand
                up.flags = .maskCommand
                down.post(tap: .cgAnnotatedSessionEventTap)
                up.post(tap: .cgAnnotatedSessionEventTap)
            }
            DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.12) {
                self?.lock.withLock { self?.isSimulatingPaste = false }
            }
        }
    }

    private func recordPaste(itemID: String) {
        lock.lock()
        if let idx = payload.items.firstIndex(where: { $0.id == itemID }) {
            payload.items[idx].pasteCount += 1
            payload.items[idx].lastPastedAt = Date().timeIntervalSince1970
            persistPayloadLocked()
        }
        let soundsOn = settings.interactionSounds
        lock.unlock()
        tones.play(.paste, enabled: soundsOn)
    }

    private func openRing(pinned: Bool) {
        lock.lock()
        isRingOpen = true
        isPinnedOpen = pinned
        sideStage = .none
        lastBackContext = .mainList
        isSearchActive = false
        searchQuery = ""
        selectedIndex = 0
        statusLine = pinned ? "Pinned open" : ""
        let soundsOn = settings.interactionSounds
        let dismissSec = settings.autoDismissSeconds
        lock.unlock()

        tones.play(.open, enabled: soundsOn)
        syncUI()
        if !isHeadless {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.windowManager?.showRing()
                    self?.scheduleAutoDismiss(seconds: dismissSec)
                }
            }
        }
    }

    private func dismissRing(playTone: Bool = false) {
        lock.lock()
        let wasOpen = isRingOpen
        isRingOpen = false
        isPinnedOpen = false
        sideStage = .none
        isSearchActive = false
        searchQuery = ""
        markedIDs.removeAll()
        markedDetailIndices.removeAll()
        activeTransforms.removeAll()
        activeDetails.removeAll()
        activeSimilar.removeAll()
        statusLine = ""
        cancelHoldTimersLocked()
        lock.unlock()

        guard wasOpen else { return }
        syncUI()
        if !isHeadless {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.autoDismissTimer?.invalidate()
                    self?.autoDismissTimer = nil
                    self?.windowManager?.hideRing()
                }
            }
        }
    }

    private func commitCurrentSelection(stageOnly: Bool = false) -> JSON {
        lock.lock()
        let visible = filteredItemsLocked()
        let stage = sideStage
        let tIdx = transformIndex
        let transforms = activeTransforms
        let dIdx = detailIndex
        let details = activeDetails
        let dMarked = markedDetailIndices
        let sIdx = similarIndex
        let similars = activeSimilar
        let marked = markedIDs
        let selItem = (selectedIndex >= 0 && selectedIndex < visible.count) ? visible[selectedIndex] : nil
        lock.unlock()

        dismissRing(playTone: false)

        if stage == .transform, tIdx >= 0 && tIdx < transforms.count, let selItem {
            let chosen = transforms[tIdx]
            return applyTransformOutput(chosen.run(), targetItemID: selItem.id, stageOnly: stageOnly, label: chosen.label)
        }
        if stage == .details, !details.isEmpty, let selItem {
            if !dMarked.isEmpty {
                let vals = dMarked.compactMap { $0 >= 0 && $0 < details.count ? details[$0].value : nil }
                return deliverText(vals.joined(separator: "\n"), itemID: selItem.id, stageOnly: stageOnly, note: "Details (\(vals.count) fields)")
            }
            if dIdx >= 0 && dIdx < details.count {
                let f = details[dIdx]
                return deliverText(f.value, itemID: selItem.id, stageOnly: stageOnly, note: "Detail: \(f.key)")
            }
        }
        if stage == .similar, sIdx >= 0 && sIdx < similars.count {
            return deliverItem(similars[sIdx], stageOnly: stageOnly)
        }
        if marked.count >= 2 {
            let items = lock.withLock { marked.compactMap { id in payload.items.first { $0.id == id } } }
            let joined = items.compactMap { ClipTransformRegistry.extractPlainText($0, storage: storage) }.joined(separator: "\n")
            if let first = items.first {
                return deliverText(joined, itemID: first.id, stageOnly: stageOnly, note: "Multi-pasted \(items.count) items")
            }
        }
        if let selItem {
            return deliverItem(selItem, stageOnly: stageOnly)
        }
        return ["ok": false, "error": "Nothing selected to paste."]
    }

    private func addReference(item: ClipItem, ownerBundleID: String?) {
        lock.lock()
        if let existing = referenceItems.firstIndex(where: { $0.id == item.id }) {
            referenceIndex = existing
        } else {
            referenceItems.append(item)
            referenceIndex = referenceItems.count - 1
        }
        if let owner = ownerBundleID, !owner.isEmpty {
            referenceOwners[item.id] = owner
        }
        let soundsOn = settings.interactionSounds
        lock.unlock()

        tones.play(.reference, enabled: soundsOn)
        syncUI()
        if !isHeadless {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.windowManager?.syncReferencePanel() }
            }
        }
    }

    private func closeCurrentReference() {
        lock.lock()
        guard referenceIndex >= 0 && referenceIndex < referenceItems.count else { lock.unlock(); return }
        let removed = referenceItems.remove(at: referenceIndex)
        referenceOwners.removeValue(forKey: removed.id)
        if referenceIndex >= referenceItems.count { referenceIndex = max(0, referenceItems.count - 1) }
        lock.unlock()

        syncUI()
        if !isHeadless {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.windowManager?.syncReferencePanel() }
            }
        }
    }

    private func stepReference(_ delta: Int) {
        lock.lock()
        guard !referenceItems.isEmpty else { lock.unlock(); return }
        referenceIndex = (referenceIndex + delta + referenceItems.count) % referenceItems.count
        lock.unlock()
        syncUI()
    }

    func handleSyntheticAction(
        key: String,
        shift: Bool = false,
        option: Bool = false,
        hold: Bool = false,
        doubleTap: Bool = false,
        textChar: String? = nil
    ) -> JSON {
        let lower = key.lowercased()
        if isSearchActive && lower != "escape" && lower != "return" {
            if lower == "backspace" || lower == "delete" {
                lock.lock()
                if !searchQuery.isEmpty { searchQuery.removeLast() }
                selectedIndex = 0
                lock.unlock()
                syncUI()
                return status()
            } else if let ch = textChar, !ch.isEmpty {
                lock.lock()
                searchQuery.append(ch)
                selectedIndex = 0
                lock.unlock()
                syncUI()
                return status()
            }
        }

        switch lower {
        case "v":
            if !isRingOpen {
                openRing(pinned: hold)
                return status()
            }
            if hold {
                toggleMarkCurrent()
            } else {
                let delta = shift ? -1 : (option ? 5 : 1)
                stepSelection(delta: delta)
            }
            return status()

        case "space":
            guard isRingOpen else { return status() }
            if doubleTap {
                if let item = lock.withLock({
                    let vis = filteredItemsLocked()
                    return (selectedIndex >= 0 && selectedIndex < vis.count) ? vis[selectedIndex] : nil
                }) {
                    let frontApp = isHeadless ? nil : NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                    dismissRing(playTone: false)
                    addReference(item: item, ownerBundleID: frontApp)
                }
            } else {
                togglePreviewSidePanel()
            }
            return status()

        case "x":
            guard isRingOpen else { return status() }
            if hold {
                lock.withLock { sideStage = .none }
                syncUI()
            } else {
                cycleTransformPanel(reverse: shift)
            }
            return status()

        case "d":
            guard isRingOpen else { return status() }
            if hold {
                toggleMarkCurrentDetail()
            } else {
                cycleDetailsPanel(reverse: shift)
            }
            return status()

        case "r":
            guard isRingOpen else { return status() }
            cycleSimilarPanel(reverse: shift)
            return status()

        case "b":
            guard isRingOpen else { return status() }
            performSmartBack()
            return status()

        case "p":
            guard isRingOpen else { return status() }
            if hold {
                if let item = currentSelectedItem() {
                    _ = setPinned(itemID: item.id, pinned: nil)
                }
            } else {
                cyclePinned(reverse: shift)
            }
            return status()

        case "c":
            guard isRingOpen else { return status() }
            if let item = currentSelectedItem() {
                _ = promoteItem(itemID: item.id)
            }
            return status()

        case "g":
            guard isRingOpen else { return status() }
            let marked = lock.withLock { markedIDs }
            if marked.count >= 2 {
                _ = groupItems(ids: marked)
            } else if let item = currentSelectedItem(), item.kind == .group {
                _ = ungroupItem(itemID: item.id)
            }
            return status()

        case "f":
            guard isRingOpen else { return status() }
            lock.lock()
            isSearchActive.toggle()
            if !isSearchActive { searchQuery = "" }
            selectedIndex = 0
            lock.unlock()
            syncUI()
            return status()

        case "grave", "`":
            guard isRingOpen else { return status() }
            cycleTagFilter(reverse: shift)
            return status()

        case "1", "2", "3", "4", "5", "6", "7", "8", "9":
            guard isRingOpen, let num = Int(lower) else { return status() }
            _ = switchCollection(number: num)
            return status()

        case "delete", "backspace":
            guard isRingOpen else { return status() }
            if let item = currentSelectedItem() {
                _ = deleteItem(itemID: item.id)
            }
            return status()

        case "escape":
            if isSearchActive {
                lock.lock()
                isSearchActive = false
                searchQuery = ""
                lock.unlock()
                syncUI()
            } else if sideStage != .none {
                lock.withLock { sideStage = .none }
                syncUI()
            } else {
                dismissRing(playTone: false)
            }
            return status()

        case "release_cmd", "return":
            guard isRingOpen else { return status() }
            if lower == "release_cmd" && isPinnedOpen {
                return status()
            }
            return commitCurrentSelection(stageOnly: isHeadless)

        default:
            return ["error": "Unknown key action '\(key)'."]
        }
    }

    private func currentSelectedItem() -> ClipItem? {
        lock.withLock {
            let vis = filteredItemsLocked()
            guard selectedIndex >= 0 && selectedIndex < vis.count else { return nil }
            return vis[selectedIndex]
        }
    }

    private func stepSelection(delta: Int) {
        lock.lock()
        let vis = filteredItemsLocked()
        guard !vis.isEmpty else { lock.unlock(); return }
        selectedIndex = ((selectedIndex + delta) % vis.count + vis.count) % vis.count
        lastBackContext = .mainList
        if sideStage == .transform || sideStage == .details || sideStage == .similar {
            sideStage = .none
        }
        let soundsOn = settings.interactionSounds
        lock.unlock()
        tones.play(.cycle, enabled: soundsOn)
        syncUI()
    }

    private func toggleMarkCurrent() {
        lock.lock()
        let vis = filteredItemsLocked()
        guard selectedIndex >= 0 && selectedIndex < vis.count else { lock.unlock(); return }
        let id = vis[selectedIndex].id
        if let idx = markedIDs.firstIndex(of: id) {
            markedIDs.remove(at: idx)
            statusLine = "Unmarked (\(markedIDs.count))"
        } else {
            markedIDs.append(id)
            statusLine = "Marked #\(markedIDs.count)"
            if settings.advanceAfterMark && vis.count > 1 {
                selectedIndex = (selectedIndex + 1) % vis.count
            }
        }
        let soundsOn = settings.interactionSounds
        lock.unlock()
        tones.play(.mark, enabled: soundsOn)
        syncUI()
    }

    private func togglePreviewSidePanel() {
        lock.lock()
        sideStage = (sideStage == .preview) ? .none : .preview
        let soundsOn = settings.interactionSounds
        lock.unlock()
        tones.play(.preview, enabled: soundsOn)
        syncUI()
    }

    private func cycleTransformPanel(reverse: Bool) {
        lock.lock()
        let vis = filteredItemsLocked()
        let marked = markedIDs
        let cols = payload.collections
        let activeCol = payload.activeCollection
        if sideStage != .transform {
            if marked.count >= 2 {
                let items = marked.compactMap { id in payload.items.first { $0.id == id } }
                activeTransforms = ClipTransformRegistry.markedTransforms(for: items, storage: storage)
            } else if selectedIndex >= 0 && selectedIndex < vis.count {
                activeTransforms = ClipTransformRegistry.transforms(for: vis[selectedIndex], storage: storage, collections: cols, activeCollection: activeCol)
            } else {
                activeTransforms = []
            }
            transformIndex = 0
            sideStage = .transform
        } else if !activeTransforms.isEmpty {
            let delta = reverse ? -1 : 1
            transformIndex = ((transformIndex + delta) % activeTransforms.count + activeTransforms.count) % activeTransforms.count
        }
        lastBackContext = .transform
        let soundsOn = settings.interactionSounds
        lock.unlock()
        tones.play(.transform, enabled: soundsOn)
        syncUI()
    }

    private func cycleDetailsPanel(reverse: Bool) {
        var triggerAIItem: ClipItem? = nil
        lock.lock()
        let vis = filteredItemsLocked()
        if sideStage != .details {
            markedDetailIndices.removeAll()
            if selectedIndex >= 0 && selectedIndex < vis.count {
                let item = vis[selectedIndex]
                activeDetails = ClipDetailsExtractor.extractInstant(from: item, storage: storage)
                if settings.aiDetailsEnabled && item.aiFields == nil && activeDetails.count < 2 {
                    triggerAIItem = item
                    detailsAnalyzingAI = true
                } else {
                    detailsAnalyzingAI = false
                }
            } else {
                activeDetails = []
                detailsAnalyzingAI = false
            }
            detailIndex = 0
            sideStage = .details
        } else if !activeDetails.isEmpty {
            let delta = reverse ? -1 : 1
            detailIndex = ((detailIndex + delta) % activeDetails.count + activeDetails.count) % activeDetails.count
        }
        lastBackContext = .details
        let soundsOn = settings.interactionSounds
        lock.unlock()

        tones.play(.cycle, enabled: soundsOn)
        syncUI()

        if let item = triggerAIItem {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                let res = ClipDetailsExtractor.extractWithFridayAI(item: item, storage: self.storage, callHost: self.callHost)
                self.lock.lock()
                self.detailsAnalyzingAI = false
                if !res.fields.isEmpty {
                    if let idx = self.payload.items.firstIndex(where: { $0.id == item.id }) {
                        self.payload.items[idx].aiFields = res.fields
                        self.payload.items[idx].aiDescription = res.description
                        self.persistPayloadLocked()
                    }
                    if self.sideStage == .details {
                        var seen = Set(self.activeDetails.map { "\($0.key.lowercased())::\($0.value.lowercased())" })
                        for f in res.fields {
                            let k = "\(f.key.lowercased())::\(f.value.lowercased())"
                            if seen.insert(k).inserted { self.activeDetails.append(f) }
                        }
                    }
                }
                self.lock.unlock()
                self.syncUI()
            }
        }
    }

    private func toggleMarkCurrentDetail() {
        lock.lock()
        guard sideStage == .details, detailIndex >= 0 && detailIndex < activeDetails.count else { lock.unlock(); return }
        if let idx = markedDetailIndices.firstIndex(of: detailIndex) {
            markedDetailIndices.remove(at: idx)
        } else {
            markedDetailIndices.append(detailIndex)
        }
        let soundsOn = settings.interactionSounds
        lock.unlock()
        tones.play(.mark, enabled: soundsOn)
        syncUI()
    }

    private func cycleSimilarPanel(reverse: Bool) {
        lock.lock()
        let vis = filteredItemsLocked()
        if sideStage != .similar {
            if selectedIndex >= 0 && selectedIndex < vis.count {
                activeSimilar = ClipDetailsExtractor.findSimilar(to: vis[selectedIndex], in: payload.items)
            } else {
                activeSimilar = []
            }
            similarIndex = 0
            sideStage = .similar
        } else if !activeSimilar.isEmpty {
            let delta = reverse ? -1 : 1
            similarIndex = ((similarIndex + delta) % activeSimilar.count + activeSimilar.count) % activeSimilar.count
        }
        lastBackContext = .similar
        let soundsOn = settings.interactionSounds
        lock.unlock()
        tones.play(.cycle, enabled: soundsOn)
        syncUI()
    }

    private func cyclePinned(reverse: Bool) {
        lock.lock()
        let vis = filteredItemsLocked()
        let pinIndices = vis.enumerated().compactMap { $0.element.isPinned ? $0.offset : nil }
        guard !pinIndices.isEmpty else {
            statusLine = "No pinned items yet"
            lock.unlock()
            syncUI()
            return
        }
        if let currentPos = pinIndices.firstIndex(of: selectedIndex) {
            let delta = reverse ? -1 : 1
            selectedIndex = pinIndices[((currentPos + delta) % pinIndices.count + pinIndices.count) % pinIndices.count]
        } else {
            selectedIndex = reverse ? pinIndices.last! : pinIndices.first!
        }
        lastBackContext = .pinned
        statusLine = "Pinned item"
        let soundsOn = settings.interactionSounds
        lock.unlock()
        tones.play(.pin, enabled: soundsOn)
        syncUI()
    }

    private func cycleTagFilter(reverse: Bool) {
        lock.lock()
        let order = Self.tagCycleOrder
        let currentIdx = order.firstIndex(of: tagFilter) ?? 0
        let delta = reverse ? -1 : 1
        tagFilter = order[((currentIdx + delta) % order.count + order.count) % order.count]
        selectedIndex = 0
        lastBackContext = .category
        statusLine = "Filter: \(tagFilter?.label ?? "All")"
        let soundsOn = settings.interactionSounds
        lock.unlock()
        tones.play(.cycle, enabled: soundsOn)
        syncUI()
    }

    private func performSmartBack() {
        let context = lock.withLock { lastBackContext }
        switch context {
        case .mainList: stepSelection(delta: -1)
        case .transform: cycleTransformPanel(reverse: true)
        case .details: cycleDetailsPanel(reverse: true)
        case .similar: cycleSimilarPanel(reverse: true)
        case .category: cycleTagFilter(reverse: true)
        case .pinned: cyclePinned(reverse: true)
        }
    }

    private func syncScreenshotWatcher(enabled: Bool) {
        guard !isHeadless else { return }
        if enabled {
            screenshotWatcher.onNewScreenshot = { [weak self] url in
                guard let self, let data = try? Data(contentsOf: url) else { return }
                let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension.lowercased()
                let blob = self.storage.writeBlob(data, ext: ext)
                let item = ClipItem(
                    id: UUID().uuidString,
                    timestamp: Date().timeIntervalSince1970,
                    kind: .image,
                    text: nil,
                    rtfBase64: nil,
                    html: nil,
                    blobFile: blob,
                    filePaths: [url.path],
                    groupChildren: [],
                    primaryTag: .image,
                    tags: [.image],
                    detectedColorHex: nil,
                    isPinned: false,
                    collections: self.activeCollectionArray(),
                    sourceAppName: "Screenshot",
                    sourceBundleID: "com.apple.screencaptureui",
                    ocrText: nil,
                    aiFields: nil,
                    aiDescription: nil,
                    pasteCount: 0,
                    lastPastedAt: nil,
                    userNote: nil
                )
                self.insertCapturedItem(item, showToast: true)
                self.stageImage(data)
            }
            screenshotWatcher.start()
        } else {
            screenshotWatcher.stop()
        }
    }

    @MainActor
    private func ensureWindowManager() {
        guard windowManager == nil else { return }
        let wm = ClipRingWindowManager(storage: storage)
        wm.onSelectItem = { [weak self] idx in
            self?.lock.withLock { self?.selectedIndex = idx }
            self?.syncUI()
        }
        wm.onCommit = { [weak self] in _ = self?.commitCurrentSelection(stageOnly: false) }
        wm.onDismiss = { [weak self] in self?.dismissRing(playTone: false) }
        wm.onSelectCollection = { [weak self] col in _ = self?.switchCollection(name: col) }
        wm.onSelectTag = { [weak self] tag in
            self?.lock.withLock {
                self?.tagFilter = tag
                self?.selectedIndex = 0
            }
            self?.syncUI()
        }
        wm.onSelectTransform = { [weak self] idx in
            self?.lock.withLock { self?.transformIndex = idx }
            _ = self?.commitCurrentSelection(stageOnly: false)
        }
        wm.onSelectDetail = { [weak self] idx in
            self?.lock.withLock { self?.detailIndex = idx }
            _ = self?.commitCurrentSelection(stageOnly: false)
        }
        wm.onSelectSimilar = { [weak self] idx in
            self?.lock.withLock { self?.similarIndex = idx }
            _ = self?.commitCurrentSelection(stageOnly: false)
        }
        wm.onCopyReference = { [weak self] in
            guard let self else { return }
            let item: ClipItem? = self.lock.withLock {
                guard self.referenceIndex >= 0 && self.referenceIndex < self.referenceItems.count else { return nil }
                return self.referenceItems[self.referenceIndex]
            }
            if let item {
                _ = self.deliverItem(item, stageOnly: true)
                self.windowManager?.showToast("Copied reference")
            }
        }
        wm.onCloseReference = { [weak self] in self?.closeCurrentReference() }
        wm.onStepReference = { [weak self] delta in self?.stepReference(delta) }
        windowManager = wm
    }

    @MainActor
    private func scheduleAutoDismiss(seconds: Int) {
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
        guard seconds > 0 else { return }
        autoDismissTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(seconds), repeats: false) { [weak self] _ in
            self?.dismissRing(playTone: false)
        }
    }

    @MainActor
    private func startPollingLocked() {
        stopPolling()
        lastChangeCount = NSPasteboard.general.changeCount
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            self?.pollPasteboard()
        }
    }

    @MainActor
    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func pollPasteboard() {
        let pb = NSPasteboard.general
        let current = pb.changeCount
        let shouldCheck: Bool = lock.withLock {
            guard settings.enabled, !isSimulatingPaste, current != lastChangeCount else { return false }
            lastChangeCount = current
            return true
        }
        guard shouldCheck else { return }
        if let types = pb.types, ContentDetector.shouldIgnorePasteboard(types: types) { return }

        let frontApp = NSWorkspace.shared.frontmostApplication
        let bundleID = frontApp?.bundleIdentifier
        let appName = frontApp?.localizedName
        if let bundleID, lock.withLock({ settings.excludedBundleIDs.contains(bundleID) }) { return }

        let cfg = lock.withLock { settings }
        let now = Date().timeIntervalSince1970

        if cfg.captureFiles,
           let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            let paths = urls.map(\.path)
            let detected = ContentDetector.detectFiles(paths)
            let item = ClipItem(
                id: UUID().uuidString, timestamp: now, kind: paths.count > 1 ? .files : .file,
                text: nil, rtfBase64: nil, html: nil, blobFile: nil, filePaths: paths, groupChildren: [],
                primaryTag: detected.primary, tags: detected.tags, detectedColorHex: nil, isPinned: false,
                collections: activeCollectionArray(), sourceAppName: appName, sourceBundleID: bundleID,
                ocrText: nil, aiFields: nil, aiDescription: nil, pasteCount: 0, lastPastedAt: nil, userNote: nil
            )
            insertCapturedItem(item, showToast: true)
            return
        }

        if let svgData = pb.data(forType: NSPasteboard.PasteboardType("public.svg-image")),
           let svgText = String(data: svgData, encoding: .utf8) {
            let blob = storage.writeBlob(svgData, ext: "svg")
            let item = ClipItem(
                id: UUID().uuidString, timestamp: now, kind: .svg, text: svgText, rtfBase64: nil, html: nil,
                blobFile: blob, filePaths: [], groupChildren: [], primaryTag: .svg, tags: [.svg],
                detectedColorHex: nil, isPinned: false, collections: activeCollectionArray(),
                sourceAppName: appName, sourceBundleID: bundleID, ocrText: nil, aiFields: nil, aiDescription: nil,
                pasteCount: 0, lastPastedAt: nil, userNote: nil
            )
            insertCapturedItem(item, showToast: true)
            return
        }

        if let imgData = pb.data(forType: .png) ?? pb.data(forType: .tiff), !imgData.isEmpty {
            let pngData: Data
            if let rep = NSBitmapImageRep(data: imgData),
               let encoded = rep.representation(using: .png, properties: [:]) {
                pngData = encoded
            } else {
                pngData = imgData
            }
            let blob = storage.writeBlob(pngData, ext: "png")
            let item = ClipItem(
                id: UUID().uuidString, timestamp: now, kind: .image, text: nil, rtfBase64: nil, html: nil,
                blobFile: blob, filePaths: [], groupChildren: [], primaryTag: .image, tags: [.image],
                detectedColorHex: nil, isPinned: false, collections: activeCollectionArray(),
                sourceAppName: appName, sourceBundleID: bundleID, ocrText: nil, aiFields: nil, aiDescription: nil,
                pasteCount: 0, lastPastedAt: nil, userNote: nil
            )
            insertCapturedItem(item, showToast: true)
            return
        }

        if let text = pb.string(forType: .string), !text.isEmpty {
            let rtfB64 = cfg.captureRichText ? pb.data(forType: .rtf)?.base64EncodedString() : nil
            let html = cfg.captureRichText ? pb.string(forType: .html) : nil
            let detected = ContentDetector.detectText(text, hasRichText: rtfB64 != nil, hasHTML: html != nil)
            let kind: ClipContentKind = rtfB64 != nil ? .richText : (html != nil ? .html : .text)
            let item = ClipItem(
                id: UUID().uuidString, timestamp: now, kind: kind, text: text, rtfBase64: rtfB64, html: html,
                blobFile: nil, filePaths: [], groupChildren: [], primaryTag: detected.primary, tags: detected.tags,
                detectedColorHex: detected.colorHex, isPinned: false, collections: activeCollectionArray(),
                sourceAppName: appName, sourceBundleID: bundleID, ocrText: nil, aiFields: nil, aiDescription: nil,
                pasteCount: 0, lastPastedAt: nil, userNote: nil
            )
            insertCapturedItem(item, showToast: true)
        }
    }

    @MainActor
    private func installAppActivationObserver() {
        removeAppActivationObserver()
        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bundleID = app.bundleIdentifier else { return }
            let matchIdx: Int? = self.lock.withLock {
                guard self.settings.referenceAppAffinity, !self.referenceItems.isEmpty else { return nil }
                return self.referenceItems.firstIndex { self.referenceOwners[$0.id] == bundleID }
            }
            if let matchIdx {
                self.lock.withLock { self.referenceIndex = matchIdx }
                self.syncUI()
                MainActor.assumeIsolated {
                    self.windowManager?.state.referenceCollapsed = false
                    self.windowManager?.syncReferencePanel()
                }
            }
        }
    }

    @MainActor
    private func removeAppActivationObserver() {
        if let obs = appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            appActivationObserver = nil
        }
    }

    @MainActor
    private func startEventTapIfPermitted() {
        guard eventTap == nil, Self.hasAccessibilityPermission else { return }
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let ctrl = Unmanaged<ClipRingController>.fromOpaque(userInfo).takeUnretainedValue()
                return ctrl.handleCGEvent(type: type, event: event)
            },
            userInfo: refcon
        ) else { return }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        lock.withLock {
            eventTap = tap
            runLoopSource = source
        }
    }

    @MainActor
    private func stopEventTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            CFMachPortInvalidate(tap)
        }
        lock.withLock {
            eventTap = nil
            runLoopSource = nil
        }
    }

    private func cancelHoldTimersLocked() {
        vHoldWork?.cancel(); vHoldWork = nil; vHoldFired = false
        pHoldWork?.cancel(); pHoldWork = nil; pHoldFired = false
        xHoldWork?.cancel(); xHoldWork = nil; xHoldFired = false
        dHoldWork?.cancel(); dHoldWork = nil; dHoldFired = false
    }

    private func handleCGEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = lock.withLock({ eventTap }) { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }

        let (enabled, simulating, blocked) = lock.withLock {
            (settings.enabled, isSimulatingPaste, settings.pasteBlockedBundleIDs)
        }
        guard enabled, !simulating else { return Unmanaged.passUnretained(event) }
        if let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, blocked.contains(front) {
            return Unmanaged.passUnretained(event)
        }

        let flags = event.flags
        let cmdNow = flags.contains(.maskCommand)
        let shift = flags.contains(.maskShift)
        let option = flags.contains(.maskAlternate)
        let control = flags.contains(.maskControl)

        if type == .flagsChanged {
            let wasCmd = lock.withLock { () -> Bool in
                let prev = cmdIsDown
                cmdIsDown = cmdNow
                return prev
            }
            if wasCmd && !cmdNow {
                let wasPending = lock.withLock { () -> Bool in
                    let p = pendingFirstOpen
                    pendingFirstOpenWork?.cancel()
                    pendingFirstOpenWork = nil
                    pendingFirstOpen = false
                    return p
                }
                if wasPending {
                    simulatePasteCommand()
                    return Unmanaged.passUnretained(event)
                }
                if lock.withLock({ isRingOpen && !isPinnedOpen }) {
                    _ = commitCurrentSelection(stageOnly: false)
                }
            }
            return Unmanaged.passUnretained(event)
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        if type == .keyDown {
            let ringOpen = lock.withLock { isRingOpen }

            if !ringOpen {
                if keyCode == 9 && cmdNow && !control {
                    if isRepeat { return nil }
                    if lock.withLock({ pendingFirstOpen }) {
                        lock.withLock {
                            pendingFirstOpenWork?.cancel()
                            pendingFirstOpenWork = nil
                            pendingFirstOpen = false
                        }
                        openRing(pinned: false)
                        stepSelection(delta: shift ? -1 : 1)
                        return nil
                    }
                    let delayMs = lock.withLock { settings.openDelayMs }
                    if delayMs <= 0 {
                        openRing(pinned: false)
                        return nil
                    }
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        let shouldOpen = self.lock.withLock { () -> Bool in
                            guard self.pendingFirstOpen, self.cmdIsDown else { return false }
                            self.pendingFirstOpen = false
                            return true
                        }
                        if shouldOpen {
                            self.openRing(pinned: false)
                        }
                    }
                    let holdWork = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        let pinIt = self.lock.withLock { () -> Bool in
                            guard self.cmdIsDown else { return false }
                            self.vHoldFired = true
                            self.pendingFirstOpenWork?.cancel()
                            self.pendingFirstOpen = false
                            return true
                        }
                        if pinIt {
                            self.openRing(pinned: true)
                        }
                    }
                    lock.withLock {
                        cmdIsDown = true
                        pendingFirstOpen = true
                        pendingFirstOpenWork = work
                        vHoldFired = false
                        vHoldWork = holdWork
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: work)
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(max(360, delayMs + 220)), execute: holdWork)
                    return nil
                }
                return Unmanaged.passUnretained(event)
            }

            if isRepeat { return nil }

            let searchActive = lock.withLock { isSearchActive }
            if searchActive {
                if keyCode == 53 {
                    _ = handleSyntheticAction(key: "escape")
                    return nil
                }
                if keyCode == 36 || keyCode == 76 {
                    _ = handleSyntheticAction(key: "return")
                    return nil
                }
                if keyCode == 51 {
                    _ = handleSyntheticAction(key: "backspace")
                    return nil
                }
                if !cmdNow, let chars = eventCharacters(event), !chars.isEmpty {
                    _ = handleSyntheticAction(key: "char", textChar: chars)
                    return nil
                }
                return nil
            }

            switch keyCode {
            case 9:
                let holdWork = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.lock.withLock { self.vHoldFired = true }
                    self.toggleMarkCurrent()
                }
                lock.withLock {
                    vHoldWork?.cancel()
                    vHoldFired = false
                    vHoldWork = holdWork
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300), execute: holdWork)
                return nil
            case 49:
                let now = ProcessInfo.processInfo.systemUptime
                let isDouble = lock.withLock { () -> Bool in
                    let delta = now - lastSpaceTapAt
                    lastSpaceTapAt = now
                    return delta < 0.34
                }
                _ = handleSyntheticAction(key: "space", doubleTap: isDouble)
                return nil
            case 7:
                let holdWork = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.lock.withLock {
                        self.xHoldFired = true
                        self.sideStage = .none
                    }
                    self.syncUI()
                }
                lock.withLock {
                    xHoldWork?.cancel()
                    xHoldFired = false
                    xHoldWork = holdWork
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(320), execute: holdWork)
                return nil
            case 2:
                let holdWork = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.lock.withLock { self.dHoldFired = true }
                    self.toggleMarkCurrentDetail()
                }
                lock.withLock {
                    dHoldWork?.cancel()
                    dHoldFired = false
                    dHoldWork = holdWork
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(320), execute: holdWork)
                return nil
            case 35:
                let holdWork = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.lock.withLock { self.pHoldFired = true }
                    if let item = self.currentSelectedItem() {
                        _ = self.setPinned(itemID: item.id, pinned: nil)
                    }
                }
                lock.withLock {
                    pHoldWork?.cancel()
                    pHoldFired = false
                    pHoldWork = holdWork
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(320), execute: holdWork)
                return nil
            case 15: _ = handleSyntheticAction(key: "r", shift: shift); return nil
            case 11: _ = handleSyntheticAction(key: "b"); return nil
            case 8:  _ = handleSyntheticAction(key: "c"); return nil
            case 5:  _ = handleSyntheticAction(key: "g"); return nil
            case 3:  _ = handleSyntheticAction(key: "f"); return nil
            case 50: _ = handleSyntheticAction(key: "grave", shift: shift); return nil
            case 51, 117: _ = handleSyntheticAction(key: "delete"); return nil
            case 53: _ = handleSyntheticAction(key: "escape"); return nil
            case 36, 76: _ = handleSyntheticAction(key: "return"); return nil
            case 18: _ = handleSyntheticAction(key: "1"); return nil
            case 19: _ = handleSyntheticAction(key: "2"); return nil
            case 20: _ = handleSyntheticAction(key: "3"); return nil
            case 21: _ = handleSyntheticAction(key: "4"); return nil
            case 23: _ = handleSyntheticAction(key: "5"); return nil
            case 22: _ = handleSyntheticAction(key: "6"); return nil
            case 26: _ = handleSyntheticAction(key: "7"); return nil
            case 28: _ = handleSyntheticAction(key: "8"); return nil
            case 25: _ = handleSyntheticAction(key: "9"); return nil
            default:
                return nil
            }
        }

        if type == .keyUp {
            let ringOpen = lock.withLock { isRingOpen }
            if keyCode == 9 {
                let fired = lock.withLock { () -> Bool in
                    vHoldWork?.cancel(); vHoldWork = nil
                    let f = vHoldFired; vHoldFired = false; return f
                }
                if ringOpen && !fired {
                    stepSelection(delta: shift ? -1 : (option ? 5 : 1))
                }
                return ringOpen ? nil : Unmanaged.passUnretained(event)
            }
            guard ringOpen else { return Unmanaged.passUnretained(event) }
            if keyCode == 7 {
                let fired = lock.withLock { () -> Bool in
                    xHoldWork?.cancel(); xHoldWork = nil
                    let f = xHoldFired; xHoldFired = false; return f
                }
                if !fired { cycleTransformPanel(reverse: shift) }
                return nil
            }
            if keyCode == 2 {
                let fired = lock.withLock { () -> Bool in
                    dHoldWork?.cancel(); dHoldWork = nil
                    let f = dHoldFired; dHoldFired = false; return f
                }
                if !fired { cycleDetailsPanel(reverse: shift) }
                return nil
            }
            if keyCode == 35 {
                let fired = lock.withLock { () -> Bool in
                    pHoldWork?.cancel(); pHoldWork = nil
                    let f = pHoldFired; pHoldFired = false; return f
                }
                if !fired { cyclePinned(reverse: shift) }
                return nil
            }
            return nil
        }

        return Unmanaged.passUnretained(event)
    }

    private func eventCharacters(_ event: CGEvent) -> String? {
        var len = 0
        var chars = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &len, unicodeString: &chars)
        guard len > 0 else { return nil }
        return String(utf16CodeUnits: chars, count: len)
    }

    private func syncUIAfterUnlock() {
        DispatchQueue.main.async { [weak self] in self?.syncUI() }
    }

    private func syncUI() {
        guard !isHeadless else { return }
        let snap = lock.withLock {
            (
                ringVisible: isRingOpen,
                pinnedOpen: isPinnedOpen,
                items: filteredItemsLocked(),
                selectedIndex: selectedIndex,
                markedIDs: markedIDs,
                collections: payload.collections,
                activeCollection: payload.activeCollection,
                tagFilter: tagFilter,
                searchActive: isSearchActive,
                searchQuery: searchQuery,
                sideStage: sideStage,
                transforms: activeTransforms,
                transformIndex: transformIndex,
                details: activeDetails,
                detailIndex: detailIndex,
                markedDetailIndices: markedDetailIndices,
                detailsAnalyzingAI: detailsAnalyzingAI,
                similarItems: activeSimilar,
                similarIndex: similarIndex,
                showHints: settings.showHints,
                showColorSwatches: settings.showColorSwatches,
                statusLine: statusLine,
                referenceItems: referenceItems,
                referenceIndex: referenceIndex,
                referenceAppAffinity: settings.referenceAppAffinity
            )
        }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let wm = self.windowManager else { return }
                wm.state.isRingVisible = snap.ringVisible
                wm.state.isPinnedOpen = snap.pinnedOpen
                wm.state.items = snap.items
                wm.state.selectedIndex = snap.selectedIndex
                wm.state.markedIDs = snap.markedIDs
                wm.state.collections = snap.collections
                wm.state.activeCollection = snap.activeCollection
                wm.state.tagFilter = snap.tagFilter
                wm.state.isSearchActive = snap.searchActive
                wm.state.searchQuery = snap.searchQuery
                wm.state.sideStage = snap.sideStage
                wm.state.transforms = snap.transforms
                wm.state.transformIndex = snap.transformIndex
                wm.state.detailFields = snap.details
                wm.state.detailIndex = snap.detailIndex
                wm.state.markedDetailIndices = snap.markedDetailIndices
                wm.state.detailsAnalyzingAI = snap.detailsAnalyzingAI
                wm.state.similarItems = snap.similarItems
                wm.state.similarIndex = snap.similarIndex
                wm.state.showHints = snap.showHints
                wm.state.showColorSwatches = snap.showColorSwatches
                wm.state.statusLine = snap.statusLine
                wm.state.referenceItems = snap.referenceItems
                wm.state.referenceIndex = snap.referenceIndex
                wm.state.referenceAppAffinity = snap.referenceAppAffinity
                wm.syncSidePanel()
            }
        }
    }
}
