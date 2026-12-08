import AVFoundation
import Foundation

struct SoundClip {
    let samples: [Float]
}

struct SoundBankSnapshot {
    let switchID: String
    let clips: [SoundClip]
    let zoneDownRange: [KeyZone: Range<Int>]
    let zoneUpRange: [KeyZone: Range<Int>]
    let mouseDownIndex: Int
    let mouseUpIndex: Int
    let scrollTickIndex: Int

    func randomClipIndex(zone: KeyZone, isDown: Bool, seed: UInt64) -> Int {
        let range = (isDown ? zoneDownRange[zone] : zoneUpRange[zone]) ?? (0..<1)
        let count = max(1, range.count)
        return range.lowerBound + Int(seed % UInt64(count))
    }
}

private struct Biquad {
    private var b0: Double = 0
    private var b1: Double = 0
    private var b2: Double = 0
    private var a1: Double = 0
    private var a2: Double = 0
    private var z1: Double = 0
    private var z2: Double = 0

    static func bandPass(sampleRate: Double, freq: Double, q: Double) -> Biquad {
        let clampedFreq = max(30, min(sampleRate * 0.45, freq))
        let w0 = 2.0 * Double.pi * clampedFreq / sampleRate
        let alpha = sin(w0) / max(0.2, 2.0 * q)
        let cosW = cos(w0)
        let a0 = 1.0 + alpha
        var f = Biquad()
        f.b0 = alpha / a0
        f.b1 = 0
        f.b2 = -alpha / a0
        f.a1 = (-2.0 * cosW) / a0
        f.a2 = (1.0 - alpha) / a0
        return f
    }

    static func lowPass(sampleRate: Double, freq: Double, q: Double) -> Biquad {
        let clampedFreq = max(40, min(sampleRate * 0.45, freq))
        let w0 = 2.0 * Double.pi * clampedFreq / sampleRate
        let alpha = sin(w0) / max(0.2, 2.0 * q)
        let cosW = cos(w0)
        let a0 = 1.0 + alpha
        var f = Biquad()
        f.b0 = ((1.0 - cosW) * 0.5) / a0
        f.b1 = (1.0 - cosW) / a0
        f.b2 = ((1.0 - cosW) * 0.5) / a0
        f.a1 = (-2.0 * cosW) / a0
        f.a2 = (1.0 - alpha) / a0
        return f
    }

    mutating func process(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
}

private struct XorShift64 {
    var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }

    mutating func nextUInt64() -> UInt64 {
        var x = state
        x ^= x << 13
        x ^= x >> 7
        x ^= x << 17
        state = x
        return x
    }

    mutating func nextSignedUnit() -> Double {
        let unit = Double(nextUInt64() >> 11) / Double(1 << 53)
        return unit * 2.0 - 1.0
    }
}

enum SoundBankBuilder {
    static let sampleRate: Double = 48_000
    private static let variantsPerZone = 6

    static func build(switchID: String, customPack: CustomPackInfo?) -> SoundBankSnapshot {
        if let customPack, let loaded = loadCustomPack(customPack) {
            return loaded
        }
        let spec = SwitchCatalog.resolve(switchID) ?? SwitchCatalog.builtIn[0]
        return synthesize(spec: spec)
    }

    static func synthesize(spec: SwitchAcousticSpec) -> SoundBankSnapshot {
        var clips: [SoundClip] = []
        var downRanges: [KeyZone: Range<Int>] = [:]
        var upRanges: [KeyZone: Range<Int>] = [:]

        for (zoneIdx, zone) in KeyZone.allCases.enumerated() {
            let downStart = clips.count
            for variant in 0..<variantsPerZone {
                let seed = mixSeed(spec.slug, zoneIdx, variant, 1)
                clips.append(SoundClip(samples: renderKey(spec: spec, zone: zone, isDown: true, variant: variant, seed: seed)))
            }
            downRanges[zone] = downStart..<clips.count

            let upStart = clips.count
            for variant in 0..<variantsPerZone {
                let seed = mixSeed(spec.slug, zoneIdx, variant, 2)
                clips.append(SoundClip(samples: renderKey(spec: spec, zone: zone, isDown: false, variant: variant, seed: seed)))
            }
            upRanges[zone] = upStart..<clips.count
        }

        let mouseDownIdx = clips.count
        clips.append(SoundClip(samples: renderMouse(isDown: true)))
        let mouseUpIdx = clips.count
        clips.append(SoundClip(samples: renderMouse(isDown: false)))
        let scrollIdx = clips.count
        clips.append(SoundClip(samples: renderScrollTick()))

        return SoundBankSnapshot(
            switchID: spec.slug,
            clips: clips,
            zoneDownRange: downRanges,
            zoneUpRange: upRanges,
            mouseDownIndex: mouseDownIdx,
            mouseUpIndex: mouseUpIdx,
            scrollTickIndex: scrollIdx
        )
    }

    private static func renderKey(
        spec: SwitchAcousticSpec,
        zone: KeyZone,
        isDown: Bool,
        variant: Int,
        seed: UInt64
    ) -> [Float] {
        var rng = XorShift64(seed: seed)
        let jitter = 1.0 + (Double(variant) - 2.5) * 0.014 + rng.nextSignedUnit() * 0.012
        let zoneFreqScale: Double
        let zoneDecayScale: Double
        let zoneGainScale: Double
        var stabilizerDelayMs: Double = 0
        var stabilizerGain: Double = 0

        switch zone {
        case .alpha:
            zoneFreqScale = 1.0; zoneDecayScale = 1.0; zoneGainScale = 1.0
        case .space:
            zoneFreqScale = 0.72; zoneDecayScale = 1.42; zoneGainScale = 1.12
            stabilizerDelayMs = 2.4; stabilizerGain = 0.30
        case .enter:
            zoneFreqScale = 0.78; zoneDecayScale = spec.enterDecayScale; zoneGainScale = 1.06
            stabilizerDelayMs = 2.0; stabilizerGain = 0.24
        case .backspace:
            zoneFreqScale = 0.85; zoneDecayScale = 1.24; zoneGainScale = 1.03
            stabilizerDelayMs = 1.7; stabilizerGain = 0.18
        case .modifier:
            zoneFreqScale = 0.90; zoneDecayScale = 1.12; zoneGainScale = 0.92
        case .numpad:
            zoneFreqScale = 0.96; zoneDecayScale = 1.04; zoneGainScale = 0.98
        case .function:
            zoneFreqScale = 1.09; zoneDecayScale = 0.88; zoneGainScale = 0.88
        }

        let phaseFreq = isDown ? 1.0 : spec.upCentroidRatio
        let phaseGain = isDown ? 1.0 : spec.upGainRatio
        let baseDecayMs = (isDown ? spec.downDecayMs : spec.upDecayMs) * zoneDecayScale
        let totalMs = max(36.0, min(160.0, baseDecayMs * 3.8 + 14.0))
        let count = Int(sampleRate * totalMs / 1000.0)

        let bodyFreq = (zone == .space ? spec.spaceResonanceHz : spec.bodyHz * zoneFreqScale) * phaseFreq * jitter
        var subFilter = Biquad.bandPass(sampleRate: sampleRate, freq: spec.subHz * (zone == .space ? 0.92 : zoneFreqScale) * jitter, q: 1.4)
        var bodyFilter = Biquad.bandPass(sampleRate: sampleRate, freq: bodyFreq, q: zone == .space ? max(1.2, spec.bodyQ * 0.75) : spec.bodyQ)
        var presFilter = Biquad.bandPass(sampleRate: sampleRate, freq: spec.presenceHz * zoneFreqScale * phaseFreq * jitter, q: spec.presenceQ)
        var airFilter = Biquad.bandPass(sampleRate: sampleRate, freq: spec.airHz * zoneFreqScale * phaseFreq * jitter, q: 1.6)
        var dcFilter = Biquad.lowPass(sampleRate: sampleRate, freq: zone == .space ? 2800 : 11_500, q: 0.707)

        let burstSamples = max(8, Int(sampleRate * spec.clickBurstMs / 1000.0))
        let preOffset = (isDown && spec.isTactile) ? Int(sampleRate * 0.0017) : 0
        let stabOffset = stabilizerDelayMs > 0 ? Int(sampleRate * stabilizerDelayMs / 1000.0) : 0

        let subDecay = max(0.004, (baseDecayMs * 1.15) / 1000.0)
        let bodyDecay = max(0.003, (baseDecayMs * 0.85) / 1000.0)
        let presDecay = max(0.002, (baseDecayMs * 0.42) / 1000.0)
        let airDecay = max(0.0012, (baseDecayMs * 0.20) / 1000.0)

        var raw = [Double](repeating: 0, count: count)
        for i in 0..<count {
            let mainIdx = i - preOffset
            var exc = 0.0

            if preOffset > 0 && i < preOffset {
                let env = sin(Double.pi * Double(i) / Double(preOffset))
                exc += (0.32 * env + 0.18 * rng.nextSignedUnit() * env)
            }

            if mainIdx >= 0 && mainIdx < burstSamples {
                let norm = Double(mainIdx) / Double(burstSamples)
                let pulse = pow(1.0 - norm, 1.5 + spec.transientSharpness * 2.5)
                let impulse = mainIdx < 3 ? (1.0 - Double(mainIdx) * 0.28) * spec.transientSharpness : 0.0
                exc += impulse * 1.35 + rng.nextSignedUnit() * pulse * 0.85
            }

            if stabOffset > 0 {
                let stabIdx = mainIdx - stabOffset
                if stabIdx >= 0 && stabIdx < burstSamples / 2 {
                    let norm = Double(stabIdx) / Double(max(1, burstSamples / 2))
                    exc += rng.nextSignedUnit() * (1.0 - norm) * stabilizerGain * 0.9
                }
            }

            let t = max(0.0, Double(mainIdx)) / sampleRate
            let sSub = subFilter.process(exc) * exp(-t / subDecay) * spec.subGain * 2.4
            let sBody = bodyFilter.process(exc) * exp(-t / bodyDecay) * spec.bodyGain * 2.2
            let sPres = presFilter.process(exc) * exp(-t / presDecay) * spec.presenceGain * 2.0
            let sAir = airFilter.process(exc) * exp(-t / airDecay) * spec.airGain * 1.6

            let fadeOut = i > count - 96 ? Double(count - i) / 96.0 : 1.0
            raw[i] = dcFilter.process(sSub + sBody + sPres + sAir) * fadeOut
        }

        let peak = raw.reduce(0.0) { max($0, abs($1)) }
        let targetPeak = min(0.92, 0.72 * phaseGain * zoneGainScale)
        let normGain = peak > 1e-6 ? targetPeak / peak : 0.0
        return raw.map { Float(tanh($0 * normGain * 1.15)) }
    }

    private static func renderMouse(isDown: Bool) -> [Float] {
        var rng = XorShift64(seed: isDown ? 0xA11CE01 : 0xA11CE02)
        let count = Int(sampleRate * (isDown ? 0.022 : 0.016))
        var hi = Biquad.bandPass(sampleRate: sampleRate, freq: isDown ? 4300 : 5200, q: 3.4)
        var mid = Biquad.bandPass(sampleRate: sampleRate, freq: isDown ? 1750 : 2100, q: 2.2)
        var low = Biquad.bandPass(sampleRate: sampleRate, freq: 380, q: 1.5)
        let decay = isDown ? 0.0038 : 0.0028
        var out = [Double](repeating: 0, count: count)
        for i in 0..<count {
            let exc = i < 24 ? (i < 2 ? 1.2 : rng.nextSignedUnit() * (1.0 - Double(i) / 24.0)) : 0.0
            let t = Double(i) / sampleRate
            let env = exp(-t / decay)
            let snap = (hi.process(exc) * 1.1 + mid.process(exc) * 0.75 + low.process(exc) * 0.35) * env
            let tailFade = i > count - 48 ? Double(count - i) / 48.0 : 1.0
            out[i] = snap * tailFade
        }
        let peak = out.reduce(0.0) { max($0, abs($1)) }
        let scale = peak > 1e-6 ? (isDown ? 0.62 : 0.36) / peak : 0.0
        return out.map { Float($0 * scale) }
    }

    private static func renderScrollTick() -> [Float] {
        var rng = XorShift64(seed: 0x5C8011)
        let count = Int(sampleRate * 0.014)
        var tick = Biquad.bandPass(sampleRate: sampleRate, freq: 2450, q: 3.8)
        var body = Biquad.bandPass(sampleRate: sampleRate, freq: 690, q: 2.5)
        var out = [Double](repeating: 0, count: count)
        for i in 0..<count {
            let exc = i < 14 ? (i == 0 ? 1.0 : rng.nextSignedUnit() * 0.55 * (1.0 - Double(i) / 14.0)) : 0.0
            let t = Double(i) / sampleRate
            out[i] = (tick.process(exc) * 0.9 + body.process(exc) * 0.6) * exp(-t / 0.0022)
        }
        let peak = out.reduce(0.0) { max($0, abs($1)) }
        let scale = peak > 1e-6 ? 0.38 / peak : 0.0
        return out.map { Float($0 * scale) }
    }

    private static func loadCustomPack(_ pack: CustomPackInfo) -> SoundBankSnapshot? {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: pack.directory, includingPropertiesForKeys: nil)) ?? []
        let audioFiles = files
            .filter { ["wav", "caf", "aiff", "m4a", "mp3"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }

        var namedBuffers: [String: [Float]] = [:]
        for file in audioFiles {
            if let pcm = decodeAudioFile(url: file) {
                namedBuffers[file.deletingPathExtension().lastPathComponent.lowercased()] = pcm
            }
        }
        guard !namedBuffers.isEmpty else { return nil }

        let allLoaded = namedBuffers.values.map { SoundClip(samples: $0) }
        var clips: [SoundClip] = []
        var downRanges: [KeyZone: Range<Int>] = [:]
        var upRanges: [KeyZone: Range<Int>] = [:]

        let fallbackDown = namedBuffers["down"] ?? namedBuffers["alpha"] ?? allLoaded[0].samples
        let fallbackUp = namedBuffers["up"] ?? attenuateAndBrighten(fallbackDown)

        for zone in KeyZone.allCases {
            let downPCM = namedBuffers["\(zone.rawValue)-down"]
                ?? namedBuffers["\(zone.rawValue)_down"]
                ?? namedBuffers[zone.rawValue]
                ?? fallbackDown
            let upPCM = namedBuffers["\(zone.rawValue)-up"]
                ?? namedBuffers["\(zone.rawValue)_up"]
                ?? fallbackUp

            let dStart = clips.count
            clips.append(SoundClip(samples: downPCM))
            downRanges[zone] = dStart..<clips.count

            let uStart = clips.count
            clips.append(SoundClip(samples: upPCM))
            upRanges[zone] = uStart..<clips.count
        }

        let mouseDownIdx = clips.count
        clips.append(SoundClip(samples: namedBuffers["mouse-down"] ?? namedBuffers["mouse"] ?? renderMouse(isDown: true)))
        let mouseUpIdx = clips.count
        clips.append(SoundClip(samples: namedBuffers["mouse-up"] ?? renderMouse(isDown: false)))
        let scrollIdx = clips.count
        clips.append(SoundClip(samples: namedBuffers["scroll"] ?? renderScrollTick()))

        return SoundBankSnapshot(
            switchID: pack.id,
            clips: clips,
            zoneDownRange: downRanges,
            zoneUpRange: upRanges,
            mouseDownIndex: mouseDownIdx,
            mouseUpIndex: mouseUpIdx,
            scrollTickIndex: scrollIdx
        )
    }

    private static func decodeAudioFile(url: URL) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        )
        guard let targetFormat else { return nil }
        let srcFormat = file.processingFormat
        let frameCount = AVAudioFrameCount(min(file.length, 48_000 * 2))
        guard frameCount > 0, let srcBuf = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: frameCount) else { return nil }
        do { try file.read(into: srcBuf, frameCount: frameCount) } catch { return nil }

        let ratio = sampleRate / srcFormat.sampleRate
        let outCap = AVAudioFrameCount(Double(srcBuf.frameLength) * ratio + 64)
        guard let converter = AVAudioConverter(from: srcFormat, to: targetFormat),
              let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCap) else { return nil }

        var consumed = false
        var err: NSError?
        converter.convert(to: outBuf, error: &err) { _, status in
            if consumed {
                status.pointee = .endOfStream
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return srcBuf
        }
        guard err == nil, let ptr = outBuf.floatChannelData?[0], outBuf.frameLength > 0 else { return nil }
        var samples = Array(UnsafeBufferPointer(start: ptr, count: Int(outBuf.frameLength)))
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        if peak > 0.92 {
            let scale = 0.85 / peak
            for i in samples.indices { samples[i] *= scale }
        }
        return samples
    }

    private static func attenuateAndBrighten(_ samples: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: samples.count)
        var prev: Float = 0
        for i in samples.indices {
            let hp = samples[i] - 0.55 * prev
            prev = samples[i]
            out[i] = hp * 0.62
        }
        return out
    }

    private static func mixSeed(_ slug: String, _ a: Int, _ b: Int, _ c: Int) -> UInt64 {
        var h: UInt64 = 14695981039346656037
        for byte in slug.utf8 {
            h ^= UInt64(byte)
            h &*= 1099511628211
        }
        h ^= UInt64(a) &* 0x9E3779B97F4A7C15
        h ^= UInt64(b) &* 0xBF58476D1CE4E5B9
        h ^= UInt64(c) &* 0x94D049BB133111EB
        return h
    }
}
