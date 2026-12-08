import AppKit
import Foundation
import SceneKit

@MainActor
private final class PadBoardView: NSView {
    var dark: Bool = false { didSet { needsDisplay = true } }
    var padScale: CGFloat = 1.0 { didSet { needsDisplay = true } }

    var onBeginFlip: ((CGPoint) -> Void)?
    var onDragFlip: ((CGPoint) -> Void)?
    var onEndFlip: ((CGFloat) -> Void)?
    var onBeginBack: (() -> Void)?
    var onDragBack: ((CGPoint) -> Void)?
    var onEndBack: (() -> Void)?
    var onBeginTear: ((CGPoint, Bool) -> Void)?
    var onDragTear: ((CGPoint, CGFloat, Bool) -> Void)?
    var onEndTear: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var onMoveWindow: ((CGPoint) -> Void)?
    var onEndMoveWindow: (() -> Void)?

    private enum DragMode {
        case none
        case undecided
        case movingBoard
        case flipping
        case backing
        case tearing(pullRight: Bool)
    }

    private var dragMode: DragMode = .none
    private var startCanvasPoint: CGPoint = .zero
    private var startScreenPoint: CGPoint = .zero
    private var startWindowOrigin: CGPoint = .zero
    private var ySamples: [(t: TimeInterval, y: CGFloat)] = []

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        ctx.saveGState()
        ctx.scaleBy(x: padScale, y: padScale)
        PageRenderer.drawBoardAndStack(in: ctx, palette: DaypadPalette.resolve(dark: dark))
        ctx.restoreGState()
    }

    private func toCanvas(_ event: NSEvent) -> CGPoint {
        let local = convert(event.locationInWindow, from: nil)
        return CGPoint(x: local.x / max(0.1, padScale), y: local.y / max(0.1, padScale))
    }

    override func mouseDown(with event: NSEvent) {
        let pt = toCanvas(event)
        if event.clickCount == 2 && DaypadGeo.pageRect.contains(pt) {
            dragMode = .none
            onDoubleClick?()
            return
        }
        startCanvasPoint = pt
        startScreenPoint = NSEvent.mouseLocation
        startWindowOrigin = window?.frame.origin ?? .zero
        ySamples = [(event.timestamp, pt.y)]

        if DaypadGeo.pageRect.contains(pt) {
            dragMode = .undecided
        } else if DaypadGeo.boardRect.contains(pt) {
            dragMode = .movingBoard
        } else {
            dragMode = .none
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = toCanvas(event)
        switch dragMode {
        case .none:
            return
        case .movingBoard:
            let cur = NSEvent.mouseLocation
            let origin = CGPoint(
                x: startWindowOrigin.x + (cur.x - startScreenPoint.x),
                y: startWindowOrigin.y + (cur.y - startScreenPoint.y)
            )
            onMoveWindow?(origin)
        case .undecided:
            let dx = pt.x - startCanvasPoint.x
            let dy = pt.y - startCanvasPoint.y
            let dist = hypot(dx, dy)
            guard dist > 10 else { return }
            if -dy > abs(dx) * 0.8 {
                dragMode = .flipping
                onBeginFlip?(startCanvasPoint)
                onDragFlip?(pt)
            } else if dy > abs(dx) * 0.8 {
                dragMode = .backing
                onBeginBack?()
                onDragBack?(pt)
            } else {
                let pullRight = dx >= 0
                dragMode = .tearing(pullRight: pullRight)
                onBeginTear?(startCanvasPoint, pullRight)
                onDragTear?(pt, dist, pullRight)
            }
        case .flipping:
            ySamples.append((event.timestamp, pt.y))
            if ySamples.count > 6 { ySamples.removeFirst() }
            onDragFlip?(pt)
        case .backing:
            onDragBack?(pt)
        case .tearing(let pullRight):
            let pulled = hypot(pt.x - startCanvasPoint.x, pt.y - startCanvasPoint.y)
            onDragTear?(pt, pulled, pullRight)
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch dragMode {
        case .movingBoard:
            onEndMoveWindow?()
        case .flipping:
            var upwardSpeed: CGFloat = 0
            if let first = ySamples.first, let last = ySamples.last, last.t > first.t {
                upwardSpeed = (first.y - last.y) / CGFloat(last.t - first.t)
            }
            onEndFlip?(upwardSpeed)
        case .backing:
            onEndBack?()
        case .tearing:
            onEndTear?()
        case .none, .undecided:
            break
        }
        dragMode = .none
        ySamples.removeAll()
    }
}

@MainActor
final class DaypadWindowController: NSObject, NSMenuDelegate {
    private var panel: NSPanel?
    private var stageWindow: NSWindow?
    private var boardView: PadBoardView?
    private var sceneView: SCNView?
    private var paperScene: PaperScene?
    private let flight = FlightController()
    private let sounds: PaperSounds
    private var statusItem: NSStatusItem?
    private let statusMenu = NSMenu()
    private var scrollMonitor: Any?
    private var themeObserver: NSObjectProtocol?
    private var scrolled: CGFloat = 0
    private var scrollSpent = false
    private var lastScrollTurn: TimeInterval = 0

    var configSnapshot: (() -> DaypadConfig)?
    var currentDate: (() -> Date)?
    var agendaProvider: ((Date) -> DayAgenda?)?
    var onDateChanged: ((Date) -> Void)?
    var onCoverDismissed: (() -> Void)?
    var onTorn: (() -> Void)?
    var onPositionChanged: ((CGPoint) -> Void)?
    var onMutateConfig: (((inout DaypadConfig) -> Void) -> Void)?
    var onRefreshAgenda: (() -> Void)?

    init(sounds: PaperSounds) {
        self.sounds = sounds
        super.init()
    }

    func show() {
        ensureStatusItem()
        ensureWindows()
        applyConfig()
        panel?.orderFrontRegardless()
        stageWindow?.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
        stageWindow?.orderOut(nil)
    }

    func teardown() {
        if let monitor = scrollMonitor {
            NSEvent.removeMonitor(monitor)
            scrollMonitor = nil
        }
        if let obs = themeObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            themeObserver = nil
        }
        paperScene?.teardown()
        paperScene = nil
        flight.teardown()
        stageWindow?.orderOut(nil)
        stageWindow = nil
        panel?.orderOut(nil)
        panel = nil
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    func applyConfig() {
        guard let cfg = configSnapshot?() else { return }
        sounds.isEnabled = cfg.soundEnabled
        let dark = cfg.isDarkResolved()
        boardView?.dark = dark
        boardView?.padScale = cfg.size.scale

        if let paperScene {
            paperScene.dark = dark
            paperScene.showAgenda = cfg.showFridayAgenda
            paperScene.language = cfg.language
            paperScene.today = Date()
            paperScene.repaint()
        }

        applyLevel(alwaysOnTop: cfg.alwaysOnTop)
        applySize(scale: cfg.size.scale)

        if cfg.visible {
            panel?.orderFrontRegardless()
            stageWindow?.orderFrontRegardless()
        } else {
            panel?.orderOut(nil)
            stageWindow?.orderOut(nil)
        }
    }

    func repaint() {
        paperScene?.today = Date()
        paperScene?.repaint()
    }

    func turn(delta: Int) {
        paperScene?.turn(delta: delta)
    }

    func jump(to date: Date, animated: Bool) {
        if animated {
            paperScene?.riffle(to: date)
        } else {
            paperScene?.jump(to: date)
        }
    }

    func showCoverPage() {
        paperScene?.showCover()
    }

    func tearCurrentPage() {
        guard let paperScene, let panel, let cfg = configSnapshot?() else { return }
        sounds.playRip()
        let torn = paperScene.tearImmediately()
        flight.launch(sheet: torn, fromWindow: panel, scale: cfg.size.scale, level: windowLevel(alwaysOnTop: cfg.alwaysOnTop))
        onTorn?()
    }

    private func windowLevel(alwaysOnTop: Bool) -> NSWindow.Level {
        if alwaysOnTop { return .floating }
        return NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
    }

    private func applyLevel(alwaysOnTop: Bool) {
        let lvl = windowLevel(alwaysOnTop: alwaysOnTop)
        panel?.level = lvl
        stageWindow?.level = lvl
    }

    private func applySize(scale: CGFloat) {
        guard let panel, let stageWindow else { return }
        let newSize = CGSize(
            width: round(DaypadGeo.canvasWidth * scale),
            height: round(DaypadGeo.canvasHeight * scale)
        )
        let old = panel.frame
        let frame = CGRect(
            x: old.minX,
            y: old.maxY - newSize.height,
            width: newSize.width,
            height: newSize.height
        )
        panel.setFrame(frame, display: true)
        stageWindow.setFrame(frame, display: true)
        boardView?.frame = CGRect(origin: .zero, size: newSize)
        sceneView?.frame = CGRect(origin: .zero, size: newSize)
    }

    private func ensureWindows() {
        guard panel == nil else { return }
        let cfg = configSnapshot?() ?? DaypadConfig()
        let scale = cfg.size.scale
        let size = CGSize(
            width: round(DaypadGeo.canvasWidth * scale),
            height: round(DaypadGeo.canvasHeight * scale)
        )
        let origin = initialOrigin(cfg: cfg, size: size)
        let frame = CGRect(origin: origin, size: size)

        let p = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

        let board = PadBoardView(frame: CGRect(origin: .zero, size: size))
        board.dark = cfg.isDarkResolved()
        board.padScale = scale
        p.contentView = board

        let stage = NSWindow(
            contentRect: frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        stage.isOpaque = false
        stage.backgroundColor = .clear
        stage.hasShadow = false
        stage.ignoresMouseEvents = true
        stage.isReleasedWhenClosed = false
        stage.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

        let startDate = currentDate?() ?? Date()
        let ps = PaperScene(
            date: startDate,
            today: Date(),
            dark: cfg.isDarkResolved(),
            showAgenda: cfg.showFridayAgenda,
            language: cfg.language,
            cover: cfg.showCover,
            agendaProvider: { [weak self] d in self?.agendaProvider?(d) }
        )
        ps.onDateChange = { [weak self] newDate in self?.onDateChanged?(newDate) }
        ps.onTurn = { [weak self] in self?.sounds.playTurn() }
        ps.onLand = { [weak self] in self?.sounds.playLand() }
        ps.onCoverGone = { [weak self] in self?.onCoverDismissed?() }

        let scnView = SCNView(frame: CGRect(origin: .zero, size: size))
        scnView.scene = ps.scene
        scnView.pointOfView = ps.cameraNode
        scnView.backgroundColor = .clear
        scnView.antialiasingMode = .multisampling2X
        scnView.autoenablesDefaultLighting = false
        scnView.rendersContinuously = false
        stage.contentView = scnView

        board.onBeginFlip = { [weak ps] pt in ps?.beginFlip(at: pt) }
        board.onDragFlip = { [weak ps] pt in ps?.dragFlip(to: pt) }
        board.onEndFlip = { [weak ps] speed in ps?.endFlip(upwardSpeed: speed) }
        board.onBeginBack = { [weak ps] in ps?.beginBack() }
        board.onDragBack = { [weak ps] pt in ps?.dragBack(to: pt) }
        board.onEndBack = { [weak ps] in ps?.endBack() }
        board.onBeginTear = { [weak ps] pt, pullRight in ps?.beginTear(at: pt, pullRight: pullRight) }
        board.onDragTear = { [weak self] pt, pulled, pullRight in
            guard let self, let ps = self.paperScene else { return }
            switch ps.dragTear(to: pt, pulled: pulled, pullRight: pullRight) {
            case .none:
                break
            case .firstRip:
                self.sounds.playRip()
            case .detached(let sheet):
                self.sounds.playRip()
                if let win = self.panel, let cfg = self.configSnapshot?() {
                    self.flight.launch(
                        sheet: sheet,
                        fromWindow: win,
                        scale: cfg.size.scale,
                        level: self.windowLevel(alwaysOnTop: cfg.alwaysOnTop)
                    )
                }
                self.onTorn?()
            }
        }
        board.onEndTear = { [weak ps] in ps?.endTear() }
        board.onDoubleClick = { [weak ps] in ps?.riffle(to: Date()) }
        board.onMoveWindow = { [weak p, weak stage] newOrigin in
            p?.setFrameOrigin(newOrigin)
            stage?.setFrameOrigin(newOrigin)
        }
        board.onEndMoveWindow = { [weak self, weak p] in
            if let origin = p?.frame.origin {
                self?.onPositionChanged?(origin)
            }
        }

        p.addChildWindow(stage, ordered: .above)

        self.panel = p
        self.stageWindow = stage
        self.boardView = board
        self.sceneView = scnView
        self.paperScene = ps

        installMonitors()
    }

    private func initialOrigin(cfg: DaypadConfig, size: CGSize) -> CGPoint {
        if let x = cfg.windowOriginX, let y = cfg.windowOriginY {
            return CGPoint(x: x, y: y)
        }
        let visible = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return CGPoint(
            x: visible.maxX - size.width - 42,
            y: visible.maxY - size.height - 42
        )
    }

    private func installMonitors() {
        if scrollMonitor == nil {
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let panel = self.panel, event.window === panel else { return event }
                self.handleScroll(event)
                return event
            }
        }
        if themeObserver == nil {
            themeObserver = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.applyConfig() }
            }
        }
    }

    private func handleScroll(_ event: NSEvent) {
        guard event.momentumPhase == [] else { return }
        let now = Date().timeIntervalSinceReferenceDate
        if event.phase == .began {
            scrolled = 0
            scrollSpent = false
        } else if event.phase == [] {
            let dt = now - lastScrollTurn
            if dt > 0.35 { scrollSpent = false }
            if dt > 0.60 { scrolled = 0 }
        }
        guard !scrollSpent else { return }
        scrolled += event.scrollingDeltaY
        let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 24.0 : 1.0
        if abs(scrolled) >= threshold {
            let delta = scrolled >= 0 ? -1 : 1
            paperScene?.turn(delta: delta)
            scrollSpent = true
            lastScrollTurn = now
            scrolled = 0
        }
    }

    private func ensureStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let btn = item.button {
            btn.image = NSImage(systemSymbolName: "calendar", accessibilityDescription: "Daypad")
            btn.image?.isTemplate = true
            btn.toolTip = "Daypad"
        }
        statusMenu.delegate = self
        item.menu = statusMenu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let cfg = configSnapshot?() else { return }
        let strings = DaypadStrings.forLanguage(cfg.language)

        let backItem = NSMenuItem(title: strings.backToToday, action: #selector(menuBackToToday), keyEquivalent: "")
        backItem.target = self
        menu.addItem(backItem)

        let toggleItem = NSMenuItem(title: cfg.visible ? "Hide Daypad" : "Show Daypad", action: #selector(menuToggleVisible), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        let tearItem = NSMenuItem(title: "Tear Page Off", action: #selector(menuTearPage), keyEquivalent: "")
        tearItem.target = self
        menu.addItem(tearItem)

        menu.addItem(.separator())

        let agendaItem = NSMenuItem(title: "Show Friday Agenda", action: #selector(menuToggleAgenda), keyEquivalent: "")
        agendaItem.target = self
        agendaItem.state = cfg.showFridayAgenda ? .on : .off
        menu.addItem(agendaItem)

        let savedItem = NSMenuItem(title: "Resurface Saved Note", action: #selector(menuToggleSaved), keyEquivalent: "")
        savedItem.target = self
        savedItem.state = cfg.showSavedItem ? .on : .off
        menu.addItem(savedItem)

        let refreshItem = NSMenuItem(title: "Refresh Calendar & Reminders", action: #selector(menuRefreshAgenda), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let sizeMenu = NSMenu()
        for sz in DaypadSize.allCases {
            let mi = NSMenuItem(title: sz.rawValue.capitalized, action: #selector(menuChooseSize(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = sz.rawValue
            mi.state = cfg.size == sz ? .on : .off
            sizeMenu.addItem(mi)
        }
        let sizeParent = NSMenuItem(title: "Size", action: nil, keyEquivalent: "")
        sizeParent.submenu = sizeMenu
        menu.addItem(sizeParent)

        let appMenu = NSMenu()
        for ap in DaypadAppearance.allCases {
            let label = ap == .auto ? "Match System" : ap.rawValue.capitalized
            let mi = NSMenuItem(title: label, action: #selector(menuChooseAppearance(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = ap.rawValue
            mi.state = cfg.appearance == ap ? .on : .off
            appMenu.addItem(mi)
        }
        let appParent = NSMenuItem(title: "Appearance", action: nil, keyEquivalent: "")
        appParent.submenu = appMenu
        menu.addItem(appParent)

        let midnightItem = NSMenuItem(title: strings.turnAtMidnight, action: #selector(menuToggleMidnight), keyEquivalent: "")
        midnightItem.target = self
        midnightItem.state = cfg.autoTurnMidnight ? .on : .off
        menu.addItem(midnightItem)

        let topItem = NSMenuItem(title: strings.alwaysOnTop, action: #selector(menuToggleOnTop), keyEquivalent: "")
        topItem.target = self
        topItem.state = cfg.alwaysOnTop ? .on : .off
        menu.addItem(topItem)

        let soundItem = NSMenuItem(title: strings.sound, action: #selector(menuToggleSound), keyEquivalent: "")
        soundItem.target = self
        soundItem.state = cfg.soundEnabled ? .on : .off
        menu.addItem(soundItem)

        menu.addItem(.separator())

        let coverItem = NSMenuItem(title: strings.howItWorks, action: #selector(menuShowCover), keyEquivalent: "")
        coverItem.target = self
        menu.addItem(coverItem)
    }

    @objc private func menuBackToToday() { jump(to: Date(), animated: true) }
    @objc private func menuToggleVisible() { onMutateConfig? { $0.visible.toggle() } }
    @objc private func menuTearPage() { tearCurrentPage() }
    @objc private func menuToggleAgenda() { onMutateConfig? { $0.showFridayAgenda.toggle() } }
    @objc private func menuToggleSaved() { onMutateConfig? { $0.showSavedItem.toggle() } }
    @objc private func menuRefreshAgenda() { onRefreshAgenda?() }
    @objc private func menuToggleMidnight() { onMutateConfig? { $0.autoTurnMidnight.toggle() } }
    @objc private func menuToggleOnTop() { onMutateConfig? { $0.alwaysOnTop.toggle() } }
    @objc private func menuToggleSound() { onMutateConfig? { $0.soundEnabled.toggle() } }
    @objc private func menuShowCover() {
        onMutateConfig? { $0.showCover = true; $0.visible = true }
        showCoverPage()
    }
    @objc private func menuChooseSize(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let sz = DaypadSize(rawValue: raw) else { return }
        onMutateConfig? { $0.size = sz }
    }
    @objc private func menuChooseAppearance(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let ap = DaypadAppearance(rawValue: raw) else { return }
        onMutateConfig? { $0.appearance = ap }
    }
}
