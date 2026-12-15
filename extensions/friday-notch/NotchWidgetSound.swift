import AppKit
import AVFoundation
import Foundation

enum NotchWidgetChime: String {
    case unlock
    case lock
    case charging
    case lowBattery
    case lowPower
    case bluetooth
    case event
    case directions
    case hourly
    case sleep
    case volumeTick
    case haptic

    var assetFilename: String? {
        switch self {
        case .unlock: return "unlock.caf"
        case .lock: return "lock.caf"
        case .charging: return "chime.caf"
        case .lowBattery: return "low-battery.caf"
        case .lowPower: return "low-power.caf"
        case .bluetooth: return nil
        case .event: return "event.caf"
        case .directions: return "directions.caf"
        case .hourly: return "chime.caf"
        case .sleep: return "sleep.caf"
        case .volumeTick: return "volume.caf"
        case .haptic: return "haptic.caf"
        }
    }
}

final class NotchWidgetSoundEngine {
    static let shared = NotchWidgetSoundEngine()

    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var filePlayers: [NotchWidgetChime: AVAudioPlayer] = [:]
    private let sampleRate: Double = 44_100
    private var cache: [NotchWidgetChime: AVAudioPCMBuffer] = [:]
    private let queue = DispatchQueue(label: "friday.notch.sound", qos: .userInitiated)
    private var playSeq = 0

    private init() {}

    func performHaptic(_ enabled: Bool, pattern: NSHapticFeedbackManager.FeedbackPattern = .alignment) {
        guard enabled else { return }
        DispatchQueue.main.async {
            NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
        }
    }

    func play(_ chime: NotchWidgetChime, enabled: Bool, volume: Float = 0.72) {
        guard enabled else { return }
        queue.async { [self] in
            let localPath = chime.assetFilename.map(NotchWidgetSettingsStore.assetPath) ?? ""
            if localPath.isEmpty {
                playSynthesized(chime)
            } else {
                playLocalFile(chime, path: localPath, volume: volume)
            }
        }
    }

    private func playLocalFile(_ chime: NotchWidgetChime, path: String, volume: Float) {
        lock.lock()
        defer { lock.unlock() }
        guard let p = filePlayers[chime] ?? (try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))) else { return }
        filePlayers[chime] = p
        p.volume = volume
        p.currentTime = 0
        p.play()
    }

    private func playSynthesized(_ chime: NotchWidgetChime) {
        lock.lock()
        defer { lock.unlock() }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return }
        let buffer: AVAudioPCMBuffer
        if let existing = cache[chime] {
            buffer = existing
        } else {
            buffer = synthesize(chime, format: format)
            cache[chime] = buffer
        }
        if engine == nil {
            let eng = AVAudioEngine()
            let node = AVAudioPlayerNode()
            eng.attach(node)
            eng.connect(node, to: eng.mainMixerNode, format: format)
            eng.mainMixerNode.outputVolume = 0.24
            try? eng.start()
            engine = eng
            player = node
        }
        guard let eng = engine, let node = player else { return }
        if !eng.isRunning { try? eng.start() }
        playSeq += 1
        let seq = playSeq
        node.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
            self?.queue.async { self?.releaseEngine(after: seq) }
        }
        if !node.isPlaying { node.play() }
    }

    private func releaseEngine(after seq: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard seq == playSeq else { return }
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        for p in filePlayers.values { p.stop() }
        filePlayers.removeAll()
        playSeq += 1
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
        cache.removeAll()
    }

    private func synthesize(_ chime: NotchWidgetChime, format: AVAudioFormat) -> AVAudioPCMBuffer {
        let notes: [(freq: Double, start: Double, dur: Double, amp: Double)]
        switch chime {
        case .unlock:
            notes = [(880, 0.0, 0.08, 0.55), (1318.5, 0.045, 0.12, 0.45)]
        case .lock:
            notes = [(740, 0.0, 0.07, 0.48), (523.25, 0.04, 0.11, 0.42)]
        case .charging, .hourly:
            notes = [(587.33, 0.0, 0.10, 0.50), (880, 0.07, 0.16, 0.52), (1174.66, 0.14, 0.20, 0.35)]
        case .lowBattery, .lowPower:
            notes = [(440, 0.0, 0.12, 0.55), (349.23, 0.15, 0.18, 0.50)]
        case .bluetooth:
            notes = [(587.33, 0.0, 0.11, 0.32), (880.0, 0.085, 0.18, 0.28)]
        case .event, .directions:
            notes = [(783.99, 0.0, 0.10, 0.44), (1046.5, 0.08, 0.16, 0.46), (1318.5, 0.16, 0.22, 0.32)]
        case .sleep:
            notes = [(523.25, 0.0, 0.18, 0.35), (392.0, 0.12, 0.26, 0.30)]
        case .volumeTick, .haptic:
            notes = [(1180, 0.0, 0.022, 0.28)]
        }
        let totalSec = (notes.map { $0.start + $0.dur }.max() ?? 0.12) + 0.02
        let frameCount = AVAudioFrameCount(totalSec * sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
        buffer.frameLength = frameCount
        guard let samples = buffer.floatChannelData?[0] else { return buffer }
        for i in 0..<Int(frameCount) { samples[i] = 0 }
        for note in notes {
            let startIdx = Int(note.start * sampleRate)
            let count = Int(note.dur * sampleRate)
            for j in 0..<count {
                let idx = startIdx + j
                guard idx < Int(frameCount) else { break }
                let t = Double(j) / sampleRate
                let progress = Double(j) / Double(max(1, count))
                let attack = min(1.0, progress / 0.08)
                let decay = pow(1.0 - progress, 1.8)
                let env = attack * decay
                let wave = sin(2.0 * .pi * note.freq * t) * 0.78 + sin(4.0 * .pi * note.freq * t) * 0.22
                samples[idx] += Float(wave * env * note.amp)
            }
        }
        return buffer
    }
}
