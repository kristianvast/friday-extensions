import AppKit

@MainActor
final class PokeyMenu: NSObject, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private let menu = NSMenu()
    var snapshot: (() -> (enabled: Bool, presentationMode: Bool, config: PokeyConfig))?
    var onToggle: (() -> Void)?
    var onPresentationToggle: (() -> Void)?
    var onUpdate: (((inout PokeyConfig) -> Void) -> Void)?
    var onTestPoke: (() -> Void)?

    func show() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "hand.point.up.left.fill", accessibilityDescription: "Pokey")
            button.image?.isTemplate = true
            button.toolTip = "Pokey Cursor"
        }
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func hide() {
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let state = snapshot?() else { return }

        let toggleItem = NSMenuItem(
            title: state.enabled ? "Turn Pokey Off (\(state.config.toggleHotkey))" : "Turn Pokey On (\(state.config.toggleHotkey))",
            action: #selector(toggleAction),
            keyEquivalent: ""
        )
        toggleItem.target = self
        toggleItem.state = state.enabled ? .on : .off
        menu.addItem(toggleItem)

        let presItem = NSMenuItem(
            title: "Presentation Mode (\(state.config.presentationHotkey))",
            action: #selector(presentationAction),
            keyEquivalent: ""
        )
        presItem.target = self
        presItem.state = state.presentationMode ? .on : .off
        menu.addItem(presItem)

        menu.addItem(.separator())
        menu.addItem(submenuItem("Style", items: PointerStyle.allCases.map { style in
            actionItem(style.displayName, checked: state.config.style == style, represented: "style:\(style.rawValue)")
        }))

        let moods: [(String, Double)] = [
            ("Shy Finger", 0.1), ("Polite", 0.3), ("Playful", 0.55), ("Chaotic", 0.8), ("In Your Face", 1.0),
        ]
        menu.addItem(submenuItem("Mood", items: moods.map { title, val in
            actionItem(title, checked: abs(state.config.mood - val) < 0.12, represented: "mood:\(val)")
        }))

        let sizes: [(String, Double)] = [("Shy", 0.7), ("Normal", 1.0), ("Large", 1.5), ("Loud", 2.1)]
        menu.addItem(submenuItem("Size", items: sizes.map { title, val in
            actionItem(title, checked: abs(state.config.size - val) < 0.15, represented: "size:\(val)")
        }))

        let colors = ["peach", "warm", "tan", "brown", "espresso", "mint", "pink", "white", "black", "gold"]
        menu.addItem(submenuItem("Color", items: colors.map { name in
            let hex = PokeyConfig.namedColors[name] ?? "#F7C6A3"
            return actionItem(name.capitalized, checked: state.config.colorHex.caseInsensitiveCompare(hex) == .orderedSame, represented: "color:\(hex)")
        }))

        let sounds: [SoundPreset] = [.knock, .tap, .pop, .slap, .boop, .none]
        menu.addItem(submenuItem("Sound", items: sounds.map { preset in
            actionItem(preset.rawValue.capitalized, checked: !state.config.muted && state.config.sound == preset, represented: "sound:\(preset.rawValue)")
        }))

        let flashItem = actionItem("Tap Flashes", checked: state.config.flashesEnabled, represented: "flashes:toggle")
        menu.addItem(flashItem)
        let muteItem = actionItem("Mute Sound", checked: state.config.muted, represented: "mute:toggle")
        menu.addItem(muteItem)

        menu.addItem(.separator())
        let pokeItem = NSMenuItem(title: "Test Poke", action: #selector(pokeAction), keyEquivalent: "")
        pokeItem.target = self
        menu.addItem(pokeItem)
    }

    private func submenuItem(_ title: String, items: [NSMenuItem]) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu(title: title)
        items.forEach { sub.addItem($0) }
        parent.submenu = sub
        return parent
    }

    private func actionItem(_ title: String, checked: Bool, represented: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(applyOption(_:)), keyEquivalent: "")
        item.target = self
        item.state = checked ? .on : .off
        item.representedObject = represented
        return item
    }

    @objc private func toggleAction() { onToggle?() }
    @objc private func presentationAction() { onPresentationToggle?() }
    @objc private func pokeAction() { onTestPoke?() }

    @objc private func applyOption(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        let parts = raw.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        onUpdate? { cfg in
            switch parts[0] {
            case "style": if let s = PointerStyle(rawValue: parts[1]) { cfg.style = s }
            case "mood": if let m = Double(parts[1]) { cfg.mood = m }
            case "size": if let s = Double(parts[1]) { cfg.size = s }
            case "color": cfg.colorHex = parts[1]
            case "sound":
                if let p = SoundPreset(rawValue: parts[1]) {
                    cfg.sound = p
                    cfg.muted = (p == .none)
                }
            case "flashes": cfg.flashesEnabled.toggle()
            case "mute": cfg.muted.toggle()
            default: break
            }
        }
    }
}
