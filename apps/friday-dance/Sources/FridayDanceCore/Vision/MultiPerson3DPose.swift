import CoreGraphics
import Foundation
import Vision
import simd

public final class MultiPerson3DPosePipeline: @unchecked Sendable {
    public let yolo: YoloPoseDetector?
    private let normalizer = BodyNormalizer(visibilityThreshold: 0.30)

    public init(yolo: YoloPoseDetector?) {
        self.yolo = yolo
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

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        for idx in people.indices {
            let p = people[idx]
            var pose3D: Pose3D? = nil
            var usedTrue3D = false

            if enableVision3D {
                let rawBox: BoundingBox
                if mirror {
                    rawBox = BoundingBox(x: max(0, 1.0 - (p.bbox.x + p.bbox.width)), y: p.bbox.y, width: p.bbox.width, height: p.bbox.height)
                } else {
                    rawBox = p.bbox
                }
                if let v3d = runVision3D(handler: handler, roi: rawBox.padded(by: 0.12).visionROI, mirror: mirror) {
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

    private func runVision3D(handler: VNImageRequestHandler, roi: CGRect, mirror: Bool) -> Pose3D? {
        let req = VNDetectHumanBodyPose3DRequest()
        req.regionOfInterest = roi
        do {
            try handler.perform([req])
        } catch {
            return nil
        }
        guard let obs = req.results?.first else { return nil }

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

    private func detectFallbackVision2D(cgImage: CGImage, maxPeople: Int) -> [DetectedPerson] {
        let req = VNDetectHumanBodyPoseRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([req])
        } catch {
            return []
        }
        guard let observations = req.results else { return [] }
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
