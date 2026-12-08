import Foundation

public struct BodyNormalizer: Sendable {
    public let visibilityThreshold: Double
    public let zScale: Bool

    public init(visibilityThreshold: Double = 0.4, zScale: Bool = true) {
        self.visibilityThreshold = visibilityThreshold
        self.zScale = zScale
    }

    private func centerAndScale(_ pose: Pose2D) -> (Double, Double, Double)? {
        let lh = pose[.leftHip]
        let rh = pose[.rightHip]
        let ls = pose[.leftShoulder]
        let rs = pose[.rightShoulder]

        let hasHips = pose.visible(.leftHip, threshold: visibilityThreshold)
            && pose.visible(.rightHip, threshold: visibilityThreshold)
        let hasShoulders = pose.visible(.leftShoulder, threshold: visibilityThreshold)
            && pose.visible(.rightShoulder, threshold: visibilityThreshold)
        guard hasHips || hasShoulders else { return nil }

        let cx: Double
        let cy: Double
        if hasHips, let lh, let rh {
            cx = (lh.x + rh.x) * 0.5
            cy = (lh.y + rh.y) * 0.5
        } else if let ls, let rs {
            cx = (ls.x + rs.x) * 0.5
            cy = (ls.y + rs.y) * 0.5
        } else {
            return nil
        }

        var shoulderWidth = 0.0
        if hasShoulders, let ls, let rs {
            shoulderWidth = hypot(rs.x - ls.x, rs.y - ls.y)
        }
        var torsoScale = 0.0
        if hasHips, hasShoulders, let ls, let rs {
            let msx = (ls.x + rs.x) * 0.5
            let msy = (ls.y + rs.y) * 0.5
            // Prevent side-profile turns from collapsing shoulder width to ~0 and blowing up y
            torsoScale = hypot(msx - cx, msy - cy) * 0.72
        }
        let scale = max(shoulderWidth, torsoScale)
        guard scale >= 1e-4 else { return nil }
        return (cx, cy, scale)
    }

    private func rotationAngle(_ pose: Pose2D) -> Double {
        let rawAngle: Double
        if let lh = pose[.leftHip], let rh = pose[.rightHip],
           lh.visibility >= visibilityThreshold, rh.visibility >= visibilityThreshold,
           abs(lh.x - rh.x) > 1e-4 {
            let dx = lh.x - rh.x
            let dy = lh.y - rh.y
            rawAngle = dx >= 0 ? atan2(dy, dx) : atan2(-dy, -dx)
        } else if let ls = pose[.leftShoulder], let rs = pose[.rightShoulder],
                  ls.visibility >= visibilityThreshold, rs.visibility >= visibilityThreshold,
                  abs(ls.x - rs.x) > 1e-4 {
            let dx = ls.x - rs.x
            let dy = ls.y - rs.y
            rawAngle = dx >= 0 ? atan2(dy, dx) : atan2(-dy, -dx)
        } else {
            return 0
        }
        let maxTilt = 35.0 * .pi / 180.0
        return max(-maxTilt, min(maxTilt, rawAngle))
    }

    public func normalize(_ pose: Pose2D) -> Pose2D {
        guard let (cx, cy, scale) = centerAndScale(pose) else { return Pose2D() }
        let theta = rotationAngle(pose)
        let cosT = cos(-theta)
        let sinT = sin(-theta)
        let inv = 1.0 / scale

        var out: [JointName: Joint2D] = [:]
        for (name, j) in pose.joints {
            let dx = (j.x - cx) * inv
            let dy = (j.y - cy) * inv
            let rx = dx * cosT - dy * sinT
            let ry = dx * sinT + dy * cosT
            let z = zScale ? (j.z * inv) : j.z
            out[name] = Joint2D(x: rx, y: -ry, z: z, visibility: j.visibility)
        }
        return Pose2D(joints: out)
    }

    public static func compareSpacePrescale(refAspect: Double?, liveAspect: Double?) -> Double {
        guard let ra = refAspect, let la = liveAspect, ra > 0, la > 0 else { return 1.0 }
        let k = la / ra
        guard k >= 0.2 && k <= 5.0 else { return 1.0 }
        return k
    }

    public static func toCompareSpace(_ raw: Pose2D, factor: Double) -> Pose2D {
        guard !raw.isEmpty, abs(factor - 1.0) > 1e-9 else { return raw }
        var out: [JointName: Joint2D] = [:]
        for (name, j) in raw.joints {
            out[name] = Joint2D(x: j.x * factor, y: j.y, z: j.z, visibility: j.visibility)
        }
        return Pose2D(joints: out)
    }
}

public final class PoseSmoother: @unchecked Sendable {
    public let alpha: Double
    private var previous: Pose2D?

    public init(alpha: Double = 0.55) {
        self.alpha = max(0.05, min(1.0, alpha))
    }

    public func reset() {
        previous = nil
    }

    public func update(_ current: Pose2D) -> Pose2D {
        guard !current.isEmpty else {
            previous = nil
            return current
        }
        guard let prev = previous else {
            previous = current
            return current
        }
        var out: [JointName: Joint2D] = [:]
        for (name, j) in current.joints {
            if let pj = prev[name] {
                out[name] = Joint2D(
                    x: alpha * j.x + (1 - alpha) * pj.x,
                    y: alpha * j.y + (1 - alpha) * pj.y,
                    z: alpha * j.z + (1 - alpha) * pj.z,
                    visibility: j.visibility
                )
            } else {
                out[name] = j
            }
        }
        let smoothed = Pose2D(joints: out)
        previous = smoothed
        return smoothed
    }
}
