import CoreGraphics
import CoreImage
import CoreML
import CoreVideo
import Foundation

public final class YoloPoseDetector: @unchecked Sendable {
    public let inputSize: Int = 640
    public let confidenceThreshold: Float
    public let iouThreshold: Float
    private let model: MLModel
    private let inputName: String
    private let outputName: String
    private let lock = NSLock()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var pixelBufferPool: CVPixelBuffer?

    public init(
        modelURL: URL,
        confidenceThreshold: Float = 0.35,
        iouThreshold: Float = 0.55
    ) throws {
        self.confidenceThreshold = confidenceThreshold
        self.iouThreshold = iouThreshold

        let compiledURL: URL
        if modelURL.pathExtension == "mlmodelc" {
            compiledURL = modelURL
        } else {
            compiledURL = try MLModel.compileModel(at: modelURL)
        }

        let config = MLModelConfiguration()
        config.computeUnits = .all
        self.model = try MLModel(contentsOf: compiledURL, configuration: config)
        self.inputName = model.modelDescription.inputDescriptionsByName.keys.first ?? "image"
        self.outputName = model.modelDescription.outputDescriptionsByName.keys.first ?? "var_1346"
    }

    public static func locateDefaultModel() -> URL? {
        let candidates: [URL?] = [
            Bundle.main.url(forResource: "yolo11n-pose", withExtension: "mlmodelc"),
            Bundle.main.url(forResource: "yolo11n-pose", withExtension: "mlpackage"),
            URL(fileURLWithPath: "/Applications/Friday Dance.app/Contents/Resources/yolo11n-pose.mlmodelc"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("assets/yolo11n-pose.mlmodelc"),
            URL(fileURLWithPath: "/Users/kristianvastveit/projects/friday-extensions/apps/friday-dance/assets/yolo11n-pose.mlmodelc"),
        ]
        for case let url? in candidates where FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        return nil
    }

    public func detect(cgImage: CGImage, maxPeople: Int = 4) throws -> [DetectedPerson] {
        let origW = Double(cgImage.width)
        let origH = Double(cgImage.height)
        guard origW > 1, origH > 1 else { return [] }

        lock.lock()
        defer { lock.unlock() }

        let (buffer, scale, padX, padY) = try letterbox(cgImage: cgImage)
        return try runInference(
            pixelBuffer: buffer,
            origW: origW,
            origH: origH,
            scale: scale,
            padX: padX,
            padY: padY,
            maxPeople: maxPeople
        )
    }

    public func detect(pixelBuffer: CVPixelBuffer, maxPeople: Int = 4) throws -> [DetectedPerson] {
        let origW = Double(CVPixelBufferGetWidth(pixelBuffer))
        let origH = Double(CVPixelBufferGetHeight(pixelBuffer))
        guard origW > 1, origH > 1 else { return [] }

        lock.lock()
        defer { lock.unlock() }

        let (buffer, scale, padX, padY) = try letterbox(pixelBuffer: pixelBuffer, origW: origW, origH: origH)
        return try runInference(
            pixelBuffer: buffer,
            origW: origW,
            origH: origH,
            scale: scale,
            padX: padX,
            padY: padY,
            maxPeople: maxPeople
        )
    }

    private func letterbox(pixelBuffer: CVPixelBuffer, origW: Double, origH: Double) throws -> (CVPixelBuffer, Double, Double, Double) {
        let dst = try ensureLetterboxBuffer()
        let target = Double(inputSize)
        let scale = min(target / origW, target / origH)
        let drawW = origW * scale
        let drawH = origH * scale
        let padX = (target - drawW) * 0.5
        let padY = (target - drawH) * 0.5

        let srcCI = CIImage(cvPixelBuffer: pixelBuffer)
        let scaled = srcCI
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: padX, y: padY))
        let black = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: target, height: target))
        let composed = scaled.composited(over: black)
        ciContext.render(composed, to: dst, bounds: CGRect(x: 0, y: 0, width: target, height: target), colorSpace: CGColorSpaceCreateDeviceRGB())
        return (dst, scale, padX, padY)
    }

    private func ensureLetterboxBuffer() throws -> CVPixelBuffer {
        if let existing = pixelBufferPool { return existing }
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            inputSize,
            inputSize,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pb
        )
        guard status == kCVReturnSuccess, let created = pb else {
            throw NSError(domain: "YoloPoseDetector", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Could not allocate 640x640 pixel buffer"])
        }
        pixelBufferPool = created
        return created
    }

    private func letterbox(cgImage: CGImage) throws -> (CVPixelBuffer, Double, Double, Double) {
        let pb = try ensureLetterboxBuffer()
        let origW = Double(cgImage.width)
        let origH = Double(cgImage.height)
        let target = Double(inputSize)
        let scale = min(target / origW, target / origH)
        let drawW = origW * scale
        let drawH = origH * scale
        let padX = (target - drawW) * 0.5
        let padY = (target - drawH) * 0.5

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }

        guard let base = CVPixelBufferGetBaseAddress(pb) else {
            throw NSError(domain: "YoloPoseDetector", code: -1, userInfo: [NSLocalizedDescriptionKey: "Missing pixel buffer address"])
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: base,
            width: inputSize,
            height: inputSize,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw NSError(domain: "YoloPoseDetector", code: -2, userInfo: [NSLocalizedDescriptionKey: "Could not create CGContext"])
        }

        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: target, height: target))
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: padX, y: padY, width: drawW, height: drawH))
        return (pb, scale, padX, padY)
    }

    private func runInference(
        pixelBuffer: CVPixelBuffer,
        origW: Double,
        origH: Double,
        scale: Double,
        padX: Double,
        padY: Double,
        maxPeople: Int
    ) throws -> [DetectedPerson] {
        let provider = try MLDictionaryFeatureProvider(dictionary: [
            inputName: MLFeatureValue(pixelBuffer: pixelBuffer),
        ])
        let output = try model.prediction(from: provider)
        guard let array = output.featureValue(for: outputName)?.multiArrayValue else {
            return []
        }

        let shape = array.shape.map(\.intValue)
        guard shape.count == 3, shape[1] >= 56 else { return [] }
        let numBoxes = shape[2]
        let s1 = array.strides[1].intValue
        let s2 = array.strides[2].intValue

        let readVal: (Int, Int) -> Float
        switch array.dataType {
        case .float32:
            let ptr = array.dataPointer.bindMemory(to: Float32.self, capacity: array.count)
            readVal = { c, i in ptr[c * s1 + i * s2] }
        case .float16:
            let ptr = array.dataPointer.bindMemory(to: Float16.self, capacity: array.count)
            readVal = { c, i in Float(ptr[c * s1 + i * s2]) }
        default:
            readVal = { c, i in array[[0, NSNumber(value: c), NSNumber(value: i)]].floatValue }
        }

        let invW = 1.0 / (scale * origW)
        let invH = 1.0 / (scale * origH)
        var rawCandidates: [DetectedPerson] = []
        rawCandidates.reserveCapacity(16)

        for i in 0..<numBoxes {
            let conf = readVal(4, i)
            if conf < confidenceThreshold { continue }

            let cx = Double(readVal(0, i))
            let cy = Double(readVal(1, i))
            let w = Double(readVal(2, i))
            let h = Double(readVal(3, i))

            let x0 = max(0, min(1, (cx - w * 0.5 - padX) * invW))
            let y0 = max(0, min(1, (cy - h * 0.5 - padY) * invH))
            let x1 = max(0, min(1, (cx + w * 0.5 - padX) * invW))
            let y1 = max(0, min(1, (cy + h * 0.5 - padY) * invH))
            let bw = x1 - x0
            let bh = y1 - y0
            if bw < 0.03 || bh < 0.06 { continue }

            var joints: [JointName: Joint2D] = [:]
            joints.reserveCapacity(17)
            for (k, name) in JointName.cocoOrder.enumerated() {
                let kx = (Double(readVal(5 + k * 3, i)) - padX) * invW
                let ky = (Double(readVal(5 + k * 3 + 1, i)) - padY) * invH
                let kc = Double(readVal(5 + k * 3 + 2, i))
                joints[name] = Joint2D(
                    x: max(0, min(1, kx)),
                    y: max(0, min(1, ky)),
                    z: 0,
                    visibility: max(0, min(1, kc))
                )
            }

            rawCandidates.append(
                DetectedPerson(
                    bbox: BoundingBox(x: x0, y: y0, width: bw, height: bh),
                    confidence: conf,
                    pose2D: Pose2D(joints: joints)
                )
            )
        }

        rawCandidates.sort { $0.confidence > $1.confidence }
        var kept: [DetectedPerson] = []
        for cand in rawCandidates {
            var suppressed = false
            for existing in kept {
                if cand.bbox.iou(with: existing.bbox) > Double(iouThreshold) {
                    suppressed = true
                    break
                }
            }
            if !suppressed {
                kept.append(cand)
                if kept.count >= maxPeople { break }
            }
        }
        return kept
    }
}
