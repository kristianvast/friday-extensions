import AppKit
import AVFoundation
import Foundation

enum NotchWidgetChime: String {
    case unlock
    case lock
    case charging
    case lowBattery
    case bluetooth
    case event
    case hudTick
}

final class NotchWidgetSoundEngine {
    static let shared = NotchWidgetSoundEngine()

    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private let sampleRate: Double = 44_100
    private var cache: [NotchWidgetChime: AVAudioPCMBuffer] = [:]

    private init() {}

    func performHaptic(_ enabled: Bool, pattern: NSHapticFeedbackManager.FeedbackPattern = .alignment) {
        guard enabled else { return }
        DispatchQueue.main.async {
            NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
        }
    }

    func play(_ chime: NotchWidgetChime, enabled: Bool) {
        guard enabled else { return }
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
        case .charging:
            notes = [(587.33, 0.0, 0.10, 0.50), (880, 0.07, 0.16, 0.52), (1174.66, 0.14, 0.20, 0.35)]
        case .lowBattery:
            notes = [(440, 0.0, 0.12, 0.55), (349.23, 0.15, 0.18, 0.50)]
        case .bluetooth:
            notes = [(659.25, 0.0, 0.09, 0.48), (987.77, 0.065, 0.15, 0.50)]
        case .event:
            notes = [(783.99, 0.0, 0.10, 0.44), (1046.5, 0.08, 0.16, 0.46), (1318.5, 0.16, 0.22, 0.32)]
        case .hudTick:
            notes = [(1120, 0.0, 0.025, 0.24)]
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
