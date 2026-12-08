import AVFoundation
import CoreAudio
import Foundation
import os

struct OutputDeviceInfo {
    let id: AudioDeviceID
    let uid: String
    let name: String

    func toJSON() -> [String: Any] {
        ["uid": uid, "name": name]
    }
}

private struct PolyVoice {
    var active: Bool = false
    var bankSlot: Int = 0
    var clipIndex: Int = 0
    var position: Double = 0
    var rate: Double = 1.0
    var gainL: Float = 0
    var gainR: Float = 0
}

final class KeysAudioEngine {
    private static let maxVoices = 32
    private var lock = os_unfair_lock()
    private var voices = [PolyVoice](repeating: PolyVoice(), count: maxVoices)
    private var nextVoiceCursor = 0
    private var bankSlots: [SoundBankSnapshot] = []
    private var activeSlot = 0
    private var prng: UInt64 = 0xD1B54A32D192ED03

    private let controlLock = NSLock()
    private var engine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var configObserver: NSObjectProtocol?
    private var isStarted = false
    private var selectedOutputUID = ""

    init(initialBank: SoundBankSnapshot) {
        self.bankSlots = [initialBank, initialBank]
        self.activeSlot = 0
    }

    func updateBank(_ bank: SoundBankSnapshot) {
        os_unfair_lock_lock(&lock)
        let nextSlot = (activeSlot + 1) % 2
        bankSlots[nextSlot] = bank
        activeSlot = nextSlot
        os_unfair_lock_unlock(&lock)
    }

    func start(outputDeviceUID: String = "") {
        controlLock.lock()
        defer { controlLock.unlock() }
        selectedOutputUID = outputDeviceUID
        guard !isStarted else { return }
        startLocked()
    }

    func setOutputDevice(_ uid: String) {
        controlLock.lock()
        defer { controlLock.unlock() }
        guard uid != selectedOutputUID else { return }
        selectedOutputUID = uid
        guard isStarted else { return }
        stopLocked()
        startLocked()
    }

    func stop() {
        controlLock.lock()
        defer { controlLock.unlock() }
        stopLocked()
    }

    func triggerKey(keyCode: Int64, zone: KeyZone, isDown: Bool, pan: Float, volume: Float, pitchVariation: Float, spatial: Bool) {
        os_unfair_lock_lock(&lock)
        prng ^= prng << 13
        prng ^= prng >> 7
        prng ^= prng << 17
        let seed = prng
        let bank = bankSlots[activeSlot]
        let clipIdx = bank.clipIndex(zone: zone, isDown: isDown, keyCode: keyCode, seed: seed)
        spawnLocked(
            slot: activeSlot,
            clipIndex: clipIdx,
            pan: spatial ? pan : 0,
            volume: volume,
            pitchVariation: pitchVariation,
            seed: seed
        )
        os_unfair_lock_unlock(&lock)
    }

    func triggerMouse(isDown: Bool, volume: Float, pitchVariation: Float) {
        os_unfair_lock_lock(&lock)
        prng ^= prng << 13
        prng ^= prng >> 7
        prng ^= prng << 17
        let seed = prng
        let bank = bankSlots[activeSlot]
        let clipIdx = isDown ? bank.mouseDownIndex : bank.mouseUpIndex
        spawnLocked(
            slot: activeSlot,
            clipIndex: clipIdx,
            pan: 0.12,
            volume: volume * 0.9,
            pitchVariation: pitchVariation * 0.6,
            seed: seed
        )
        os_unfair_lock_unlock(&lock)
    }

    func triggerScroll(volume: Float, pitchVariation: Float) {
        os_unfair_lock_lock(&lock)
        prng ^= prng << 13
        prng ^= prng >> 7
        prng ^= prng << 17
        let seed = prng
        let bank = bankSlots[activeSlot]
        spawnLocked(
            slot: activeSlot,
            clipIndex: bank.scrollTickIndex,
            pan: 0.08,
            volume: volume * 0.72,
            pitchVariation: pitchVariation * 0.45,
            seed: seed
        )
        os_unfair_lock_unlock(&lock)
    }

    private func spawnLocked(slot: Int, clipIndex: Int, pan: Float, volume: Float, pitchVariation: Float, seed: UInt64) {
        let clampedVol = max(0, min(1.2, volume))
        guard clampedVol > 0.001 else { return }

        let pitchUnit = (Float((seed >> 16) & 0xFFFF) / 32767.5) - 1.0
        let gainUnit = (Float((seed >> 32) & 0xFFFF) / 32767.5) - 1.0
        let maxShift = max(0, min(0.08, pitchVariation * 0.045))
        let rate = Double(1.0 + pitchUnit * maxShift)
        let humanizedVol = clampedVol * (1.0 + gainUnit * 0.05)

        let clampedPan = max(-0.85, min(0.85, pan))
        let angle = (clampedPan + 1.0) * Float.pi * 0.25
        let gainL = cos(angle) * humanizedVol
        let gainR = sin(angle) * humanizedVol

        var chosen = nextVoiceCursor
        for i in 0..<Self.maxVoices {
            let idx = (nextVoiceCursor + i) % Self.maxVoices
            if !voices[idx].active {
                chosen = idx
                break
            }
        }
        nextVoiceCursor = (chosen + 1) % Self.maxVoices
        voices[chosen] = PolyVoice(
            active: true,
            bankSlot: slot,
            clipIndex: clipIndex,
            position: 0,
            rate: rate,
            gainL: gainL,
            gainR: gainR
        )
    }

    private func startLocked() {
        let eng = AVAudioEngine()
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: SoundBankBuilder.sampleRate,
            channels: 2,
            interleaved: false
        ) else { return }

        if !selectedOutputUID.isEmpty,
           let device = Self.listOutputDevices().first(where: { $0.uid == selectedOutputUID || $0.name.lowercased() == selectedOutputUID.lowercased() }),
           let unit = eng.outputNode.audioUnit {
            var devID = device.id
            AudioUnitSetProperty(
                unit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &devID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
        }

        let node = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let frames = Int(frameCount)
            guard abl.count >= 2,
                  let outL = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let outR = abl[1].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            for i in 0..<frames {
                outL[i] = 0
                outR[i] = 0
            }
            guard let self else { return noErr }
            if !os_unfair_lock_trylock(&self.lock) { return noErr }
            defer { os_unfair_lock_unlock(&self.lock) }

            for v in 0..<Self.maxVoices {
                guard self.voices[v].active else { continue }
                let slot = self.voices[v].bankSlot
                guard slot < self.bankSlots.count else { self.voices[v].active = false; continue }
                let bank = self.bankSlots[slot]
                let cIdx = self.voices[v].clipIndex
                guard cIdx < bank.clips.count else { self.voices[v].active = false; continue }
                let samples = bank.clips[cIdx].samples
                let len = samples.count
                guard len > 1 else { self.voices[v].active = false; continue }

                var pos = self.voices[v].position
                let rate = self.voices[v].rate
                let gL = self.voices[v].gainL
                let gR = self.voices[v].gainR

                for i in 0..<frames {
                    let idx0 = Int(pos)
                    if idx0 >= len - 1 {
                        self.voices[v].active = false
                        break
                    }
                    let frac = Float(pos - Double(idx0))
                    let s = samples[idx0] + (samples[idx0 + 1] - samples[idx0]) * frac
                    outL[i] += s * gL
                    outR[i] += s * gR
                    pos += rate
                }
                self.voices[v].position = pos
            }

            for i in 0..<frames {
                outL[i] = tanh(outL[i])
                outR[i] = tanh(outR[i])
            }
            return noErr
        }

        eng.attach(node)
        eng.connect(node, to: eng.mainMixerNode, format: format)
        eng.prepare()
        do {
            try eng.start()
            self.engine = eng
            self.sourceNode = node
            self.isStarted = true
            self.configObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: eng,
                queue: nil
            ) { [weak self] _ in
                self?.restartAfterRouteChange()
            }
        } catch {
            self.engine = nil
            self.sourceNode = nil
            self.isStarted = false
        }
    }

    private func restartAfterRouteChange() {
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            self.controlLock.lock()
            defer { self.controlLock.unlock() }
            guard self.isStarted else { return }
            self.stopLocked()
            self.startLocked()
        }
    }

    private func stopLocked() {
        if let observer = configObserver {
            NotificationCenter.default.removeObserver(observer)
            configObserver = nil
        }
        engine?.stop()
        engine = nil
        sourceNode = nil
        isStarted = false
        os_unfair_lock_lock(&lock)
        for i in 0..<Self.maxVoices { voices[i].active = false }
        os_unfair_lock_unlock(&lock)
    }

    static func listOutputDevices() -> [OutputDeviceInfo] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else {
            return []
        }
        var results: [OutputDeviceInfo] = []
        for id in ids {
            var outAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &outAddr, 0, nil, &streamSize) == noErr, streamSize > 0 else {
                continue
            }
            let uid = readCFString(device: id, selector: kAudioDevicePropertyDeviceUID) ?? ""
            let name = readCFString(device: id, selector: kAudioObjectPropertyName) ?? ""
            if !uid.isEmpty && !name.isEmpty {
                results.append(OutputDeviceInfo(id: id, uid: uid, name: name))
            }
        }
        return results
    }

    private static func readCFString(device: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        guard status == noErr, let str = value?.takeRetainedValue() else { return nil }
        return str as String
    }
}
