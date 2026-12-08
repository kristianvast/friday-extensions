import Foundation

public struct PoseComparisonResult: Sendable, Equatable {
    public let error: Double?
    public let positionError: Double?
    public let angleError: Double?
    public let jointErrors: [JointName: Double]
    public let tracking: Bool
    public let alignAngleDeg: Double
}

public final class PoseComparator: @unchecked Sendable {
    public static let visFloor: Double = 0.10
    public static let minCoverage: Double = 1.0

    public static let defaultWeights: [JointName: Double] = [
        .nose: 0.05,
        .leftShoulder: 0.075,
        .rightShoulder: 0.075,
        .leftElbow: 0.075,
        .rightElbow: 0.075,
        .leftWrist: 0.125,
        .rightWrist: 0.125,
        .leftHip: 0.05,
        .rightHip: 0.05,
        .leftKnee: 0.075,
        .rightKnee: 0.075,
        .leftAnkle: 0.075,
        .rightAnkle: 0.075,
    ]

    public static let angleTriplets: [(mid: JointName, before: JointName, after: JointName)] = [
        (.leftShoulder, .leftHip, .leftElbow),
        (.leftElbow, .leftShoulder, .leftWrist),
        (.leftHip, .leftShoulder, .leftKnee),
        (.leftKnee, .leftHip, .leftAnkle),
        (.rightShoulder, .rightHip, .rightElbow),
        (.rightElbow, .rightShoulder, .rightWrist),
        (.rightHip, .rightShoulder, .rightKnee),
        (.rightKnee, .rightHip, .rightAnkle),
    ]

    public let weights: [JointName: Double]
    public let visibilityThreshold: Double
    public let angleWeight: Double
    public let positionWeight: Double
    public let smoothFactor: Double
    public let alignMaxDeg: Double
    private var smoothedError: Double?

    public init(
        weights: [JointName: Double] = PoseComparator.defaultWeights,
        visibilityThreshold: Double = 0.4,
        angleWeight: Double = 0.3,
        smoothFactor: Double = 0.5,
        alignMaxDeg: Double = 30.0
    ) {
        self.weights = weights
        self.visibilityThreshold = visibilityThreshold
        self.angleWeight = max(0, min(1, angleWeight))
        self.positionWeight = 1.0 - self.angleWeight
        self.smoothFactor = smoothFactor
        self.alignMaxDeg = max(0, alignMaxDeg)
    }

    public func reset() {
        smoothedError = nil
    }

    private func visFactor(_ visibility: Double) -> Double {
        if visibility >= visibilityThreshold { return 1.0 }
        if visibilityThreshold <= Self.visFloor || visibility < Self.visFloor { return 0.0 }
        return (visibility - Self.visFloor) / (visibilityThreshold - Self.visFloor)
    }

    private static func angle2D(_ a: Joint2D, _ b: Joint2D, _ c: Joint2D) -> Double {
        let v1x = a.x - b.x
        let v1y = a.y - b.y
        let v2x = c.x - b.x
        let v2y = c.y - b.y
        let n1 = hypot(v1x, v1y)
        let n2 = hypot(v2x, v2y)
        if n1 < 1e-9 || n2 < 1e-9 { return 0 }
        let cosVal = max(-1.0, min(1.0, (v1x * v2x + v1y * v2y) / (n1 * n2)))
        return acos(cosVal) * 180.0 / .pi
    }

    private static func bestRotation(
        playerXY: [(Double, Double)],
        refXY: [(Double, Double)],
        weights: [Double]
    ) -> Double {
        var sw = 0.0, pCx = 0.0, pCy = 0.0, rCx = 0.0, rCy = 0.0
        for i in weights.indices {
            let w = weights[i]
            sw += w
            pCx += w * playerXY[i].0
            pCy += w * playerXY[i].1
            rCx += w * refXY[i].0
            rCy += w * refXY[i].1
        }
        guard sw > 1e-12 else { return 0 }
        pCx /= sw; pCy /= sw; rCx /= sw; rCy /= sw
        var dot = 0.0, cross = 0.0
        for i in weights.indices {
            let w = weights[i]
            let dxp = playerXY[i].0 - pCx
            let dyp = playerXY[i].1 - pCy
            let dxr = refXY[i].0 - rCx
            let dyr = refXY[i].1 - rCy
            dot += w * (dxp * dxr + dyp * dyr)
            cross += w * (dxp * dyr - dyp * dxr)
        }
        if abs(dot) < 1e-12 && abs(cross) < 1e-12 { return 0 }
        return atan2(cross, dot)
    }

    private func positionError(_ player: Pose2D, _ reference: Pose2D) -> (Double?, [JointName: Double], Double) {
        var names: [JointName] = []
        var ws: [Double] = []
        var pXY: [(Double, Double)] = []
        var rXY: [(Double, Double)] = []
        var coverage = 0.0

        for (name, weight) in weights {
            guard let p = player[name], let r = reference[name] else { continue }
            let factor = min(visFactor(p.visibility), visFactor(r.visibility))
            guard factor > 0 else { continue }
            coverage += factor
            names.append(name)
            ws.append(weight * factor)
            pXY.append((p.x, p.y))
            rXY.append((r.x, r.y))
        }
        guard !names.isEmpty, coverage >= Self.minCoverage else { return (nil, [:], 0) }
        let totalW = ws.reduce(0, +)
        guard totalW > 1e-12 else { return (nil, [:], 0) }

        var pCx = 0.0, pCy = 0.0, rCx = 0.0, rCy = 0.0
        for i in ws.indices {
            pCx += ws[i] * pXY[i].0
            pCy += ws[i] * pXY[i].1
            rCx += ws[i] * rXY[i].0
            rCy += ws[i] * rXY[i].1
        }
        pCx /= totalW; pCy /= totalW; rCx /= totalW; rCy /= totalW

        var angle = names.count >= 2 ? Self.bestRotation(playerXY: pXY, refXY: rXY, weights: ws) : 0
        if abs(angle) > alignMaxDeg * .pi / 180.0 {
            angle = 0
        }
        let cosA = cos(angle)
        let sinA = sin(angle)

        var acc = 0.0
        var jointErrors: [JointName: Double] = [:]
        for i in names.indices {
            let dx = pXY[i].0 - pCx
            let dy = pXY[i].1 - pCy
            let qx = dx * cosA - dy * sinA
            let qy = dx * sinA + dy * cosA
            let err = hypot(qx - (rXY[i].0 - rCx), qy - (rXY[i].1 - rCy))
            acc += ws[i] * err
            jointErrors[names[i]] = err
        }
        return (acc / totalW, jointErrors, angle * 180.0 / .pi)
    }

    private func angleError(_ player: Pose2D, _ reference: Pose2D) -> Double? {
        var totalWeight = 0.0
        var acc = 0.0
        for t in Self.angleTriplets {
            guard let pMid = player[t.mid], let rMid = reference[t.mid],
                  let pBefore = player[t.before], let rBefore = reference[t.before],
                  let pAfter = player[t.after], let rAfter = reference[t.after] else { continue }
            let factor = min(
                visFactor(pMid.visibility), visFactor(rMid.visibility),
                visFactor(pBefore.visibility), visFactor(rBefore.visibility),
                visFactor(pAfter.visibility), visFactor(rAfter.visibility)
            )
            guard factor > 0 else { continue }
            let aP = Self.angle2D(pBefore, pMid, pAfter)
            let aR = Self.angle2D(rBefore, rMid, rAfter)
            let diff = abs(aP - aR) / 180.0
            let w = (weights[t.mid] ?? 0) * factor
            acc += w * diff
            totalWeight += w
        }
        return totalWeight > 1e-9 ? acc / totalWeight : nil
    }

    public func compare(player: Pose2D, reference: Pose2D) -> PoseComparisonResult {
        let (posErr, jointErrors, alignDeg) = positionError(player, reference)
        guard let posErr else {
            smoothedError = nil
            return PoseComparisonResult(error: nil, positionError: nil, angleError: nil, jointErrors: [:], tracking: false, alignAngleDeg: 0)
        }
        let angErr = angleError(player, reference)
        var err = angErr != nil ? (positionWeight * posErr + angleWeight * angErr!) : posErr
        if smoothFactor > 0, let prev = smoothedError {
            err = smoothFactor * err + (1 - smoothFactor) * prev
        }
        smoothedError = err
        return PoseComparisonResult(
            error: err,
            positionError: posErr,
            angleError: angErr,
            jointErrors: jointErrors,
            tracking: true,
            alignAngleDeg: alignDeg
        )
    }
}
