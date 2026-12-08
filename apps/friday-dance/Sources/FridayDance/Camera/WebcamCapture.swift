import AVFoundation
import CoreGraphics
import CoreImage
import Foundation

public final class WebcamCapture: NSObject, @unchecked Sendable, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.friday.dance.camera", qos: .userInteractive)
    private var isRunning = false
    private var lastEmit: CFTimeInterval = 0
    private let minInterval: CFTimeInterval = 1.0 / 28.0

    public var captureSession: AVCaptureSession { session }
    public var onPixelBuffer: (@Sendable (CVPixelBuffer) -> Void)?

    public static func authorizationStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .video)
    }

    public static func requestAccess() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .authorized { return true }
        if status == .notDetermined {
            return await AVCaptureDevice.requestAccess(for: .video)
        }
        return false
    }

    public func start() -> Bool {
        guard !isRunning else { return true }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return false }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
                ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else {
            return false
        }

        session.beginConfiguration()
        if session.canSetSessionPreset(.vga640x480) {
            session.sessionPreset = .vga640x480
        } else if session.canSetSessionPreset(.medium) {
            session.sessionPreset = .medium
        }
        for old in session.inputs { session.removeInput(old) }
        for old in session.outputs { session.removeOutput(old) }
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            return false
        }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            return false
        }
        session.addOutput(output)
        session.commitConfiguration()

        isRunning = true
        queue.async { [weak self] in
            self?.session.startRunning()
        }
        return true
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        queue.async { [weak self] in
            self?.session.stopRunning()
        }
    }

    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let now = CACurrentMediaTime()
        if now - lastEmit < minInterval { return }
        lastEmit = now
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        onPixelBuffer?(pb)
    }
}

@MainActor
public final class DanceAudioPlayer {
    private var avPlayer: AVPlayer?
    private var synthEngine: AVAudioEngine?
    private var synthSource: AVAudioSourceNode?
    private var synthRunning = false
    private var synthStartTime: CFTimeInterval = 0
    private var synthPauseOffset: Double = 0
    private var isUsingSynth = false

    public var playerForVideo: AVPlayer? { avPlayer }

    public func start(url: URL?, bpm: Double) {
        stop()
        if let url, FileManager.default.fileExists(atPath: url.path) {
            let item = AVPlayerItem(url: url)
            let p = AVPlayer(playerItem: item)
            p.play()
            avPlayer = p
            isUsingSynth = false
        } else {
            startSynthGroove(bpm: bpm)
            isUsingSynth = true
        }
    }

    public func pause() {
        if isUsingSynth {
            synthPauseOffset = currentTime()
            synthEngine?.pause()
            synthRunning = false
        } else {
            avPlayer?.pause()
        }
    }

    public func resume() {
        if isUsingSynth {
            synthStartTime = CACurrentMediaTime() - synthPauseOffset
            try? synthEngine?.start()
            synthRunning = true
        } else {
            avPlayer?.play()
        }
    }

    public func stop() {
        avPlayer?.pause()
        avPlayer = nil
        synthEngine?.stop()
        synthEngine = nil
        synthSource = nil
        synthRunning = false
        synthPauseOffset = 0
    }

    public func currentTime() -> Double {
        if isUsingSynth {
            return synthRunning ? max(0, CACurrentMediaTime() - synthStartTime) : synthPauseOffset
        }
        guard let t = avPlayer?.currentTime().seconds, t.isFinite else { return 0 }
        return max(0, t)
    }

    private func startSynthGroove(bpm: Double) {
        let engine = AVAudioEngine()
        let format = engine.outputNode.inputFormat(forBus: 0)
        let sampleRate = format.sampleRate > 0 ? format.sampleRate : 44100.0
        var sampleIndex: Double = 0
        let beatDur = 60.0 / max(80.0, bpm)
        let bassNotes: [Double] = [65.41, 65.41, 77.78, 87.31, 98.00, 87.31, 77.78, 73.42]

        let source = AVAudioSourceNode { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            for frame in 0..<Int(frameCount) {
                let t = sampleIndex / sampleRate
                sampleIndex += 1
                let beatPos = t.truncatingRemainder(dividingBy: beatDur) / beatDur
                let step = Int(t / (beatDur * 0.5)) % bassNotes.count
                let kickEnv = exp(-beatPos * 14.0)
                let kickFreq = 52.0 + 110.0 * exp(-beatPos * 26.0)
                let kick = sin(2.0 * .pi * kickFreq * beatPos * beatDur) * kickEnv * 0.35

                let bassFreq = bassNotes[step]
                let bassEnv = exp(-((t.truncatingRemainder(dividingBy: beatDur * 0.5)) / (beatDur * 0.5)) * 5.0)
                let bass = (sin(2.0 * .pi * bassFreq * t) + 0.3 * sin(4.0 * .pi * bassFreq * t)) * bassEnv * 0.16

                let chordFreq = bassFreq * 4.0
                let stab = sin(2.0 * .pi * chordFreq * t) * exp(-beatPos * 7.0) * 0.06
                let sample = Float(max(-0.8, min(0.8, kick + bass + stab)))

                for buf in abl {
                    let ptr = buf.mData?.assumingMemoryBound(to: Float.self)
                    ptr?[frame] = sample
                }
            }
            return noErr
        }

        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 0.55
        synthEngine = engine
        synthSource = source
        synthStartTime = CACurrentMediaTime()
        synthRunning = (try? engine.start()) != nil
    }
}
