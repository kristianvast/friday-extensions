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

    func clipIndex(zone: KeyZone, isDown: Bool, keyCode: Int64, seed: UInt64) -> Int {
        let range = (isDown ? zoneDownRange[zone] : zoneUpRange[zone]) ?? (0..<1)
        let count = max(1, range.count)
        if zone == .alpha && count > 1 {
            let base = Int(abs(keyCode)) % count
            let jitter = (seed & 3) == 0 ? 1 : 0
            return range.lowerBound + ((base + jitter) % count)
        }
        return range.lowerBound + Int(seed % UInt64(count))
    }
}

private struct DecodedKLKClip {
    let zoneID: UInt8
    let isDown: Bool
    let samples: [Float]
}

enum SoundBankBuilder {
    static let sampleRate: Double = 48_000

    static func build(switchID: String, customPack: CustomPackInfo?) -> SoundBankSnapshot {
        if let customPack, let loaded = loadCustomPack(customPack) {
            return loaded
        }
        let resolved = SwitchCatalog.resolve(switchID)?.slug ?? SwitchCatalog.defaultSlug
        if let embedded = loadEmbeddedPack(slug: resolved) {
            return embedded
        }
        return loadEmbeddedPack(slug: SwitchCatalog.defaultSlug) ?? fallbackEmptyBank(slug: resolved)
    }

    private static func loadEmbeddedPack(slug: String) -> SoundBankSnapshot? {
        guard let compressed = EmbeddedPacks.compressedData(for: slug),
              let rawClips = decodeKLK1(compressed: compressed) else {
            return nil
        }

        var byZoneDown: [KeyZone: [SoundClip]] = [:]
        var byZoneUp: [KeyZone: [SoundClip]] = [:]
        for item in rawClips {
            guard let zone = KeyZone(rawValue: item.zoneID) else { continue }
            if item.isDown {
                byZoneDown[zone, default: []].append(SoundClip(samples: item.samples))
            } else {
                byZoneUp[zone, default: []].append(SoundClip(samples: item.samples))
            }
        }

        let fallbackDown = byZoneDown[.alpha]?.first ?? SoundClip(samples: [0, 0])
        let fallbackUp = byZoneUp[.alpha]?.first ?? fallbackDown

        var clips: [SoundClip] = []
        var downRanges: [KeyZone: Range<Int>] = [:]
        var upRanges: [KeyZone: Range<Int>] = [:]

        for zone in KeyZone.allCases {
            let dList = (byZoneDown[zone]?.isEmpty == false) ? byZoneDown[zone]! : [fallbackDown]
            let dStart = clips.count
            clips.append(contentsOf: dList)
            downRanges[zone] = dStart..<clips.count

            let uList = (byZoneUp[zone]?.isEmpty == false) ? byZoneUp[zone]! : [fallbackUp]
            let uStart = clips.count
            clips.append(contentsOf: uList)
            upRanges[zone] = uStart..<clips.count
        }

        let mouse = loadEmbeddedMouseClips()
        let mouseDownIdx = clips.count
        clips.append(mouse.down)
        let mouseUpIdx = clips.count
        clips.append(mouse.up)
        let scrollIdx = clips.count
        clips.append(mouse.scroll)

        return SoundBankSnapshot(
            switchID: slug,
            clips: clips,
            zoneDownRange: downRanges,
            zoneUpRange: upRanges,
            mouseDownIndex: mouseDownIdx,
            mouseUpIndex: mouseUpIdx,
            scrollTickIndex: scrollIdx
        )
    }

    private static func loadEmbeddedMouseClips() -> (down: SoundClip, up: SoundClip, scroll: SoundClip) {
        let empty = SoundClip(samples: [0, 0])
        guard let compressed = EmbeddedPacks.compressedData(for: "mouse"),
              let rawClips = decodeKLK1(compressed: compressed) else {
            return (empty, empty, empty)
        }
        let down = rawClips.first { $0.zoneID == 7 }.map { SoundClip(samples: $0.samples) } ?? empty
        let up = rawClips.first { $0.zoneID == 8 }.map { SoundClip(samples: $0.samples) } ?? down
        let scroll = rawClips.first { $0.zoneID == 9 }.map { SoundClip(samples: $0.samples) } ?? up
        return (down, up, scroll)
    }

    private static func decodeKLK1(compressed: Data) -> [DecodedKLKClip]? {
        guard let raw = try? (compressed as NSData).decompressed(using: .zlib) as Data else {
            return nil
        }
        guard raw.count >= 10 else { return nil }
        return raw.withUnsafeBytes { buf -> [DecodedKLKClip]? in
            guard buf[0] == 0x4B, buf[1] == 0x4C, buf[2] == 0x4B, buf[3] == 0x31 else {
                return nil
            }
            let clipCount = Int(UInt16(buf[8]) | (UInt16(buf[9]) << 8))
            var offset = 10
            var out: [DecodedKLKClip] = []
            out.reserveCapacity(clipCount)
            let invScale: Float = 1.0 / 32768.0
            for _ in 0..<clipCount {
                guard offset + 6 <= buf.count else { return nil }
                let zoneID = buf[offset]
                let isDown = buf[offset + 1] != 0
                let sampleCount = Int(
                    UInt32(buf[offset + 2])
                        | (UInt32(buf[offset + 3]) << 8)
                        | (UInt32(buf[offset + 4]) << 16)
                        | (UInt32(buf[offset + 5]) << 24)
                )
                offset += 6
                let byteLen = sampleCount * 2
                guard offset + byteLen <= buf.count else { return nil }
                var samples = [Float](repeating: 0, count: sampleCount)
                for i in 0..<sampleCount {
                    let lo = UInt16(buf[offset + i * 2])
                    let hi = UInt16(buf[offset + i * 2 + 1])
                    let val = Int16(bitPattern: lo | (hi << 8))
                    samples[i] = Float(val) * invScale
                }
                offset += byteLen
                out.append(DecodedKLKClip(zoneID: zoneID, isDown: isDown, samples: samples))
            }
            return out
        }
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
        let fallbackUp = namedBuffers["up"] ?? attenuateClip(fallbackDown)

        for zone in KeyZone.allCases {
            let downPCM = namedBuffers["\(zone.name)-down"]
                ?? namedBuffers["\(zone.name)_down"]
                ?? namedBuffers[zone.name]
                ?? fallbackDown
            let upPCM = namedBuffers["\(zone.name)-up"]
                ?? namedBuffers["\(zone.name)_up"]
                ?? fallbackUp

            let dStart = clips.count
            clips.append(SoundClip(samples: downPCM))
            downRanges[zone] = dStart..<clips.count

            let uStart = clips.count
            clips.append(SoundClip(samples: upPCM))
            upRanges[zone] = uStart..<clips.count
        }

        let mouse = loadEmbeddedMouseClips()
        let mouseDownIdx = clips.count
        clips.append(namedBuffers["mouse-down"].map { SoundClip(samples: $0) } ?? namedBuffers["mouse"].map { SoundClip(samples: $0) } ?? mouse.down)
        let mouseUpIdx = clips.count
        clips.append(namedBuffers["mouse-up"].map { SoundClip(samples: $0) } ?? mouse.up)
        let scrollIdx = clips.count
        clips.append(namedBuffers["scroll"].map { SoundClip(samples: $0) } ?? mouse.scroll)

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
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ) else { return nil }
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

    private static func attenuateClip(_ samples: [Float]) -> [Float] {
        samples.map { $0 * 0.65 }
    }

    private static func fallbackEmptyBank(slug: String) -> SoundBankSnapshot {
        let clip = SoundClip(samples: [0, 0])
        var ranges: [KeyZone: Range<Int>] = [:]
        for zone in KeyZone.allCases { ranges[zone] = 0..<1 }
        return SoundBankSnapshot(
            switchID: slug,
            clips: [clip],
            zoneDownRange: ranges,
            zoneUpRange: ranges,
            mouseDownIndex: 0,
            mouseUpIndex: 0,
            scrollTickIndex: 0
        )
    }
}
