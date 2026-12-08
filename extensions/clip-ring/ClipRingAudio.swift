import AVFoundation
import Foundation

enum ClipToneKind {
    case open
    case cycle
    case mark
    case pin
    case transform
    case preview
    case reference
    case delete
    case paste
    case copy
}

final class ClipRingToneEngine {
    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var format: AVAudioFormat?
    private var started = false

    func play(_ tone: ClipToneKind, enabled: Bool) {
        guard enabled else { return }
        guard ProcessInfo.processInfo.environment["FRIDAY_CLIP_RING_HEADLESS"] != "1" else { return }
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            self?.renderAndPlay(tone)
        }
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        player?.stop()
        engine?.stop()
        engine = nil
        player = nil
        started = false
    }

    private func renderAndPlay(_ tone: ClipToneKind) {
        lock.lock()
        if !started {
            let eng = AVAudioEngine()
            let node = AVAudioPlayerNode()
            let fmt = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
            eng.attach(node)
            eng.connect(node, to: eng.mainMixerNode, format: fmt)
            eng.mainMixerNode.outputVolume = 0.22
            do {
                try eng.start()
                node.play()
                engine = eng
                player = node
                format = fmt
                started = true
            } catch {
                lock.unlock()
                return
            }
        }
        guard let player, let fmt = format else { lock.unlock(); return }
        lock.unlock()

        let params: (f0: Double, f1: Double, dur: Double, amp: Float)
        switch tone {
        case .open:      params = (520, 740, 0.045, 0.26)
        case .cycle:     params = (640, 690, 0.022, 0.16)
        case .mark:      params = (760, 980, 0.040, 0.24)
        case .pin:       params = (587, 880, 0.065, 0.28)
        case .transform: params = (480, 820, 0.050, 0.22)
        case .preview:   params = (440, 560, 0.040, 0.20)
        case .reference: params = (660, 1046, 0.075, 0.28)
        case .delete:    params = (320, 180, 0.055, 0.24)
        case .paste:     params = (540, 810, 0.036, 0.22)
        case .copy:      params = (720, 860, 0.028, 0.14)
        }

        let sampleRate = fmt.sampleRate
        let frames = AVAudioFrameCount(max(64, Int(sampleRate * params.dur)))
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames) else { return }
        buf.frameLength = frames
        guard let ch = buf.floatChannelData?[0] else { return }

        var phase = 0.0
        for i in 0..<Int(frames) {
            let t = Double(i) / Double(frames)
            let freq = params.f0 + (params.f1 - params.f0) * t
            phase += 2.0 * Double.pi * freq / sampleRate
            let attack = min(1.0, t * 14.0)
            let decay = pow(1.0 - t, 1.8)
            ch[i] = Float(sin(phase) * attack * decay) * params.amp
        }
        player.scheduleBuffer(buf, completionHandler: nil)
    }
}

final class ScreenshotFolderWatcher {
    private var source: DispatchSourceFileSystemObject?
    private var fd: Int32 = -1
    private var seen = Set<String>()
    private var watchedURL: URL?
    private let queue = DispatchQueue(label: "com.friday.clip-ring.screenshots")
    var onNewScreenshot: ((URL) -> Void)?

    func start() {
        stop()
        let dir = resolveScreenshotDirectory()
        watchedURL = dir
        let initial = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        seen = Set(initial)

        let descriptor = open(dir.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        fd = descriptor

        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: queue)
        src.setEventHandler { [weak self] in
            self?.scan()
        }
        src.setCancelHandler { [weak self] in
            if let fd = self?.fd, fd >= 0 { close(fd) }
            self?.fd = -1
        }
        source = src
        src.resume()
    }

    func stop() {
        source?.cancel()
        source = nil
        seen.removeAll()
    }

    private func scan() {
        guard let dir = watchedURL,
              let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        let newFiles = files.filter { !seen.contains($0) }
        seen = Set(files)

        let imageExts: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "webp"]
        for name in newFiles where !name.hasPrefix(".") {
            let url = dir.appendingPathComponent(name)
            guard imageExts.contains(url.pathExtension.lowercased()) else { continue }
            let lower = name.lowercased()
            let looksLikeScreenshot = lower.contains("screenshot") || lower.contains("screen shot") || lower.contains("skjermbilde")
            guard looksLikeScreenshot else { continue }
            queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard FileManager.default.fileExists(atPath: url.path) else { return }
                self?.onNewScreenshot?(url)
            }
        }
    }

    private func resolveScreenshotDirectory() -> URL {
        if let custom = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !custom.isEmpty {
            let expanded = (custom as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Desktop", isDirectory: true)
    }
}
