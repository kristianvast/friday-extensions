import CoreGraphics
import Foundation
import simd

public enum JointName: String, CaseIterable, Codable, Hashable, Sendable {
    case nose
    case leftEye = "left_eye"
    case rightEye = "right_eye"
    case leftEar = "left_ear"
    case rightEar = "right_ear"
    case leftShoulder = "left_shoulder"
    case rightShoulder = "right_shoulder"
    case leftElbow = "left_elbow"
    case rightElbow = "right_elbow"
    case leftWrist = "left_wrist"
    case rightWrist = "right_wrist"
    case leftHip = "left_hip"
    case rightHip = "right_hip"
    case leftKnee = "left_knee"
    case rightKnee = "right_knee"
    case leftAnkle = "left_ankle"
    case rightAnkle = "right_ankle"

    public static let cocoOrder: [JointName] = [
        .nose, .leftEye, .rightEye, .leftEar, .rightEar,
        .leftShoulder, .rightShoulder, .leftElbow, .rightElbow,
        .leftWrist, .rightWrist, .leftHip, .rightHip,
        .leftKnee, .rightKnee, .leftAnkle, .rightAnkle,
    ]
}

public struct Joint2D: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double
    public var visibility: Double

    public init(x: Double, y: Double, z: Double = 0, visibility: Double = 1) {
        self.x = x
        self.y = y
        self.z = z
        self.visibility = visibility
    }
}

public struct Joint3D: Codable, Equatable, Sendable {
    public var x: Float
    public var y: Float
    public var z: Float
    public var confidence: Float

    public init(x: Float, y: Float, z: Float, confidence: Float = 1) {
        self.x = x
        self.y = y
        self.z = z
        self.confidence = confidence
    }

    public var simd: SIMD3<Float> { SIMD3<Float>(x, y, z) }
}

public struct Pose2D: Codable, Equatable, Sendable {
    public var joints: [JointName: Joint2D]

    public init(joints: [JointName: Joint2D] = [:]) {
        self.joints = joints
    }

    public var isEmpty: Bool { joints.isEmpty }

    public subscript(_ name: JointName) -> Joint2D? {
        get { joints[name] }
        set { joints[name] = newValue }
    }

    public func visible(_ name: JointName, threshold: Double = 0.4) -> Bool {
        guard let j = joints[name] else { return false }
        return j.visibility >= threshold
    }

    public func mirroredHorizontally() -> Pose2D {
        var out: [JointName: Joint2D] = [:]
        let swapMap: [JointName: JointName] = [
            .leftEye: .rightEye, .rightEye: .leftEye,
            .leftEar: .rightEar, .rightEar: .leftEar,
            .leftShoulder: .rightShoulder, .rightShoulder: .leftShoulder,
            .leftElbow: .rightElbow, .rightElbow: .leftElbow,
            .leftWrist: .rightWrist, .rightWrist: .leftWrist,
            .leftHip: .rightHip, .rightHip: .leftHip,
            .leftKnee: .rightKnee, .rightKnee: .leftKnee,
            .leftAnkle: .rightAnkle, .rightAnkle: .leftAnkle,
        ]
        for (k, v) in joints {
            let target = swapMap[k] ?? k
            out[target] = Joint2D(x: 1.0 - v.x, y: v.y, z: v.z, visibility: v.visibility)
        }
        return Pose2D(joints: out)
    }
}

public struct Pose3D: Codable, Equatable, Sendable {
    public var joints: [JointName: Joint3D]

    public init(joints: [JointName: Joint3D] = [:]) {
        self.joints = joints
    }

    public var isEmpty: Bool { joints.isEmpty }

    public subscript(_ name: JointName) -> Joint3D? {
        get { joints[name] }
        set { joints[name] = newValue }
    }

    public static func from2DFallback(_ raw: Pose2D, aspect: Double = 16.0 / 9.0) -> Pose3D {
        let lh = raw[.leftHip]
        let rh = raw[.rightHip]
        let ls = raw[.leftShoulder]
        let rs = raw[.rightShoulder]

        let cx: Double
        let cy: Double
        if let lh, let rh, lh.visibility > 0.15, rh.visibility > 0.15 {
            cx = (lh.x + rh.x) * 0.5
            cy = (lh.y + rh.y) * 0.5
        } else if let ls, let rs, ls.visibility > 0.15, rs.visibility > 0.15 {
            cx = (ls.x + rs.x) * 0.5
            cy = (ls.y + rs.y) * 0.5 + 0.18
        } else {
            return Pose3D()
        }

        var shoulderPx: Double = 0
        if let ls, let rs, ls.visibility > 0.15, rs.visibility > 0.15 {
            shoulderPx = hypot((rs.x - ls.x) * aspect, rs.y - ls.y)
        }
        var torsoPx: Double = 0
        if let ls, let rs, lh != nil, rh != nil {
            let msx = (ls.x + rs.x) * 0.5
            let msy = (ls.y + rs.y) * 0.5
            torsoPx = hypot((msx - cx) * aspect, msy - cy) * 0.72
        }
        let scalePx = max(shoulderPx, torsoPx)
        let metersPerUnit = scalePx > 0.02 ? (0.38 / scalePx) : 1.8

        var out: [JointName: Joint3D] = [:]
        for (name, j) in raw.joints where j.visibility >= 0.15 {
            let x = Float((j.x - cx) * aspect * metersPerUnit)
            let y = Float((cy - j.y) * metersPerUnit)
            var z: Float = 0
            if name == .nose {
                z = 0.06
            }
            out[name] = Joint3D(x: x, y: y, z: z, confidence: Float(j.visibility))
        }

        // Geometric depth lift: when a limb foreshortens in 2D relative to its typical length,
        // lift the distal joint naturally forward (+Z toward camera) for expressive 3D dance motion.
        func liftLimb(_ parent: JointName, _ child: JointName, expectedLen: Float, forwardSign: Float = 1.0, maxZ: Float = 0.28) {
            guard let p = out[parent], var c = out[child] else { return }
            let dx = c.x - p.x
            let dy = c.y - p.y
            let len2D = hypot(dx, dy)
            if len2D < expectedLen {
                let dz = sqrt(max(0, expectedLen * expectedLen - len2D * len2D))
                c.z = p.z + min(maxZ, dz * 0.65) * forwardSign
                out[child] = c
            } else {
                c.z = p.z + 0.02 * forwardSign
                out[child] = c
            }
        }
        liftLimb(.leftShoulder, .leftElbow, expectedLen: 0.28, maxZ: 0.22)
        liftLimb(.leftElbow, .leftWrist, expectedLen: 0.26, maxZ: 0.28)
        liftLimb(.rightShoulder, .rightElbow, expectedLen: 0.28, maxZ: 0.22)
        liftLimb(.rightElbow, .rightWrist, expectedLen: 0.26, maxZ: 0.28)
        liftLimb(.leftHip, .leftKnee, expectedLen: 0.42, maxZ: 0.24)
        liftLimb(.rightHip, .rightKnee, expectedLen: 0.42, maxZ: 0.24)
        return Pose3D(joints: out)
    }

    public static func interpolate(_ a: Pose3D, _ b: Pose3D, t: Float) -> Pose3D {
        let clamped = max(0, min(1, t))
        var out: [JointName: Joint3D] = [:]
        for name in JointName.cocoOrder {
            switch (a[name], b[name]) {
            case let (ja?, jb?):
                out[name] = Joint3D(
                    x: ja.x + (jb.x - ja.x) * clamped,
                    y: ja.y + (jb.y - ja.y) * clamped,
                    z: ja.z + (jb.z - ja.z) * clamped,
                    confidence: ja.confidence + (jb.confidence - ja.confidence) * clamped
                )
            case let (ja?, nil):
                out[name] = ja
            case let (nil, jb?):
                out[name] = jb
            case (nil, nil):
                break
            }
        }
        return Pose3D(joints: out)
    }
}

public struct BoundingBox: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var centerX: Double { x + width * 0.5 }
    public var centerY: Double { y + height * 0.5 }
    public var area: Double { max(0, width) * max(0, height) }

    public func iou(with other: BoundingBox) -> Double {
        let ix0 = max(x, other.x)
        let iy0 = max(y, other.y)
        let ix1 = min(x + width, other.x + other.width)
        let iy1 = min(y + height, other.y + other.height)
        let inter = max(0, ix1 - ix0) * max(0, iy1 - iy0)
        let union = area + other.area - inter
        return union > 1e-9 ? inter / union : 0
    }

    public func padded(by fraction: Double) -> BoundingBox {
        let dx = width * fraction
        let dy = height * fraction
        let nx = max(0, x - dx)
        let ny = max(0, y - dy)
        let nx1 = min(1, x + width + dx)
        let ny1 = min(1, y + height + dy)
        return BoundingBox(x: nx, y: ny, width: max(0.01, nx1 - nx), height: max(0.01, ny1 - ny))
    }

    public var visionROI: CGRect {
        let vx = max(0, min(1, x))
        let vy = max(0, min(1, 1.0 - (y + height)))
        let vw = max(0.01, min(1 - vx, width))
        let vh = max(0.01, min(1 - vy, height))
        return CGRect(x: vx, y: vy, width: vw, height: vh)
    }
}

public struct DetectedPerson: Sendable {
    public var bbox: BoundingBox
    public var confidence: Float
    public var pose2D: Pose2D
    public var pose3D: Pose3D?
    public var usedTrue3D: Bool

    public init(bbox: BoundingBox, confidence: Float, pose2D: Pose2D, pose3D: Pose3D? = nil, usedTrue3D: Bool = false) {
        self.bbox = bbox
        self.confidence = confidence
        self.pose2D = pose2D
        self.pose3D = pose3D
        self.usedTrue3D = usedTrue3D
    }
}

public struct TrackedPlayer: Identifiable, Sendable {
    public let id: Int
    public var name: String
    public var bbox: BoundingBox
    public var rawPose2D: Pose2D
    public var normalizedPose2D: Pose2D
    public var pose3D: Pose3D
    public var usedTrue3D: Bool
    public var isActive: Bool
    public var lastSeen: TimeInterval

    public init(
        id: Int,
        name: String,
        bbox: BoundingBox,
        rawPose2D: Pose2D,
        normalizedPose2D: Pose2D,
        pose3D: Pose3D,
        usedTrue3D: Bool,
        isActive: Bool = true,
        lastSeen: TimeInterval = 0
    ) {
        self.id = id
        self.name = name
        self.bbox = bbox
        self.rawPose2D = rawPose2D
        self.normalizedPose2D = normalizedPose2D
        self.pose3D = pose3D
        self.usedTrue3D = usedTrue3D
        self.isActive = isActive
        self.lastSeen = lastSeen
    }
}

public struct LyricLine: Codable, Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String

    public init(start: Double, end: Double, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

public struct PictogramCue: Codable, Equatable, Identifiable, Sendable {
    public var id: Double { time }
    public var time: Double
    public var pose: Pose2D
    public var isGoldMove: Bool
    public var label: String

    public init(time: Double, pose: Pose2D, isGoldMove: Bool = false, label: String = "") {
        self.time = time
        self.pose = pose
        self.isGoldMove = isGoldMove
        self.label = label
    }
}

public struct DanceFrame: Codable, Equatable, Sendable {
    public var time: Double
    public var normalized2D: Pose2D
    public var raw2D: Pose2D
    public var pose3D: Pose3D?

    public init(time: Double, normalized2D: Pose2D, raw2D: Pose2D, pose3D: Pose3D? = nil) {
        self.time = time
        self.normalized2D = normalized2D
        self.raw2D = raw2D
        self.pose3D = pose3D
    }
}

public struct DanceSong: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var artist: String
    public var bpm: Double
    public var duration: Double
    public var fps: Double
    public var referenceAspect: Double
    public var sourceURL: String?
    public var frames: [DanceFrame]
    public var goldMoveTimes: [Double]
    public var pictograms: [PictogramCue]
    public var lyrics: [LyricLine]

    public init(
        id: String,
        title: String,
        artist: String,
        bpm: Double = 122,
        duration: Double,
        fps: Double = 15,
        referenceAspect: Double = 16.0 / 9.0,
        sourceURL: String? = nil,
        frames: [DanceFrame],
        goldMoveTimes: [Double] = [],
        pictograms: [PictogramCue] = [],
        lyrics: [LyricLine] = []
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.bpm = bpm
        self.duration = duration
        self.fps = fps
        self.referenceAspect = referenceAspect
        self.sourceURL = sourceURL
        self.frames = frames
        self.goldMoveTimes = goldMoveTimes
        self.pictograms = pictograms
        self.lyrics = lyrics
    }
}
