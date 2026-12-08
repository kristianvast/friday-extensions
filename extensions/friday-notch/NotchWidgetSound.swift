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

    var assetFilename: String {
        switch self {
        case .unlock: return "unlock.caf"
        case .lock: return "lock.caf"
        case .charging: return "chime.caf"
        case .lowBattery: return "low-battery.caf"
        case .lowPower: return "low-power.caf"
        case .bluetooth: return "alt-jingle.m4a"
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
    private var filePlayers: [AVAudioPlayer] = []
    private let sampleRate: Double = 44_100
    private var cache: [NotchWidgetChime: AVAudioPCMBuffer] = [:]

    private init() {}

    func performHaptic(_ enabled: Bool, pattern: NSHapticFeedbackManager.FeedbackPattern = .alignment) {
        guard enabled else { return }
        DispatchQueue.main.async {
            NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
        }
    }

    func play(_ chime: NotchWidgetChime, enabled: Bool, volume: Float = 0.72) {
        guard enabled else { return }
        let localPath = NotchWidgetSettingsStore.assetPath(chime.assetFilename)
        if !localPath.isEmpty {
            playLocalFile(url: URL(fileURLWithPath: localPath), volume: volume)
            return
        }
        playSynthesized(chime)
    }

    private func playLocalFile(url: URL, volume: Float) {
        lock.lock()
        filePlayers.removeAll { !$0.isPlaying }
        if let p = try? AVAudioPlayer(contentsOf: url) {
            p.volume = volume
            p.prepareToPlay()
            p.play()
            filePlayers.append(p)
        }
        lock.unlock()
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
        node.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        if !node.isPlaying { node.play() }
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        for p in filePlayers { p.stop() }
        filePlayers.removeAll()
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
            notes = [(659.25, 0.0, 0.09, 0.48), (987.77, 0.065, 0.15, 0.50)]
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
