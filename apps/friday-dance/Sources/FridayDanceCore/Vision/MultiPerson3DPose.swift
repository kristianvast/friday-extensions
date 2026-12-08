import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import Vision
import simd

public final class MultiPerson3DPosePipeline: @unchecked Sendable {
    public let yolo: YoloPoseDetector?
    private let normalizer = BodyNormalizer(visibilityThreshold: 0.30)
    private let visionLock = NSLock()
    private let vision3DRequest: VNDetectHumanBodyPose3DRequest = {
        let req = VNDetectHumanBodyPose3DRequest()
        req.regionOfInterest = CGRect(x: 0, y: 0, width: 1, height: 1)
        return req
    }()
    private let sequenceHandler = VNSequenceRequestHandler()
    private let vision2DRequest = VNDetectHumanBodyPoseRequest()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var fixedCropBuffer: CVPixelBuffer?
    private var lastVision3DTime: CFTimeInterval = 0
    private let cropWidth = 384
    private let cropHeight = 512

    public init(yolo: YoloPoseDetector?) {
        self.yolo = yolo
    }

    public func detect(
        pixelBuffer: CVPixelBuffer,
        maxPlayers: Int,
        mirror: Bool,
        enableVision3D: Bool = true,
        vision3DMinInterval: CFTimeInterval = 0.10
    ) -> [DetectedPerson] {
        let w = Double(CVPixelBufferGetWidth(pixelBuffer))
        let h = Double(CVPixelBufferGetHeight(pixelBuffer))
        let aspect = w / max(1.0, h)
        var people: [DetectedPerson] = []

        if let yolo, let detected = try? yolo.detect(pixelBuffer: pixelBuffer, maxPeople: maxPlayers) {
            people = detected
        } else {
            people = detectFallbackVision2D(pixelBuffer: pixelBuffer, maxPeople: maxPlayers)
        }

        if mirror {
            people = people.map { p in
                let mb = BoundingBox(x: max(0, 1.0 - (p.bbox.x + p.bbox.width)), y: p.bbox.y, width: p.bbox.width, height: p.bbox.height)
                return DetectedPerson(bbox: mb, confidence: p.confidence, pose2D: p.pose2D.mirroredHorizontally())
            }
        }

        let now = CFAbsoluteTimeGetCurrent()
        let allow3DThisFrame = enableVision3D && (vision3DMinInterval <= 0 || (now - lastVision3DTime) >= vision3DMinInterval)
        var ranVision3D = false

        for idx in people.indices {
            let p = people[idx]
            var pose3D: Pose3D? = nil
            var usedTrue3D = false

            if allow3DThisFrame && Self.hasFullBodyVisible(p.pose2D) {
                let rawBox = mirror
                    ? BoundingBox(x: max(0, 1.0 - (p.bbox.x + p.bbox.width)), y: p.bbox.y, width: p.bbox.width, height: p.bbox.height)
                    : p.bbox
                let targetBox = people.count == 1 ? BoundingBox(x: 0, y: 0, width: 1, height: 1) : rawBox.padded(by: 0.14)
                if let crop = makeFixedCropBuffer(from: CIImage(cvPixelBuffer: pixelBuffer), box: targetBox),
                   let v3d = runVision3D(pixelBuffer: crop, mirror: mirror) {
                    pose3D = v3d
                    usedTrue3D = true
                    ranVision3D = true
                }
            }

            if pose3D == nil {
                pose3D = Pose3D.from2DFallback(p.pose2D, aspect: aspect)
            }
            people[idx].pose3D = pose3D
            people[idx].usedTrue3D = usedTrue3D
        }

        if ranVision3D {
            lastVision3DTime = now
        }
        return people
    }

    public func detect(
        cgImage: CGImage,
        maxPlayers: Int,
        mirror: Bool,
        enableVision3D: Bool = true
    ) -> [DetectedPerson] {
        let aspect = Double(cgImage.width) / max(1.0, Double(cgImage.height))
        var people: [DetectedPerson] = []

        if let yolo, let detected = try? yolo.detect(cgImage: cgImage, maxPeople: maxPlayers) {
            people = detected
        } else {
            people = detectFallbackVision2D(cgImage: cgImage, maxPeople: maxPlayers)
        }

        if mirror {
            people = people.map { p in
                let mb = BoundingBox(x: max(0, 1.0 - (p.bbox.x + p.bbox.width)), y: p.bbox.y, width: p.bbox.width, height: p.bbox.height)
                return DetectedPerson(bbox: mb, confidence: p.confidence, pose2D: p.pose2D.mirroredHorizontally())
            }
        }

        for idx in people.indices {
            let p = people[idx]
            var pose3D: Pose3D? = nil
            var usedTrue3D = false

            if enableVision3D && Self.hasFullBodyVisible(p.pose2D) {
                let rawBox = mirror
                    ? BoundingBox(x: max(0, 1.0 - (p.bbox.x + p.bbox.width)), y: p.bbox.y, width: p.bbox.width, height: p.bbox.height)
                    : p.bbox
                let targetBuffer: CVPixelBuffer? = people.count == 1
                    ? makeFixedCropBuffer(from: CIImage(cgImage: cgImage), box: BoundingBox(x: 0, y: 0, width: 1, height: 1))
                    : makeFixedCropBuffer(from: CIImage(cgImage: cgImage), box: rawBox.padded(by: 0.14))
                if let crop = targetBuffer, let v3d = runVision3D(pixelBuffer: crop, mirror: mirror) {
                    pose3D = v3d
                    usedTrue3D = true
                }
            }

            if pose3D == nil {
                pose3D = Pose3D.from2DFallback(p.pose2D, aspect: aspect)
            }
            people[idx].pose3D = pose3D
            people[idx].usedTrue3D = usedTrue3D
        }

        return people
    }

    /// Vision 3D is all-or-nothing and drops to nil (after heavy ANE work) when legs are out of frame.
    private static func hasFullBodyVisible(_ pose: Pose2D) -> Bool {
        let hasUpper = (pose.visible(.leftShoulder, threshold: 0.25) || pose.visible(.rightShoulder, threshold: 0.25))
            && (pose.visible(.leftHip, threshold: 0.25) || pose.visible(.rightHip, threshold: 0.25))
        let hasKnee = pose.visible(.leftKnee, threshold: 0.25) || pose.visible(.rightKnee, threshold: 0.25)
        let hasAnkle = pose.visible(.leftAnkle, threshold: 0.25) || pose.visible(.rightAnkle, threshold: 0.25)
        return hasUpper && hasKnee && hasAnkle
    }

    private func ensureFixedCropBuffer() -> CVPixelBuffer? {
        if let existing = fixedCropBuffer { return existing }
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            cropWidth,
            cropHeight,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pb
        ) == kCVReturnSuccess else { return nil }
        fixedCropBuffer = pb
        return pb
    }

    private func makeFixedCropBuffer(from image: CIImage, box: BoundingBox) -> CVPixelBuffer? {
        visionLock.lock()
        defer { visionLock.unlock() }
        guard let dst = ensureFixedCropBuffer() else { return nil }
        let ext = image.extent
        // BoundingBox uses top-left origin; CIImage uses bottom-left origin.
        let cropX = ext.origin.x + CGFloat(box.x) * ext.width
        let cropW = max(16, CGFloat(box.width) * ext.width)
        let cropH = max(16, CGFloat(box.height) * ext.height)
        let cropY = ext.origin.y + (1.0 - CGFloat(box.y + box.height)) * ext.height
        let cropRect = CGRect(x: cropX, y: cropY, width: cropW, height: cropH).intersection(ext)
        guard cropRect.width >= 16, cropRect.height >= 16 else { return nil }

        let targetW = CGFloat(cropWidth)
        let targetH = CGFloat(cropHeight)
        let scale = min(targetW / cropRect.width, targetH / cropRect.height)
        let drawW = cropRect.width * scale
        let drawH = cropRect.height * scale
        let padX = (targetW - drawW) * 0.5
        let padY = (targetH - drawH) * 0.5

        let cropped = image
            .cropped(to: cropRect)
            .transformed(by: CGAffineTransform(translationX: -cropRect.origin.x, y: -cropRect.origin.y))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: padX, y: padY))
        let bg = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        ciContext.render(cropped.composited(over: bg), to: dst, bounds: CGRect(x: 0, y: 0, width: targetW, height: targetH), colorSpace: CGColorSpaceCreateDeviceRGB())
        return dst
    }

    private func runVision3D(pixelBuffer: CVPixelBuffer, mirror: Bool) -> Pose3D? {
        visionLock.lock()
        defer { visionLock.unlock() }
        do {
            try sequenceHandler.perform([vision3DRequest], on: pixelBuffer)
        } catch {
            return nil
        }
        guard let obs = vision3DRequest.results?.first else { return nil }

        let map: [(VNHumanBodyPose3DObservation.JointName, JointName)] = [
            (.centerHead, .nose),
            (.leftShoulder, .leftShoulder),
            (.rightShoulder, .rightShoulder),
            (.leftElbow, .leftElbow),
            (.rightElbow, .rightElbow),
            (.leftWrist, .leftWrist),
            (.rightWrist, .rightWrist),
            (.leftHip, .leftHip),
            (.rightHip, .rightHip),
            (.leftKnee, .leftKnee),
            (.rightKnee, .rightKnee),
            (.leftAnkle, .leftAnkle),
            (.rightAnkle, .rightAnkle),
        ]

        let swapMirror: [JointName: JointName] = [
            .leftShoulder: .rightShoulder, .rightShoulder: .leftShoulder,
            .leftElbow: .rightElbow, .rightElbow: .leftElbow,
            .leftWrist: .rightWrist, .rightWrist: .leftWrist,
            .leftHip: .rightHip, .rightHip: .leftHip,
            .leftKnee: .rightKnee, .rightKnee: .leftKnee,
            .leftAnkle: .rightAnkle, .rightAnkle: .leftAnkle,
        ]

        var joints: [JointName: Joint3D] = [:]
        for (vName, jName) in map {
            guard let pt = try? obs.recognizedPoint(vName) else { continue }
            let col = pt.position.columns.3
            let x = mirror ? -col.x : col.x
            let target = mirror ? (swapMirror[jName] ?? jName) : jName
            joints[target] = Joint3D(x: x, y: col.y, z: col.z, confidence: 1.0)
        }
        guard joints[.leftShoulder] != nil, joints[.rightShoulder] != nil else { return nil }
        return Pose3D(joints: joints)
    }

    private func detectFallbackVision2D(pixelBuffer: CVPixelBuffer, maxPeople: Int) -> [DetectedPerson] {
        visionLock.lock()
        defer { visionLock.unlock() }
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:])
        do {
            try handler.perform([vision2DRequest])
        } catch {
            return []
        }
        return extractVision2DObservations(vision2DRequest.results ?? [], maxPeople: maxPeople)
    }

    private func detectFallbackVision2D(cgImage: CGImage, maxPeople: Int) -> [DetectedPerson] {
        visionLock.lock()
        defer { visionLock.unlock() }
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([vision2DRequest])
        } catch {
            return []
        }
        return extractVision2DObservations(vision2DRequest.results ?? [], maxPeople: maxPeople)
    }

    private func extractVision2DObservations(_ observations: [VNHumanBodyPoseObservation], maxPeople: Int) -> [DetectedPerson] {
        let map: [(VNHumanBodyPoseObservation.JointName, JointName)] = [
            (.nose, .nose), (.leftEye, .leftEye), (.rightEye, .rightEye),
            (.leftEar, .leftEar), (.rightEar, .rightEar),
            (.leftShoulder, .leftShoulder), (.rightShoulder, .rightShoulder),
            (.leftElbow, .leftElbow), (.rightElbow, .rightElbow),
            (.leftWrist, .leftWrist), (.rightWrist, .rightWrist),
            (.leftHip, .leftHip), (.rightHip, .rightHip),
            (.leftKnee, .leftKnee), (.rightKnee, .rightKnee),
            (.leftAnkle, .leftAnkle), (.rightAnkle, .rightAnkle),
        ]

        var people: [DetectedPerson] = []
        for obs in observations.prefix(maxPeople) {
            var joints: [JointName: Joint2D] = [:]
            var minX = 1.0, minY = 1.0, maxX = 0.0, maxY = 0.0
            for (vName, jName) in map {
                guard let pt = try? obs.recognizedPoint(vName), pt.confidence > 0.1 else { continue }
                let x = Double(pt.location.x)
                let y = Double(1.0 - pt.location.y)
                joints[jName] = Joint2D(x: x, y: y, visibility: Double(pt.confidence))
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
            guard joints.count >= 5, maxX > minX, maxY > minY else { continue }
            let box = BoundingBox(x: minX, y: minY, width: maxX - minX, height: maxY - minY).padded(by: 0.15)
            people.append(DetectedPerson(bbox: box, confidence: 0.9, pose2D: Pose2D(joints: joints)))
        }
        return people
    }
}

public final class PlayerSlotTracker: @unchecked Sendable {
    public private(set) var maxPlayers: Int
    private var slots: [Int: TrackedPlayer] = [:]
    private var smoothers: [Int: PoseSmoother] = [:]
    private let normalizer = BodyNormalizer(visibilityThreshold: 0.30)

    public init(maxPlayers: Int = 4) {
        self.maxPlayers = max(1, min(4, maxPlayers))
    }

    public func configure(maxPlayers: Int) {
        self.maxPlayers = max(1, min(4, maxPlayers))
        slots = slots.filter { $0.key < self.maxPlayers }
    }

    public func reset() {
        slots.removeAll()
        smoothers.removeAll()
    }

    public func update(
        detections: [DetectedPerson],
        referenceAspect: Double,
        liveAspect: Double,
        timestamp: TimeInterval
    ) -> [TrackedPlayer] {
        let prescale = BodyNormalizer.compareSpacePrescale(refAspect: referenceAspect, liveAspect: liveAspect)
        let sortedDetections = detections.sorted { $0.bbox.centerX < $1.bbox.centerX }

        var matchedSlots = Set<Int>()
        var matchedDets = Set<Int>()

        var pairs: [(slot: Int, det: Int, cost: Double)] = []
        for (slotId, existing) in slots {
            for (dIdx, det) in sortedDetections.enumerated() {
                let dist = hypot(existing.bbox.centerX - det.bbox.centerX, existing.bbox.centerY - det.bbox.centerY)
                let iou = existing.bbox.iou(with: det.bbox)
                let cost = dist - iou * 0.35
                if dist < 0.38 || iou > 0.12 {
                    pairs.append((slotId, dIdx, cost))
                }
            }
        }
        pairs.sort { $0.cost < $1.cost }

        for pair in pairs {
            if matchedSlots.contains(pair.slot) || matchedDets.contains(pair.det) { continue }
            matchedSlots.insert(pair.slot)
            matchedDets.insert(pair.det)
            applyDetection(sortedDetections[pair.det], to: pair.slot, prescale: prescale, liveAspect: liveAspect, timestamp: timestamp)
        }

        for (dIdx, det) in sortedDetections.enumerated() where !matchedDets.contains(dIdx) {
            if let freeSlot = (0..<maxPlayers).first(where: { slots[$0] == nil }) {
                matchedSlots.insert(freeSlot)
                matchedDets.insert(dIdx)
                applyDetection(det, to: freeSlot, prescale: prescale, liveAspect: liveAspect, timestamp: timestamp)
            }
        }

        for slotId in slots.keys where !matchedSlots.contains(slotId) {
            if var existing = slots[slotId] {
                if timestamp - existing.lastSeen > 3.0 {
                    existing.isActive = false
                }
                slots[slotId] = existing
            }
        }

        return (0..<maxPlayers).compactMap { slots[$0] }
    }

    private func applyDetection(
        _ det: DetectedPerson,
        to slotId: Int,
        prescale: Double,
        liveAspect: Double,
        timestamp: TimeInterval
    ) {
        let smoother = smoothers[slotId] ?? {
            let s = PoseSmoother(alpha: 0.55)
            smoothers[slotId] = s
            return s
        }()
        let smoothedRaw = smoother.update(det.pose2D)
        let compareRaw = BodyNormalizer.toCompareSpace(smoothedRaw, factor: prescale)
        let norm = normalizer.normalize(compareRaw)
        let pose3D = det.pose3D ?? Pose3D.from2DFallback(smoothedRaw, aspect: liveAspect)

        slots[slotId] = TrackedPlayer(
            id: slotId,
            name: "Player \(slotId + 1)",
            bbox: det.bbox,
            rawPose2D: smoothedRaw,
            normalizedPose2D: norm,
            pose3D: pose3D,
            usedTrue3D: det.usedTrue3D,
            isActive: true,
            lastSeen: timestamp
        )
    }
}
