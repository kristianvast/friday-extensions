import AVFoundation
import Foundation

final class PaperSounds: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = true
    private var built = false
    private var nextIdx = 0
    private var rips: [AVAudioPlayer] = []
    private var turns: [AVAudioPlayer] = []
    private var lands: [AVAudioPlayer] = []

    var isEnabled: Bool {
        get { lock.withLock { enabled } }
        set { lock.withLock { enabled = newValue } }
    }

    private var isHeadless: Bool {
        ProcessInfo.processInfo.environment["FRIDAY_DAYPAD_HEADLESS"] == "1"
    }

    func playTurn(volume: Float = 0.85) {
        play(pool: \.turns, volume: volume)
    }

    func playRip(volume: Float = 0.85) {
        play(pool: \.rips, volume: volume)
    }

    func playLand(volume: Float = 0.72) {
        play(pool: \.lands, volume: volume)
    }

    func stopAll() {
        lock.withLock {
            (rips + turns + lands).forEach { $0.stop() }
        }
    }

    private func play(pool keyPath: KeyPath<PaperSounds, [AVAudioPlayer]>, volume: Float) {
        guard !isHeadless else { return }
        lock.lock()
        defer { lock.unlock() }
        guard enabled else { return }
        if !built { buildLocked() }
        let players = self[keyPath: keyPath]
        guard !players.isEmpty else { return }
        let idx = nextIdx % players.count
        nextIdx &+= 1
        let player = players[idx]
        player.stop()
        player.currentTime = 0
        player.volume = min(1.0, max(0.05, volume))
        player.play()
    }

    private func buildLocked() {
        built = true
        rips = [40, 41].compactMap { Self.makePlayer(samples: Self.synthRip(seed: $0)) }
        turns = [10, 11].compactMap { Self.makePlayer(samples: Self.synthTurn(seed: $0)) }
        lands = [20, 21].compactMap { Self.makePlayer(samples: Self.synthLand(seed: $0)) }
    }

    private struct SplitMix64 {
        var state: UInt64

        mutating func nextUnit() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            let mixed = z ^ (z >> 31)
            return Double(mixed >> 11) / 9_007_199_254_740_992.0
        }
    }

    static func synthRip(seed: Int) -> [Float] {
        let count = 7056
        var out = [Float](repeating: 0, count: count)
        var rng = SplitMix64(state: UInt64(bitPattern: Int64(seed)))
        var burstRemaining = 0
        var burstGain: Float = 0
        var prevNoise: Float = 0

        for i in 0..<count {
            if burstRemaining <= 0 {
                burstRemaining = Int(rng.nextUnit() * 50.0) + 25
                let u = Float(rng.nextUnit())
                burstGain = u * u * u
            }
            burstRemaining -= 1

            let noise = Float(rng.nextUnit() * 2.0 - 1.0)
            let highPassed = noise - 0.82 * prevNoise
            prevNoise = noise

            let t = Float(i) / Float(count)
            let attack = min(t * 40.0, 1.0)
            let decay = (1.0 - t) * (1.0 - t)
            out[i] = decay * attack * highPassed * (burstGain * 0.8 + 0.2) * 0.6
        }
        return out
    }

    static func synthTurn(seed: Int) -> [Float] {
        let count = 10584
        var out = [Float](repeating: 0, count: count)
        var rng = SplitMix64(state: UInt64(bitPattern: Int64(seed)))
        var lpFast: Float = 0
        var lpSlow: Float = 0

        for i in 0..<count {
            let noise = Float(rng.nextUnit() * 2.0 - 1.0)
            let t = Float(i) / Float(count)
            let warped = powf(t, 0.7)
            let env = sinf(warped * Float.pi)

            lpFast += (env * 0.3 + 0.05) * (noise - lpFast)
            lpSlow += 0.04 * (noise - lpSlow)

            var crackle: Float = 0
            if rng.nextUnit() < 0.004 {
                crackle = Float(rng.nextUnit() - 0.5) * 0.5
            }
            out[i] = env * env * ((lpFast - lpSlow) * 1.6 + env * crackle) * 0.7
        }
        return out
    }

    static func synthLand(seed: Int) -> [Float] {
        let count = 3087
        var out = [Float](repeating: 0, count: count)
        var rng = SplitMix64(state: UInt64(bitPattern: Int64(seed)))
        var lp: Float = 0

        for i in 0..<count {
            let noise = Float(rng.nextUnit() * 2.0 - 1.0)
            lp += (noise - lp) * 0.1
            let t = Float(i) / Float(count)
            let attack = min(t * 60.0, 1.0)
            let decay = expf(-7.0 * t)
            out[i] = decay * attack * lp * 1.8
        }
        return out
    }

    static func encodeWAV(samples: [Float], sampleRate: UInt32 = 44100) -> Data {
        let dataSize = UInt32(samples.count * 2)
        var data = Data(capacity: 44 + Int(dataSize))

        func appendU32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendU16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: "RIFF".utf8)
        appendU32(36 + dataSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendU32(16)
        appendU16(1)
        appendU16(1)
        appendU32(sampleRate)
        appendU32(sampleRate * 2)
        appendU16(2)
        appendU16(16)
        data.append(contentsOf: "data".utf8)
        appendU32(dataSize)

        for s in samples {
            let clamped = max(-1.0, min(1.0, s))
            var pcm = Int16(clamped * 32767.0).littleEndian
            withUnsafeBytes(of: &pcm) { data.append(contentsOf: $0) }
        }
        return data
    }

    private static func makePlayer(samples: [Float]) -> AVAudioPlayer? {
        let wav = encodeWAV(samples: samples)
        guard let player = try? AVAudioPlayer(data: wav) else { return nil }
        player.prepareToPlay()
        return player
    }
}
