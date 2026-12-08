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
    private var menu: PokeyMenu?

    private var hasLiveAppKit: Bool {
        ProcessInfo.processInfo.environment["FRIDAY_POKEY_HEADLESS"] != "1" && NSApp != nil && NSApp.isRunning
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
        syncUI(active: state.0)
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

        let isEnabled = lock.withLock { () -> Bool in
            config = updated
            updated.save()
            return enabled
        }
        if let previewPath = args["render_preview_path"] as? String, !previewPath.isEmpty {
            if !PokeyArt.renderPreviewSheet(to: URL(fileURLWithPath: previewPath)) {
                return ["error": "Failed to render preview PNG to \(previewPath)."]
            }
        }
        syncUI(active: isEnabled)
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
        let x = (args["x"] as? NSNumber)?.doubleValue ?? Double(NSEvent.mouseLocation.x)
        let y = (args["y"] as? NSNumber)?.doubleValue ?? Double(NSEvent.mouseLocation.y)

        let result = lock.withLock { () -> (TapLevel, PokeyConfig, Int, Bool) in
            if !enabled { enabled = true }
            let now = ProcessInfo.processInfo.systemUptime
            var lastLevel: TapLevel = .gentle
            for i in 0..<count {
                lastLevel = physics.triggerClick(
                    at: now + Double(i) * 0.08, x: x, y: y,
                    mood: config.mood, flashesEnabled: config.flashesEnabled, forcedLevel: forced
                )
            }
            return (lastLevel, config, physics.streak, enabled)
        }
        syncUI(active: result.3)
        sound.play(preset: result.1.sound, customPath: result.1.customSoundPath, level: result.0, volume: result.1.volume, muted: result.1.muted)
        return ["ok": true, "level": result.0.rawValue, "streak": result.2, "count": count, "style": result.1.style.rawValue, "x": x, "y": y]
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
                self.overlay?.stop(); self.overlay = nil
                self.menu?.hide(); self.menu = nil
            }
        }
    }

    private func syncUI(active: Bool) {
        guard hasLiveAppKit else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if active { self.ensureUI() }
                self.overlay?.syncVisibility()
            }
        }
    }

    @MainActor
    private func ensureUI() {
        if overlay == nil {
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
        if menu == nil {
            let m = PokeyMenu()
            m.snapshot = { [weak self] in
                guard let self else { return (false, false, PokeyConfig()) }
                return self.lock.withLock { (self.enabled, self.presentationMode, self.config) }
            }
            m.onToggle = { [weak self] in _ = self?.toggle(enabled: nil, presentationMode: nil) }
            m.onPresentationToggle = { [weak self] in
                guard let self else { return }
                let next = !self.lock.withLock { self.presentationMode }
                _ = self.toggle(enabled: true, presentationMode: next)
            }
            m.onUpdate = { [weak self] mutate in
                guard let self else { return }
                let isEnabled = self.lock.withLock { () -> Bool in
                    mutate(&self.config)
                    self.config.save()
                    return self.enabled
                }
                self.syncUI(active: isEnabled)
            }
            m.onTestPoke = { [weak self] in _ = self?.poke(["count": 2]) }
            m.show()
            menu = m
        }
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
