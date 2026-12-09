import Foundation

typealias JSON = [String: Any]

private let keysInstructions = "When the user wants to turn mechanical keyboard sounds on or off, switch between mechanical switches (Everglide Oreo, Everglide Crystal Purple, CherryMX Black PBT, CherryMX Red ABS, CherryMX Brown PBT, CherryMX Blue PBT, Topre Purple Hybrid PBT, or custom WAV packs), adjust typing volume, toggle mouse clicks, scroll haptics, spatial audio, or sleep triggers, preview a switch sound, or check typing stats, call the friday_keys_* tools. Use friday_keys_configure to change settings, friday_keys_preview to play a short typing sample, friday_keys_packs to list or import custom WAV packs, friday_keys_stats for keystroke counts, and friday_keys_status to inspect current state."

final class KeysController {
    static let shared = KeysController()

    private let lock = NSLock()
    private let store = SettingsStore()
    private let engine: KeysAudioEngine
    private let sleepMonitor = SleepTriggerMonitor()
    private let eventMonitor = KeysEventMonitor()
    private var loaded = false

    private init() {
        let savedSwitch = store.settings.activeSwitch
        let customPacks = store.listCustomPacks()
        let initialSwitch: String
        if let resolved = SwitchCatalog.resolve(savedSwitch) {
            initialSwitch = resolved.slug
        } else if customPacks.contains(where: { $0.id == savedSwitch }) {
            initialSwitch = savedSwitch
        } else {
            initialSwitch = SwitchCatalog.defaultSlug
        }
        if initialSwitch != savedSwitch {
            store.settings.activeSwitch = initialSwitch
            store.saveSettings()
        }
        let initialCustom = customPacks.first { $0.id == initialSwitch }
        let bank = SoundBankBuilder.build(switchID: initialSwitch, customPack: initialCustom)
        self.engine = KeysAudioEngine(initialBank: bank)
    }

    func load() -> JSON {
        lock.lock()
        loaded = true
        let settings = store.settings
        lock.unlock()

        sleepMonitor.start { [weak self] in
            self?.currentSettings() ?? KeysSettings()
        }
        if settings.enabled {
            engine.start(outputDeviceUID: settings.outputDevice)
        }
        let tapActive = startMonitorIfPermitted()
        return [
            "ok": true,
            "enabled": settings.enabled,
            "switch": settings.activeSwitch,
            "input_monitoring": KeysEventMonitor.hasInputMonitoringPermission,
            "tap_active": tapActive
        ]
    }

    func unload() -> JSON {
        lock.lock()
        loaded = false
        lock.unlock()
        eventMonitor.stop()
        sleepMonitor.stop()
        engine.stop()
        store.flushStats()
        return [:]
    }

    func handleEvent(name: String, payload: JSON) -> JSON {
        switch name {
        case "voice_state":
            let active = (payload["active"] as? Bool) ?? false
            sleepMonitor.setFridayVoiceActive(active)
        case "sleep_signal":
            sleepMonitor.applySignal(payload)
        default:
            break
        }
        return sleepMonitor.snapshot().toJSON(for: currentSettings())
    }

    func status() -> JSON {
        let settings = currentSettings()
        let customPacks = store.listCustomPacks()
        let switches = SwitchCatalog.builtIn.map { $0.toJSON() } + customPacks.map { $0.toJSON() }
        let sleepInfo = sleepMonitor.snapshot().toJSON(for: settings)
        let hasPermission = KeysEventMonitor.hasInputMonitoringPermission
        if hasPermission && loaded && !eventMonitor.isRunning {
            _ = startMonitorIfPermitted()
        }
        return [
            "loaded": loaded,
            "settings": settings.toJSON(),
            "sleep": sleepInfo,
            "input_monitoring": hasPermission,
            "tap_active": eventMonitor.isRunning,
            "switches": switches,
            "output_devices": KeysAudioEngine.listOutputDevices().map { $0.toJSON() },
            "packs_dir": store.packsDir.path,
            "stats": store.stats.toJSON()
        ]
    }

    func configure(_ args: JSON) -> JSON {
        if args["open_input_monitoring_settings"] as? Bool == true {
            KeysEventMonitor.openInputMonitoringSettings()
            return status()
        }

        var switchChanged = false
        var outputChanged = false
        var targetSwitch: String?

        if let rawSwitch = args["switch"] as? String, !rawSwitch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let norm = SwitchCatalog.normalize(rawSwitch)
            if let builtIn = SwitchCatalog.resolve(rawSwitch) {
                targetSwitch = builtIn.slug
            } else if let custom = store.listCustomPacks().first(where: { $0.id == norm || SwitchCatalog.normalize($0.name) == norm }) {
                targetSwitch = custom.id
            } else {
                let valid = SwitchCatalog.builtIn.map(\.slug).joined(separator: ", ")
                return ["error": "Unknown switch '\(rawSwitch)'. Available built-in switches: \(valid)."]
            }
        }

        lock.lock()
        if let v = args["enabled"] as? Bool { store.settings.enabled = v }
        if let s = targetSwitch, s != store.settings.activeSwitch {
            store.settings.activeSwitch = s
            switchChanged = true
        }
        if let v = (args["volume"] as? NSNumber)?.doubleValue {
            store.settings.volume = max(0, min(1, v))
        }
        if let v = (args["pitch_variation"] as? NSNumber)?.doubleValue {
            store.settings.pitchVariation = max(0, min(1, v))
        }
        if let v = args["spatial_audio"] as? Bool { store.settings.spatialAudio = v }
        if let v = args["mouse_clicks"] as? Bool { store.settings.mouseClicks = v }
        if let v = args["scroll_sounds"] as? Bool { store.settings.scrollSounds = v }
        if let v = args["scroll_haptics"] as? Bool { store.settings.scrollHaptics = v }
        if let v = args["sleep_on_voice"] as? Bool { store.settings.sleepOnVoice = v }
        if let v = args["sleep_on_mic"] as? Bool { store.settings.sleepOnMic = v }
        if let v = args["sleep_on_screen_share"] as? Bool { store.settings.sleepOnScreenShare = v }
        if let v = args["sleep_on_focus"] as? Bool { store.settings.sleepOnFocus = v }
        if let v = args["sleep_on_media"] as? Bool { store.settings.sleepOnMedia = v }
        if let v = args["output_device"] as? String, v != store.settings.outputDevice {
            store.settings.outputDevice = v
            outputChanged = true
        }
        let updated = store.settings
        let isLoaded = loaded
        lock.unlock()

        store.saveSettings()

        if switchChanged {
            let custom = store.listCustomPacks().first { $0.id == updated.activeSwitch }
            engine.updateBank(SoundBankBuilder.build(switchID: updated.activeSwitch, customPack: custom))
        }
        if outputChanged {
            engine.setOutputDevice(updated.outputDevice)
        }
        if isLoaded {
            if updated.enabled {
                engine.start(outputDeviceUID: updated.outputDevice)
                _ = startMonitorIfPermitted()
            } else {
                engine.stop()
            }
        }

        return status()
    }

    func preview(_ args: JSON) -> JSON {
        let settings = currentSettings()
        let requested = (args["switch"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var slug = settings.activeSwitch
        var tempBank: SoundBankSnapshot?

        if !requested.isEmpty {
            let norm = SwitchCatalog.normalize(requested)
            if let spec = SwitchCatalog.resolve(requested) {
                slug = spec.slug
                if slug != settings.activeSwitch {
                    tempBank = SoundBankBuilder.build(switchID: slug, customPack: nil)
                }
            } else if let custom = store.listCustomPacks().first(where: { $0.id == norm || SwitchCatalog.normalize($0.name) == norm }) {
                slug = custom.id
                if slug != settings.activeSwitch {
                    tempBank = SoundBankBuilder.build(switchID: custom.id, customPack: custom)
                }
            } else {
                return ["error": "Unknown switch '\(requested)'."]
            }
        }

        let volume = Float(max(0.25, (args["volume"] as? NSNumber)?.doubleValue ?? settings.volume))
        let pitchVar = Float(settings.pitchVariation)
        let spatial = settings.spatialAudio
        let silent = (args["silent"] as? Bool) ?? false

        let riff: [(Int64, Double)] = [
            (40, 0.00), (37, 0.11), (0, 0.22), (8, 0.34), (40, 0.45),
            (49, 0.60), (36, 0.78)
        ]

        if !silent {
            engine.start(outputDeviceUID: settings.outputDevice)
            let previousSlug = settings.activeSwitch
            if let tempBank { engine.updateBank(tempBank) }
            let restoreNeeded = tempBank != nil
            let audio = engine
            let packs = store.listCustomPacks()
            for (code, delay) in riff {
                let zone = KeyboardLayout.classify(keyCode: code)
                let pan = KeyboardLayout.spatialPan(keyCode: code)
                DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + delay) {
                    audio.triggerKey(keyCode: code, zone: zone, isDown: true, pan: pan, volume: volume, pitchVariation: pitchVar, spatial: spatial)
                }
                DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + delay + 0.075) {
                    audio.triggerKey(keyCode: code, zone: zone, isDown: false, pan: pan, volume: volume, pitchVariation: pitchVar, spatial: spatial)
                }
            }
            if restoreNeeded {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.25) { [weak self] in
                    guard let self, self.currentSettings().activeSwitch == previousSlug else { return }
                    let custom = packs.first { $0.id == previousSlug }
                    audio.updateBank(SoundBankBuilder.build(switchID: previousSlug, customPack: custom))
                }
            }
        }

        let display = SwitchCatalog.resolve(slug)?.fullName ?? slug
        return [
            "ok": true,
            "switch": slug,
            "name": display,
            "keystrokes_played": riff.count,
            "silent": silent
        ]
    }

    func statsTool(_ args: JSON) -> JSON {
        if args["reset"] as? Bool == true {
            return store.resetStats().toJSON()
        }
        return store.stats.toJSON()
    }

    func packsTool(_ args: JSON) -> JSON {
        let action = (args["action"] as? String ?? "list").lowercased()
        if action == "import" {
            guard let path = args["path"] as? String, !path.isEmpty else {
                return ["error": "Provide 'path' to a folder containing WAV/audio files to import."]
            }
            do {
                let imported = try store.importPack(from: path, id: args["id"] as? String)
                return [
                    "ok": true,
                    "imported": imported.toJSON(),
                    "packs_dir": store.packsDir.path
                ]
            } catch {
                return ["error": error.localizedDescription]
            }
        }
        return [
            "built_in": SwitchCatalog.builtIn.map { $0.toJSON() },
            "custom": store.listCustomPacks().map { $0.toJSON() },
            "packs_dir": store.packsDir.path
        ]
    }

    func settingsReply() -> JSON {
        ["settings": settingsItems()]
    }

    func setSetting(key: String, value: Any?) -> JSON {
        let result: JSON
        switch key {
        case "preview":
            result = preview(["switch": currentSettings().activeSwitch])
        case "open_input_monitoring_settings":
            result = configure(["open_input_monitoring_settings": true])
        case "reset_stats":
            result = statsTool(["reset": true])
        case "switch":
            guard let slug = value as? String else {
                return ["settings": settingsItems(), "error": "Switch must be a string."]
            }
            result = configure(["switch": slug])
        case "volume", "pitch_variation":
            guard let num = (value as? NSNumber)?.doubleValue else {
                return ["settings": settingsItems(), "error": "\(key) must be a number."]
            }
            result = configure([key: num / 100.0])
        case "enabled", "spatial_audio", "mouse_clicks", "scroll_sounds", "scroll_haptics",
             "sleep_on_voice", "sleep_on_mic", "sleep_on_screen_share", "sleep_on_focus", "sleep_on_media":
            guard let flag = value as? Bool else {
                return ["settings": settingsItems(), "error": "\(key) must be a boolean."]
            }
            result = configure([key: flag])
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
        let s = currentSettings()
        let sleepInfo = sleepMonitor.snapshot()
        let statusText: String
        if !s.enabled {
            statusText = "Muted"
        } else if let reason = sleepInfo.reason(for: s) {
            statusText = "Sleeping · \(reason)"
        } else {
            statusText = "Active"
        }
        let customPacks = store.listCustomPacks()
        let switchOptions: [JSON] = SwitchCatalog.builtIn.map {
            ["value": $0.slug, "label": $0.fullName]
        } + customPacks.map {
            ["value": $0.id, "label": $0.name]
        }

        var items: [JSON] = [
            ["key": "status", "label": "Status", "type": "status", "value": statusText],
            ["key": "enabled", "label": "Sound", "type": "toggle", "value": s.enabled],
            ["key": "preview", "label": "Preview", "type": "button", "detail": "Play a short typing sample"],
        ]
        if !KeysEventMonitor.hasInputMonitoringPermission {
            items.append([
                "key": "open_input_monitoring_settings",
                "label": "Open Settings",
                "type": "button",
                "detail": "Allow Input Monitoring so Friday Keys hears your keyboard everywhere",
            ])
        }
        items.append(contentsOf: [
            ["key": "switch", "label": "Switch", "type": "choice", "value": s.activeSwitch, "options": switchOptions, "section": "Sound"],
            ["key": "volume", "label": "Volume", "type": "slider", "value": Int((s.volume * 100).rounded()), "min": 0, "max": 100, "step": 5, "unit": "%", "section": "Sound"],
            ["key": "pitch_variation", "label": "Pitch variation", "type": "slider", "value": Int((s.pitchVariation * 100).rounded()), "min": 0, "max": 100, "step": 5, "unit": "%", "section": "Sound"],
            ["key": "spatial_audio", "label": "Spatial audio", "type": "toggle", "value": s.spatialAudio, "section": "Sound"],
            ["key": "mouse_clicks", "label": "Mouse clicks", "type": "toggle", "value": s.mouseClicks, "section": "Sound"],
            ["key": "scroll_sounds", "label": "Scroll sounds", "type": "toggle", "value": s.scrollSounds, "section": "Sound"],
            ["key": "scroll_haptics", "label": "Scroll haptics", "type": "toggle", "value": s.scrollHaptics, "section": "Sound"],
            ["key": "sleep_on_voice", "label": "Friday Voice", "type": "toggle", "value": s.sleepOnVoice, "section": "Sleep on"],
            ["key": "sleep_on_mic", "label": "Microphone", "type": "toggle", "value": s.sleepOnMic, "section": "Sleep on"],
            ["key": "sleep_on_screen_share", "label": "Screen Share", "type": "toggle", "value": s.sleepOnScreenShare, "section": "Sleep on"],
            ["key": "sleep_on_focus", "label": "Focus", "type": "toggle", "value": s.sleepOnFocus, "section": "Sleep on"],
            ["key": "sleep_on_media", "label": "Media", "type": "toggle", "value": s.sleepOnMedia, "section": "Sleep on"],
            [
                "key": "today_stats",
                "label": "Today",
                "type": "status",
                "value": "\(store.stats.todayKeystrokes) keys, \(store.stats.todayClicks) clicks, \(store.stats.todayScrolls) scrolls",
                "section": "Stats",
            ],
            ["key": "reset_stats", "label": "Reset", "type": "button", "detail": "Reset typing, click, and scroll counters", "section": "Stats"],
        ])
        return items
    }

    private func currentSettings() -> KeysSettings {
        lock.lock()
        defer { lock.unlock() }
        return store.settings
    }

    private func startMonitorIfPermitted() -> Bool {
        eventMonitor.start(handlers: KeysEventMonitor.Handlers(
            onKey: { [weak self] code, isDown in
                guard let self else { return }
                let s = self.currentSettings()
                guard s.enabled, !self.sleepMonitor.isSleeping(for: s) else { return }
                let zone = KeyboardLayout.classify(keyCode: code)
                let pan = KeyboardLayout.spatialPan(keyCode: code)
                self.engine.triggerKey(
                    keyCode: code,
                    zone: zone,
                    isDown: isDown,
                    pan: pan,
                    volume: Float(s.volume),
                    pitchVariation: Float(s.pitchVariation),
                    spatial: s.spatialAudio
                )
                if isDown { self.store.recordKeystroke(switchID: s.activeSwitch) }
            },
            onMouse: { [weak self] isDown in
                guard let self else { return }
                let s = self.currentSettings()
                guard s.enabled, s.mouseClicks, !self.sleepMonitor.isSleeping(for: s) else { return }
                self.engine.triggerMouse(isDown: isDown, volume: Float(s.volume), pitchVariation: Float(s.pitchVariation))
                if isDown { self.store.recordClick() }
            },
            onScroll: { [weak self] in
                guard let self else { return }
                let s = self.currentSettings()
                guard s.enabled, s.scrollSounds, !self.sleepMonitor.isSleeping(for: s) else { return }
                self.engine.triggerScroll(volume: Float(s.volume), pitchVariation: Float(s.pitchVariation))
                self.store.recordScroll()
            },
            shouldHapticScroll: { [weak self] in
                guard let self else { return false }
                let s = self.currentSettings()
                return s.enabled && s.scrollHaptics && !self.sleepMonitor.isSleeping(for: s)
            }
        ))
    }
}

private func describeReply() -> JSON {
    [
        "instructions": keysInstructions,
        "tools": [
            [
                "name": "friday_keys_status",
                "description": "Inspect Friday Keys mechanical keyboard sound state: enabled flag, active switch, volume, sleep trigger status, Input Monitoring permission, all available switches, output devices, and stats.",
                "parameters": ["type": "object", "properties": [:]]
            ],
            [
                "name": "friday_keys_configure",
                "description": "Configure Friday Keys settings: toggle sound on/off, switch between the 7 built-in mechanical switches or custom WAV packs, set volume or pitch variation, toggle spatial audio, mouse clicks, scroll sounds, scroll haptics, sleep triggers, or output device.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "enabled": ["type": "boolean", "description": "Turn Friday Keys keyboard sounds on or off."],
                        "switch": ["type": "string", "description": "Switch slug or name: eg-oreo, eg-crystal-purple, cherrymx-black-pbt, cherrymx-red-abs, cherrymx-brown-pbt, cherrymx-blue-pbt, topre-purple-hybrid-pbt, or a custom pack id."],
                        "volume": ["type": "number", "description": "Volume from 0.0 to 1.0."],
                        "pitch_variation": ["type": "number", "description": "Pitch randomization intensity from 0.0 to 1.0."],
                        "spatial_audio": ["type": "boolean", "description": "Pan key sounds left-to-right across the keyboard."],
                        "mouse_clicks": ["type": "boolean", "description": "Play microswitch click sounds on mouse press and release."],
                        "scroll_sounds": ["type": "boolean", "description": "Play subtle detent tick sounds while scrolling."],
                        "scroll_haptics": ["type": "boolean", "description": "Trigger subtle macOS trackpad haptic ticks while scrolling."],
                        "sleep_on_voice": ["type": "boolean", "description": "Auto-mute while Friday is listening or speaking."],
                        "sleep_on_mic": ["type": "boolean", "description": "Auto-mute while another app is using the microphone."],
                        "sleep_on_screen_share": ["type": "boolean", "description": "Auto-mute while sharing your screen."],
                        "sleep_on_focus": ["type": "boolean", "description": "Auto-mute while Focus / Do Not Disturb is active."],
                        "sleep_on_media": ["type": "boolean", "description": "Auto-mute while other media audio is playing."],
                        "output_device": ["type": "string", "description": "Audio output device UID or name, or empty string for System Default."],
                        "open_input_monitoring_settings": ["type": "boolean", "description": "Open macOS System Settings to Input Monitoring."]
                    ]
                ]
            ],
            [
                "name": "friday_keys_preview",
                "description": "Play a short mechanical typing preview riff for the current or requested switch.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "switch": ["type": "string", "description": "Optional switch slug or name to preview."],
                        "volume": ["type": "number", "description": "Optional preview volume from 0.0 to 1.0."],
                        "silent": ["type": "boolean", "description": "Dry-run without audio output (for automated tests)."]
                    ]
                ]
            ],
            [
                "name": "friday_keys_stats",
                "description": "Read or reset Friday Keys typing, click, and scroll statistics.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "reset": ["type": "boolean", "description": "Reset all typing counters to zero."]
                    ]
                ]
            ],
            [
                "name": "friday_keys_packs",
                "description": "List built-in and custom WAV switch sound packs, or import a local folder of open-licensed WAV/Mechvibes audio files.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "description": "Either 'list' (default) or 'import'."],
                        "path": ["type": "string", "description": "Local directory path containing WAV files to import."],
                        "id": ["type": "string", "description": "Optional pack slug id for imported pack."]
                    ]
                ]
            ]
        ]
    ]
}

@_cdecl("friday_plugin")
public func fridayPlugin(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let input = (try? JSONSerialization.jsonObject(with: Data(String(cString: request).utf8))) as? JSON ?? [:]
    let reply: JSON
    switch input["op"] as? String {
    case "describe":
        reply = describeReply()
    case "load":
        reply = KeysController.shared.load()
    case "unload":
        reply = KeysController.shared.unload()
    case "settings":
        reply = KeysController.shared.settingsReply()
    case "set":
        let key = (input["key"] as? String) ?? ""
        reply = KeysController.shared.setSetting(key: key, value: input["value"])
    case "event":
        let name = (input["name"] as? String) ?? ""
        let payload = (input["payload"] as? JSON) ?? [:]
        reply = KeysController.shared.handleEvent(name: name, payload: payload)
    case "call":
        let tool = (input["tool"] as? String) ?? ""
        let args = (input["arguments"] as? JSON) ?? [:]
        switch tool {
        case "friday_keys_status": reply = KeysController.shared.status()
        case "friday_keys_configure": reply = KeysController.shared.configure(args)
        case "friday_keys_preview": reply = KeysController.shared.preview(args)
        case "friday_keys_stats": reply = KeysController.shared.statsTool(args)
        case "friday_keys_packs": reply = KeysController.shared.packsTool(args)
        default: reply = ["error": "Unknown Friday Keys tool: \(tool)"]
        }
    default:
        reply = [:]
    }
    let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}
