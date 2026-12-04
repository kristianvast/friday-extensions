import AppKit
import AVFoundation
import QuartzCore

@MainActor
final class ManimOverlay: NSObject {
    static let shared = ManimOverlay()

    private var panel: NSPanel?
    private var stage: ManimStageView?
    private var player: AVPlayer?
    private var endObserver: NSObjectProtocol?
    private var clearWork: DispatchWorkItem?
    private var generation = 0
    private var active = false
    private var monitors: [Any] = []

    @discardableResult
    func play(
        url: URL,
        on screen: NSScreen,
        holdAfterFinish: TimeInterval = 6.0
    ) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        stopPlayback(orderOut: false)
        generation += 1
        let activeGen = generation
        active = true

        let host = ensurePanel(on: screen)
        let item = AVPlayerItem(url: url)
        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.actionAtItemEnd = .pause
        avPlayer.isMuted = true

        host.playerLayer.player = avPlayer
        host.alphaValue = 0

        self.player = avPlayer

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == activeGen else { return }
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.generation == activeGen else { return }
                        self.fadeOutAndClear(generation: activeGen)
                    }
                }
                self.clearWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + holdAfterFinish, execute: work)
            }
        }

        panel?.setFrame(screen.frame, display: true)
        panel?.orderFrontRegardless()
        startWatching()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.28
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            host.animator().alphaValue = 1
        }
        avPlayer.play()
        return true
    }

    func clear() {
        generation += 1
        active = false
        stopPlayback(orderOut: true)
    }

    func handleInput(_ event: NSEvent) {
        guard active, event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) else { return }
        if event.type == .scrollWheel {
            guard event.momentumPhase.isEmpty, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { return }
        }
        dismiss()
    }

    private func dismiss() {
        generation += 1
        fadeOutAndClear(generation: generation)
    }

    private func fadeOutAndClear(generation activeGen: Int) {
        guard let stage, self.generation == activeGen else { return }
        active = false
        stopWatching()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.35
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            stage.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == activeGen else { return }
                self.stopPlayback(orderOut: true)
            }
        })
    }

    private func startWatching() {
        guard monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handleInput(event) }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handleInput(event) }
            return event
        }) { monitors.append(local) }
    }

    private func stopWatching() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    private func stopPlayback(orderOut: Bool) {
        clearWork?.cancel()
        clearWork = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        stage?.playerLayer.player = nil
        if orderOut {
            active = false
            stopWatching()
                panel?.orderOut(nil)
        }
    }

    private func ensurePanel(on screen: NSScreen) -> ManimStageView {
        if let stage { return stage }
        let view = ManimStageView(frame: CGRect(origin: .zero, size: screen.frame.size))
        let panel = NSPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.setAccessibilityElement(false)
        panel.contentView = view
        self.panel = panel
        self.stage = view
        return view
    }
}

private final class ManimStageView: NSView {
    let playerLayer = AVPlayerLayer()
    private let scrimLayer = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.isOpaque = false

        scrimLayer.backgroundColor = NSColor.clear.cgColor
        scrimLayer.isOpaque = false
        layer?.addSublayer(scrimLayer)

        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.clear.cgColor
        playerLayer.isOpaque = false
        playerLayer.shadowColor = NSColor.black.cgColor
        playerLayer.shadowOpacity = 0.78
        playerLayer.shadowRadius = 9
        playerLayer.shadowOffset = CGSize(width: 0, height: -2)
        layer?.addSublayer(playerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let target = Self.videoRect(in: bounds)
        scrimLayer.frame = target.insetBy(dx: -target.width * 0.08, dy: -target.height * 0.1)
        playerLayer.frame = target
        updateScrim()
        CATransaction.commit()
    }

    private func updateScrim() {
        let size = scrimLayer.bounds.size
        guard size.width > 4, size.height > 4 else { return }
        let w = Int(min(640, size.width.rounded()))
        let h = Int(min(360, size.height.rounded()))
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        Self.drawRadialScrim(in: ctx, bounds: CGRect(x: 0, y: 0, width: w, height: h))
        scrimLayer.contents = ctx.makeImage()
    }

    static func videoRect(in bounds: CGRect) -> CGRect {
        let insetX = bounds.width * 0.09
        let insetY = bounds.height * 0.11
        return bounds.insetBy(dx: insetX, dy: insetY)
    }

    static func drawRadialScrim(in ctx: CGContext, bounds: CGRect) {
        let centerAlpha: CGFloat = 0.64
        let midAlpha: CGFloat = 0.40
        let colors = [
            NSColor(calibratedRed: 0.02, green: 0.04, blue: 0.08, alpha: centerAlpha).cgColor,
            NSColor(calibratedRed: 0.02, green: 0.04, blue: 0.08, alpha: midAlpha).cgColor,
            NSColor(calibratedRed: 0.02, green: 0.04, blue: 0.08, alpha: 0).cgColor,
        ] as CFArray
        let locations: [CGFloat] = [0.0, 0.62, 1.0]
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locations) else { return }
        ctx.saveGState()
        ctx.translateBy(x: bounds.midX, y: bounds.midY)
        ctx.scaleBy(x: bounds.width * 0.5, y: bounds.height * 0.5)
        ctx.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
        ctx.restoreGState()
    }
}
