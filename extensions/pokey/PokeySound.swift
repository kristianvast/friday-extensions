import AVFoundation
import Foundation

final class PokeySound: @unchecked Sendable {
    private let lock = NSLock()
    private var players: [AVAudioPlayer] = []
    private var cache: [String: Data] = [:]

    func play(preset: SoundPreset, customPath: String?, level: TapLevel, volume: Double, muted: Bool) {
        guard !muted, preset != .none, volume > 0.001 else { return }
        guard ProcessInfo.processInfo.environment["FRIDAY_POKEY_HEADLESS"] != "1" else { return }

        let gain = Float(min(1.0, max(0.05, volume * (0.65 + Double(level.rank) * 0.12))))
        let player: AVAudioPlayer?
        if preset == .custom, let customPath, FileManager.default.fileExists(atPath: customPath) {
            player = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: customPath))
        } else {
            let data = cachedWav(preset: preset, level: level)
            player = try? AVAudioPlayer(data: data)
        }
        guard let player else { return }
        player.volume = gain
        player.prepareToPlay()
        player.play()

        lock.withLock {
            players.removeAll { !$0.isPlaying }
            players.append(player)
        }
    }

    func stopAll() {
        lock.withLock {
            players.forEach { $0.stop() }
            players.removeAll()
        }
    }

    func cachedWav(preset: SoundPreset, level: TapLevel) -> Data {
        let key = "\(preset.rawValue)-\(level.rawValue)"
        if let existing = lock.withLock({ cache[key] }) { return existing }
        let generated = Self.synthesizeWav(preset: preset, level: level)
        lock.withLock { cache[key] = generated }
        return generated
    }

    static func synthesizeWav(preset: SoundPreset, level: TapLevel) -> Data {
        let sampleRate = 44_100
        let duration: Double
        switch preset {
        case .none: return Data()
        case .knock: duration = 0.095
        case .tap: duration = 0.055
        case .pop: duration = 0.075
        case .slap: duration = 0.11
        case .boop: duration = 0.095
        case .custom: duration = 0.08
        }

        let frames = Int(Double(sampleRate) * duration)
        let pitchBoost = 1.0 + Double(level.rank) * 0.085
        var pcm = Data(capacity: frames * 2)
        var rng: UInt64 = 0x9E37_79B9_7F4A_7C15 ^ UInt64(level.rank + 1)

        for i in 0..<frames {
            let t = Double(i) / Double(sampleRate)
            let u = Double(i) / Double(max(1, frames - 1))
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            let noise = (Double(Int64(bitPattern: rng) >> 33) / Double(1 << 30))

            let sample: Double
            switch preset {
            case .knock, .custom:
                let env = exp(-t * 48.0)
                let body = sin(2 * .pi * (175.0 * pitchBoost) * t) * 0.65
                let wood = sin(2 * .pi * (420.0 * pitchBoost) * t) * 0.35 * exp(-t * 75.0)
                let transient = noise * exp(-t * 280.0) * 0.45
                sample = (body + wood + transient) * env
            case .tap:
                let env = exp(-t * 95.0)
                let click = sin(2 * .pi * (1150.0 * pitchBoost) * t) * 0.55 + noise * exp(-t * 360.0) * 0.5
                sample = click * env
            case .pop:
                let freq = (260.0 + 520.0 * u) * pitchBoost
                let env = sin(.pi * min(1.0, u * 1.15)) * exp(-t * 34.0)
                sample = sin(2 * .pi * freq * t) * env * 0.9
            case .slap:
                let env = exp(-t * 38.0)
                let smack = noise * exp(-t * 68.0) * 0.72 + sin(2 * .pi * (135.0 * pitchBoost) * t) * 0.48
                sample = smack * env
            case .boop:
                let freq = (480.0 - 110.0 * u) * pitchBoost
                let env = exp(-t * 28.0) * min(1.0, t / 0.004)
                sample = (sin(2 * .pi * freq * t) * 0.7 + sin(4 * .pi * freq * t) * 0.2) * env
            case .none:
                sample = 0
            }

            let clamped = max(-0.98, min(0.98, sample))
            var int16 = Int16(clamped * 32767.0).littleEndian
            withUnsafeBytes(of: &int16) { pcm.append(contentsOf: $0) }
        }

        return wrapWav(pcm: pcm, sampleRate: UInt32(sampleRate))
    }

    private static func wrapWav(pcm: Data, sampleRate: UInt32) -> Data {
        let dataSize = UInt32(pcm.count)
        let riffSize = 36 + dataSize
        var out = Data(capacity: Int(44 + dataSize))
        out.append(contentsOf: "RIFF".utf8)
        appendLE(&out, riffSize)
        out.append(contentsOf: "WAVEfmt ".utf8)
        appendLE(&out, UInt32(16))
        appendLE(&out, UInt16(1))
        appendLE(&out, UInt16(1))
        appendLE(&out, sampleRate)
        appendLE(&out, sampleRate * 2)
        appendLE(&out, UInt16(2))
        appendLE(&out, UInt16(16))
        out.append(contentsOf: "data".utf8)
        appendLE(&out, dataSize)
        out.append(pcm)
        return out
    }

    private static func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
