import Foundation

struct MidiNote {
    let pitch: Int
    let start: Double
    let duration: Double
    let velocity: Int
    let mute: Bool
}

enum MidiCodec {
    private static let ticksPerQuarter: UInt16 = 480

    static func encode(
        notes: [MidiNote],
        tempo: Double = 120.0,
        signatureNumerator: Int = 4,
        signatureDenominator: Int = 4,
        trackName: String = "Friday MIDI"
    ) -> Data {
        struct RawEvent {
            let tick: Int
            let order: Int
            let bytes: [UInt8]
        }

        var events: [RawEvent] = []

        let nameBytes = Array(trackName.utf8)
        events.append(RawEvent(tick: 0, order: 0, bytes: [0xFF, 0x03] + encodeVLQ(nameBytes.count) + nameBytes))

        let clampedTempo = max(20.0, min(999.0, tempo))
        let usPerQuarter = Int(round(60_000_000.0 / clampedTempo))
        events.append(RawEvent(tick: 0, order: 0, bytes: [
            0xFF, 0x51, 0x03,
            UInt8((usPerQuarter >> 16) & 0xFF),
            UInt8((usPerQuarter >> 8) & 0xFF),
            UInt8(usPerQuarter & 0xFF),
        ]))

        let ddPower = max(0, min(6, Int(round(log2(Double(max(1, signatureDenominator)))))))
        events.append(RawEvent(tick: 0, order: 0, bytes: [
            0xFF, 0x58, 0x04,
            UInt8(max(1, min(32, signatureNumerator))),
            UInt8(ddPower),
            24,
            8,
        ]))

        let tpq = Double(ticksPerQuarter)
        for note in notes where !note.mute {
            let p = UInt8(max(0, min(127, note.pitch)))
            let v = UInt8(max(1, min(127, note.velocity)))
            let startTick = max(0, Int(round(note.start * tpq)))
            let durTicks = max(1, Int(round(note.duration * tpq)))
            events.append(RawEvent(tick: startTick, order: 2, bytes: [0x90, p, v]))
            events.append(RawEvent(tick: startTick + durTicks, order: 1, bytes: [0x80, p, 0]))
        }

        events.sort { lhs, rhs in
            if lhs.tick != rhs.tick { return lhs.tick < rhs.tick }
            return lhs.order < rhs.order
        }

        var trackBody = Data()
        var lastTick = 0
        for ev in events {
            let delta = max(0, ev.tick - lastTick)
            lastTick = ev.tick
            trackBody.append(contentsOf: encodeVLQ(delta))
            trackBody.append(contentsOf: ev.bytes)
        }
        trackBody.append(contentsOf: [0x00, 0xFF, 0x2F, 0x00])

        var file = Data()
        file.append(contentsOf: [0x4D, 0x54, 0x68, 0x64])
        file.append(contentsOf: be32(6))
        file.append(contentsOf: be16(0))
        file.append(contentsOf: be16(1))
        file.append(contentsOf: be16(ticksPerQuarter))

        file.append(contentsOf: [0x4D, 0x54, 0x72, 0x6B])
        file.append(contentsOf: be32(UInt32(trackBody.count)))
        file.append(trackBody)
        return file
    }

    static func decode(_ data: Data) throws -> (notes: [MidiNote], lengthBeats: Double) {
        let bytes = [UInt8](data)
        guard bytes.count >= 14,
              bytes[0] == 0x4D, bytes[1] == 0x54, bytes[2] == 0x68, bytes[3] == 0x64 else {
            throw NSError(domain: "MidiCodec", code: 1, userInfo: [NSLocalizedDescriptionKey: "Not a valid Standard MIDI file."])
        }
        let headerLen = Int(readBE32(bytes, 4))
        let numTracks = Int(readBE16(bytes, 10))
        let division = Int(readBE16(bytes, 12))
        let tpq = Double(max(1, division & 0x7FFF))

        var pos = 8 + headerLen
        var allNotes: [MidiNote] = []
        var maxTick = 0

        for _ in 0..<numTracks {
            guard pos + 8 <= bytes.count,
                  bytes[pos] == 0x4D, bytes[pos + 1] == 0x54, bytes[pos + 2] == 0x72, bytes[pos + 3] == 0x6B else {
                break
            }
            let trackLen = Int(readBE32(bytes, pos + 4))
            let end = min(bytes.count, pos + 8 + trackLen)
            var i = pos + 8
            var tick = 0
            var runningStatus: UInt8 = 0
            var active: [Int: [(start: Int, velocity: Int)]] = [:]

            while i < end {
                let (delta, nextIdx) = readVLQ(bytes, i, end)
                tick += delta
                i = nextIdx
                guard i < end else { break }

                var status = bytes[i]
                if status & 0x80 != 0 {
                    i += 1
                    if status < 0xF0 { runningStatus = status }
                } else {
                    status = runningStatus
                }

                if status == 0xFF {
                    guard i < end else { break }
                    i += 1
                    let (metaLen, afterLen) = readVLQ(bytes, i, end)
                    i = min(end, afterLen + metaLen)
                } else if status == 0xF0 || status == 0xF7 {
                    let (sysexLen, afterLen) = readVLQ(bytes, i, end)
                    i = min(end, afterLen + sysexLen)
                } else {
                    let kind = status & 0xF0
                    if kind == 0xC0 || kind == 0xD0 {
                        i = min(end, i + 1)
                    } else if kind == 0x90 || kind == 0x80 {
                        guard i + 1 < end else { break }
                        let pitch = Int(bytes[i] & 0x7F)
                        let vel = Int(bytes[i + 1] & 0x7F)
                        i += 2
                        if kind == 0x90 && vel > 0 {
                            active[pitch, default: []].append((start: tick, velocity: vel))
                        } else if var stack = active[pitch], !stack.isEmpty {
                            let started = stack.removeFirst()
                            active[pitch] = stack
                            let dur = max(1, tick - started.start)
                            allNotes.append(MidiNote(
                                pitch: pitch,
                                start: Double(started.start) / tpq,
                                duration: Double(dur) / tpq,
                                velocity: started.velocity,
                                mute: false
                            ))
                            maxTick = max(maxTick, tick)
                        }
                    } else {
                        i = min(end, i + 2)
                    }
                }
            }
            pos = end
        }

        allNotes.sort { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.pitch < rhs.pitch
        }
        let rawBeats = Double(maxTick) / tpq
        let lengthBeats = max(4.0, ceil(rawBeats / 4.0) * 4.0)
        return (allNotes, lengthBeats)
    }

    private static func encodeVLQ(_ value: Int) -> [UInt8] {
        var v = max(0, value)
        var bytes: [UInt8] = [UInt8(v & 0x7F)]
        v >>= 7
        while v > 0 {
            bytes.insert(UInt8((v & 0x7F) | 0x80), at: 0)
            v >>= 7
        }
        return bytes
    }

    private static func readVLQ(_ bytes: [UInt8], _ start: Int, _ end: Int) -> (Int, Int) {
        var value = 0
        var i = start
        while i < end {
            let b = bytes[i]
            i += 1
            value = (value << 7) | Int(b & 0x7F)
            if b & 0x80 == 0 { break }
        }
        return (value, i)
    }

    private static func be16(_ v: UInt16) -> [UInt8] {
        [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    private static func be32(_ v: UInt32) -> [UInt8] {
        [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    private static func readBE16(_ b: [UInt8], _ o: Int) -> UInt16 {
        (UInt16(b[o]) << 8) | UInt16(b[o + 1])
    }

    private static func readBE32(_ b: [UInt8], _ o: Int) -> UInt32 {
        (UInt32(b[o]) << 24) | (UInt32(b[o + 1]) << 16) | (UInt32(b[o + 2]) << 8) | UInt32(b[o + 3])
    }
}
