import AppKit
import Foundation

final class PokeyEngine: @unchecked Sendable {
    static let shared = PokeyEngine()

    private let lock = NSLock()
    private var config: PokeyConfig = PokeyConfig.load()
    private var enabled = false
    private var presentationMode = false
    private var physics = TapPhysics()
    private let sound = PokeySound()
    private var overlay: PokeyOverlay?

    private var hasLiveAppKit: Bool {
        ProcessInfo.processInfo.environment["FRIDAY_POKEY_HEADLESS"] != "1" && NSApp != nil && NSApp.isRunning
    }

    func load() -> JSON {
        if hasLiveAppKit {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.ensureOverlay()
                    self.overlay?.syncVisibility()
                }
            }
        }
        return status()
    }

    func status() -> JSON {
        lock.withLock { statusLocked() }
    }

    func toggle(enabled newEnabled: Bool?, presentationMode newPresentation: Bool?) -> JSON {
        let state = lock.withLock { () -> (Bool, JSON) in
            if let newEnabled {
                enabled = newEnabled
            } else if newPresentation == nil {
                enabled.toggle()
            }
            if let newPresentation {
                presentationMode = newPresentation
                if newPresentation { enabled = true }
            }
            if !enabled {
                presentationMode = false
                physics.reset()
            }
            return (enabled, statusLocked())
        }
        syncUI()
        return state.1
    }

    func configure(_ args: JSON) -> JSON {
        var updated = lock.withLock { config }
        if let raw = args["style"] as? String {
            guard let style = PointerStyle.parse(raw) else {
                return ["error": "Unknown pointer style '\(raw)'. Choose hand, paw, middle, arrow, or friday."]
            }
            updated.style = style
        }
        if let raw = args["color"] as? String {
            guard let hex = PokeyConfig.parseColor(raw) else {
                return ["error": "Invalid color '\(raw)'. Use a #RRGGBB hex code or preset like peach, mint, pink, white, black, or gold."]
            }
            updated.colorHex = hex
        }
        if let num = (args["size"] as? NSNumber)?.doubleValue {
            updated.size = min(2.5, max(0.5, num))
        } else if let raw = args["size"] as? String {
            guard let parsed = PokeyConfig.parseSize(raw) else {
                return ["error": "Unknown size '\(raw)'. Use 0.5-2.5 or shy, normal, large, loud."]
            }
            updated.size = parsed
        }
        if let num = (args["mood"] as? NSNumber)?.doubleValue {
            updated.mood = min(1.0, max(0.0, num))
        } else if let raw = args["mood"] as? String {
            guard let parsed = PokeyConfig.parseMood(raw) else {
                return ["error": "Unknown mood '\(raw)'. Use 0.0-1.0 or shy, polite, playful, chaotic, in_your_face."]
            }
            updated.mood = parsed
        }
        if let flashes = args["flashes"] as? Bool { updated.flashesEnabled = flashes }
        if let raw = args["sound"] as? String {
            guard let (preset, customPath) = SoundPreset.parse(raw) else {
                return ["error": "Unknown sound '\(raw)'. Choose none, knock, tap, pop, slap, boop, or an existing audio file path."]
            }
            updated.sound = preset
            updated.customSoundPath = customPath
            if preset == .none { updated.muted = true }
        }
        if let vol = (args["volume"] as? NSNumber)?.doubleValue { updated.volume = min(1.0, max(0.0, vol)) }
        if let muted = args["muted"] as? Bool { updated.muted = muted }
        if let hk = args["hotkey"] as? String {
            guard HotkeySpec.parse(hk) != nil else { return ["error": "Invalid hotkey '\(hk)'. Example: ctrl+option+p"] }
            updated.toggleHotkey = hk.lowercased()
        }
        if let phk = args["presentation_hotkey"] as? String {
            guard HotkeySpec.parse(phk) != nil else { return ["error": "Invalid presentation hotkey '\(phk)'. Example: ctrl+option+t"] }
            updated.presentationHotkey = phk.lowercased()
        }

        lock.withLock {
            config = updated
            updated.save()
        }
        if let previewPath = args["render_preview_path"] as? String, !previewPath.isEmpty {
            if !PokeyArt.renderPreviewSheet(to: URL(fileURLWithPath: previewPath)) {
                return ["error": "Failed to render preview PNG to \(previewPath)."]
            }
        }
        syncUI()
        return status()
    }

    func poke(_ args: JSON) -> JSON {
        var forced: TapLevel?
        if let raw = args["intensity"] as? String, !raw.isEmpty {
            guard let parsed = TapLevel(rawValue: raw.lowercased()) else {
                return ["error": "Unknown intensity '\(raw)'. Choose gentle, medium, strong, jab, or mega."]
            }
            forced = parsed
        }
        let count = max(1, min(6, (args["count"] as? NSNumber)?.intValue ?? 1))
        let mousePos: NSPoint
        if args["x"] != nil && args["y"] != nil {
            mousePos = .zero
        } else if hasLiveAppKit {
            mousePos = Thread.isMainThread ? NSEvent.mouseLocation : DispatchQueue.main.sync { NSEvent.mouseLocation }
        } else {
            mousePos = .zero
        }
        let x = (args["x"] as? NSNumber)?.doubleValue ?? Double(mousePos.x)
        let y = (args["y"] as? NSNumber)?.doubleValue ?? Double(mousePos.y)

        let result = lock.withLock { () -> (TapLevel, PokeyConfig, Int) in
            if !enabled { enabled = true }
            let now = ProcessInfo.processInfo.systemUptime
            var lastLevel: TapLevel = .gentle
            for i in 0..<count {
                lastLevel = physics.triggerClick(
                    at: now + Double(i) * 0.08, x: x, y: y,
                    mood: config.mood, flashesEnabled: config.flashesEnabled, forcedLevel: forced
                )
            }
            return (lastLevel, config, physics.streak)
        }
        syncUI()
        sound.play(preset: result.1.sound, customPath: result.1.customSoundPath, level: result.0, volume: result.1.volume, muted: result.1.muted)
        return ["ok": true, "level": result.0.rawValue, "streak": result.2, "count": count, "style": result.1.style.rawValue, "x": x, "y": y]
    }

    func settingsReply() -> JSON {
        ["settings": settingsItems()]
    }

    func setSetting(key: String, value: Any?) -> JSON {
        let result: JSON
        switch key {
        case "enabled":
            guard let flag = value as? Bool else {
                return ["settings": settingsItems(), "error": "Active must be a boolean."]
            }
            result = toggle(enabled: flag, presentationMode: nil)
        case "presentation_mode":
            guard let flag = value as? Bool else {
                return ["settings": settingsItems(), "error": "Presentation mode must be a boolean."]
            }
            result = toggle(enabled: nil, presentationMode: flag)
        case "poke":
            result = poke(["count": 2])
        case "style":
            guard let style = value as? String else {
                return ["settings": settingsItems(), "error": "Style must be a string."]
            }
            result = configure(["style": style])
        case "color":
            guard let color = value as? String else {
                return ["settings": settingsItems(), "error": "Color must be a string."]
            }
            result = configure(["color": color])
        case "mood":
            guard let num = (value as? NSNumber)?.doubleValue else {
                return ["settings": settingsItems(), "error": "Mood must be a number."]
            }
            result = configure(["mood": num / 100.0])
        case "size":
            guard let num = (value as? NSNumber)?.doubleValue else {
                return ["settings": settingsItems(), "error": "Size must be a number."]
            }
            result = configure(["size": num])
        case "sound":
            guard let soundName = value as? String else {
                return ["settings": settingsItems(), "error": "Sound must be a string."]
            }
            result = configure(["sound": soundName, "muted": soundName == "none"])
        case "volume":
            guard let num = (value as? NSNumber)?.doubleValue else {
                return ["settings": settingsItems(), "error": "Volume must be a number."]
            }
            result = configure(["volume": num / 100.0])
        case "flashes":
            guard let flag = value as? Bool else {
                return ["settings": settingsItems(), "error": "Flashes must be a boolean."]
            }
            result = configure(["flashes": flag])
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
        let (isEnabled, isPres, cfg) = lock.withLock { (enabled, presentationMode, config) }
        let statusText: String
        if !isEnabled {
            statusText = "Standby · \(cfg.toggleHotkey)"
        } else if isPres {
            statusText = "Presentation Mode · \(cfg.presentationHotkey)"
        } else {
            statusText = "Active · \(cfg.toggleHotkey)"
        }
        let styleOptions: [JSON] = [
            ["value": "hand", "label": "Tiny Hand"],
            ["value": "paw", "label": "Cat Paw"],
            ["value": "middle", "label": "Middle Child"],
            ["value": "arrow", "label": "Arrow"],
            ["value": "friday", "label": "Friday"],
        ]
        let colorPresets: [(String, String)] = [
            ("#F7C6A3", "Peach"), ("#E8B088", "Warm"), ("#C98D63", "Tan"), ("#8E5A3C", "Brown"),
            ("#593524", "Espresso"), ("#34D399", "Mint"), ("#F9A8D4", "Pink"), ("#F8FAFC", "White"),
            ("#1E293B", "Black"), ("#FACC15", "Gold"),
        ]
        var colorOptions: [JSON] = colorPresets.map { ["value": $0.0, "label": $0.1] }
        let matchedColor = colorPresets.first { $0.0.caseInsensitiveCompare(cfg.colorHex) == .orderedSame }?.0
        if matchedColor == nil {
            colorOptions.append(["value": cfg.colorHex, "label": cfg.colorHex])
        }
        let soundOptions: [JSON] = [
            ["value": "knock", "label": "Knock"],
            ["value": "tap", "label": "Tap"],
            ["value": "pop", "label": "Pop"],
            ["value": "slap", "label": "Slap"],
            ["value": "boop", "label": "Boop"],
            ["value": "none", "label": "Off"],
        ]
        let soundValue = cfg.muted ? "none" : cfg.sound.rawValue

        return [
            ["key": "status", "label": "Status", "type": "status", "value": statusText],
            ["key": "enabled", "label": "Active", "type": "toggle", "value": isEnabled, "detail": "Shortcut: \(cfg.toggleHotkey)"],
            ["key": "poke", "label": "Poke", "type": "button", "detail": "Trigger a test poke"],
            ["key": "style", "label": "Style", "type": "choice", "value": cfg.style.rawValue, "options": styleOptions, "section": "Pointer"],
            ["key": "color", "label": "Color", "type": "choice", "value": matchedColor ?? cfg.colorHex, "options": colorOptions, "section": "Pointer"],
            ["key": "mood", "label": "Mood", "type": "slider", "value": Int((cfg.mood * 100).rounded()), "min": 0, "max": 100, "step": 5, "unit": "%", "section": "Pointer"],
            ["key": "size", "label": "Size", "type": "slider", "value": (cfg.size * 10).rounded() / 10, "min": 0.5, "max": 2.5, "step": 0.1, "unit": "×", "section": "Pointer"],
            ["key": "sound", "label": "Sound", "type": "choice", "value": soundValue, "options": soundOptions, "section": "Sound & Effects"],
            ["key": "volume", "label": "Volume", "type": "slider", "value": Int((cfg.volume * 100).rounded()), "min": 0, "max": 100, "step": 5, "unit": "%", "section": "Sound & Effects"],
            ["key": "flashes", "label": "Flashes", "type": "toggle", "value": cfg.flashesEnabled, "section": "Sound & Effects"],
            ["key": "presentation_mode", "label": "Presentation mode", "type": "toggle", "value": isPres, "detail": "Shortcut: \(cfg.presentationHotkey)", "section": "Sound & Effects"],
        ]
    }

    func unload() {
        lock.withLock {
            enabled = false
            presentationMode = false
            physics.reset()
        }
        sound.stopAll()
        guard hasLiveAppKit else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.overlay?.stop()
                self.overlay = nil
            }
        }
    }

    private func syncUI() {
        guard hasLiveAppKit else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.ensureOverlay()
                self.overlay?.syncVisibility()
            }
        }
    }

    @MainActor
    private func ensureOverlay() {
        guard overlay == nil else { return }
        let ov = PokeyOverlay()
        ov.currentState = { [weak self] in
            guard let self else { return (false, false, PokeyConfig(), TapPhysics()) }
            return self.lock.withLock { (self.enabled, self.presentationMode, self.config, self.physics) }
        }
        ov.onClick = { [weak self] point in
            guard let self else { return }
            let (lvl, cfg) = self.lock.withLock { () -> (TapLevel, PokeyConfig) in
                let l = self.physics.triggerClick(
                    at: ProcessInfo.processInfo.systemUptime, x: Double(point.x), y: Double(point.y),
                    mood: self.config.mood, flashesEnabled: self.config.flashesEnabled
                )
                return (l, self.config)
            }
            self.sound.play(preset: cfg.sound, customPath: cfg.customSoundPath, level: lvl, volume: cfg.volume, muted: cfg.muted)
        }
        ov.onToggleHotkey = { [weak self] in _ = self?.toggle(enabled: nil, presentationMode: nil) }
        ov.onPresentationHotkey = { [weak self] in
            guard let self else { return }
            let next = !self.lock.withLock { self.presentationMode }
            _ = self.toggle(enabled: true, presentationMode: next)
        }
        ov.start()
        overlay = ov
    }

    private func statusLocked() -> JSON {
        [
            "ok": true, "enabled": enabled, "presentation_mode": presentationMode, "streak": physics.streak,
            "config": config.toJSON(),
            "styles": PointerStyle.allCases.map(\.rawValue),
            "sounds": SoundPreset.allCases.filter { $0 != .custom }.map(\.rawValue),
            "levels": TapLevel.allCases.map(\.rawValue),
        ]
    }
}
