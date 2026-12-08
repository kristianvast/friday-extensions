import AppKit
import FridayDanceCore
import SceneKit
import simd

@MainActor
public final class DancerRig {
    public let rootNode: SCNNode
    public let style: DancerStyle

    private var hips: SCNNode?
    private var spine: SCNNode?
    private var chest: SCNNode?
    private var neck: SCNNode?
    private var head: SCNNode?
    private var leftUpperArm: SCNNode?
    private var leftLowerArm: SCNNode?
    private var rightUpperArm: SCNNode?
    private var rightLowerArm: SCNNode?
    private var leftUpperLeg: SCNNode?
    private var leftLowerLeg: SCNNode?
    private var rightUpperLeg: SCNNode?
    private var rightLowerLeg: SCNNode?
    private var crownNode: SCNNode?
    private var headphonesNode: SCNNode?

    private var neonMaterials: [SCNMaterial] = []
    private var gloveMaterials: [SCNMaterial] = []
    private var whiteMaterials: [SCNMaterial] = []
    private var restHipsPos: SIMD3<Float> = SIMD3(0, 0.95, 0)
    private var usesZUpBoneSpace: Bool = false
    private var flashAmount: Float = 0

    private static var prototypeRoot: SCNNode?

    public init(style: DancerStyle) {
        self.style = style
        self.rootNode = Self.instantiateModel()
        bindJoints()
        applyPalette()
        setCrownVisible(style.showCrown)
        headphonesNode?.isHidden = !style.showHeadphones
    }

    private static func instantiateModel() -> SCNNode {
        if let proto = prototypeRoot {
            return proto.clone()
        }
        let candidates: [URL?] = [
            Bundle.main.url(forResource: "JustDanceDancer", withExtension: "usdz"),
            URL(fileURLWithPath: "/Applications/Friday Dance.app/Contents/Resources/JustDanceDancer.usdz"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("assets/JustDanceDancer.usdz"),
            URL(fileURLWithPath: "/Users/kristianvastveit/projects/friday-extensions/apps/friday-dance/assets/JustDanceDancer.usdz"),
        ]
        for case let url? in candidates where FileManager.default.fileExists(atPath: url.path) {
            if let scene = try? SCNScene(url: url, options: [.checkConsistency: false]) {
                let container = SCNNode()
                container.name = "DancerContainer"
                for child in scene.rootNode.childNodes {
                    container.addChildNode(child)
                }
                prototypeRoot = container
                return container.clone()
            }
        }
        let fallback = buildProceduralFallback()
        prototypeRoot = fallback
        return fallback.clone()
    }

    private func bindJoints() {
        hips = rootNode.childNode(withName: "Hips", recursively: true)
        spine = rootNode.childNode(withName: "Spine", recursively: true)
        chest = rootNode.childNode(withName: "Chest", recursively: true)
        neck = rootNode.childNode(withName: "Neck", recursively: true)
        head = rootNode.childNode(withName: "Head", recursively: true)
        leftUpperArm = rootNode.childNode(withName: "LeftUpperArm", recursively: true)
        leftLowerArm = rootNode.childNode(withName: "LeftLowerArm", recursively: true)
        rightUpperArm = rootNode.childNode(withName: "RightUpperArm", recursively: true)
        rightLowerArm = rootNode.childNode(withName: "RightLowerArm", recursively: true)
        leftUpperLeg = rootNode.childNode(withName: "LeftUpperLeg", recursively: true)
        leftLowerLeg = rootNode.childNode(withName: "LeftLowerLeg", recursively: true)
        rightUpperLeg = rootNode.childNode(withName: "RightUpperLeg", recursively: true)
        rightLowerLeg = rootNode.childNode(withName: "RightLowerLeg", recursively: true)
        crownNode = rootNode.childNode(withName: "AccessoryCrown", recursively: true)
        headphonesNode = rootNode.childNode(withName: "AccessoryHeadphones", recursively: true)
        if let hips {
            restHipsPos = hips.simdPosition
            // Blender USDZ exports put -90 deg X on /Dancer, leaving child bones in Z-up space
            usesZUpBoneSpace = abs(restHipsPos.z) > abs(restHipsPos.y)
        }
    }

    private func applyPalette() {
        rootNode.enumerateChildNodes { node, _ in
            guard let geom = node.geometry else { return }
            let clonedGeom = geom.copy() as! SCNGeometry
            clonedGeom.materials = geom.materials.map { orig in
                let m = orig.copy() as! SCNMaterial
                let mName = (m.name ?? "").lowercased()
                let nName = (node.name ?? "").lowercased()
                if mName.contains("glove") || nName.contains("glove") || nName.contains("crownring") {
                    m.diffuse.contents = style.gloveNS
                    m.emission.contents = style.gloveNS
                    m.emission.intensity = 1.6
                    m.roughness.contents = 0.15
                    gloveMaterials.append(m)
                } else if mName.contains("neon") || nName.contains("neon") || nName.contains("ring") || nName.contains("band") || nName.contains("stripe") || nName.contains("lapel") || nName.contains("zipper") || nName.contains("sole") || nName.contains("glow") || nName.contains("headphonecup") {
                    m.diffuse.contents = style.neonNS
                    m.emission.contents = style.neonNS
                    m.emission.intensity = 1.35
                    m.roughness.contents = 0.18
                    neonMaterials.append(m)
                } else if mName.contains("visor") || nName.contains("visorwrap") {
                    m.diffuse.contents = NSColor(red: 0.03, green: 0.04, blue: 0.09, alpha: 1)
                    m.metalness.contents = 0.92
                    m.roughness.contents = 0.08
                } else if mName.contains("suit") || nName.contains("thigh") || nName.contains("pelvis") || nName.contains("torso") || nName.contains("shoe") || nName.contains("hair") || nName.contains("collar") {
                    m.diffuse.contents = style.suitNS
                    m.emission.contents = style.neonNS.withAlphaComponent(0.08)
                    m.roughness.contents = 0.30
                    m.metalness.contents = 0.25
                } else {
                    m.diffuse.contents = style.whiteNS
                    m.emission.contents = style.neonNS.withAlphaComponent(0.10)
                    m.emission.intensity = 0.14
                    m.roughness.contents = 0.24
                    whiteMaterials.append(m)
                }
                return m
            }
            node.geometry = clonedGeom
        }
    }

    public func setCrownVisible(_ visible: Bool) {
        crownNode?.isHidden = !visible
    }

    public func triggerBurst(strength: Float = 1.0) {
        flashAmount = max(flashAmount, strength)
    }

    private func toRigSpace(_ world: SIMD3<Float>) -> SIMD3<Float> {
        // World Y-up (+X right, +Y up, +Z toward camera) -> Blender Z-up (+X right, -Y toward camera, +Z up)
        usesZUpBoneSpace ? SIMD3<Float>(world.x, -world.z, world.y) : world
    }

    public func apply(pose: Pose3D, dt: Float, beatPulse: Float) {
        let lerpT = min(1.0, max(0.08, dt * 15.0))
        flashAmount = max(0, flashAmount - dt * 2.8)

        let neonIntensity = CGFloat(1.05 + beatPulse * 0.45 + flashAmount * 1.1)
        for m in neonMaterials { m.emission.intensity = neonIntensity }
        for m in gloveMaterials { m.emission.intensity = CGFloat(1.30 + beatPulse * 0.55 + flashAmount * 1.4) }
        for m in whiteMaterials { m.emission.intensity = CGFloat(0.12 + flashAmount * 0.35) }

        guard !pose.isEmpty else {
            applyIdleGroove(beatPulse: beatPulse, lerpT: lerpT)
            return
        }

        let upAxis: SIMD3<Float> = usesZUpBoneSpace ? SIMD3(0, 0, 1) : SIMD3(0, 1, 0)
        let downAxis: SIMD3<Float> = -upAxis
        let leftAxis = SIMD3<Float>(1, 0, 0)
        let rightAxis = SIMD3<Float>(-1, 0, 0)

        let ls = pose[.leftShoulder].map { toRigSpace($0.simd) }
        let rs = pose[.rightShoulder].map { toRigSpace($0.simd) }
        let lh = pose[.leftHip].map { toRigSpace($0.simd) }
        let rh = pose[.rightHip].map { toRigSpace($0.simd) }

        var hipsWorldRot = simd_quatf(angle: 0, axis: upAxis)
        if let lhWorld = pose[.leftHip]?.simd, let rhWorld = pose[.rightHip]?.simd {
            let hipMidWorld = (lhWorld + rhWorld) * 0.5
            let swayX = max(-0.22, min(0.22, hipMidWorld.x * 0.32))
            let bounceY = max(-0.10, min(0.10, hipMidWorld.y * 0.22)) + beatPulse * 0.025
            let offsetRig = toRigSpace(SIMD3<Float>(swayX, bounceY, 0))
            let targetPos = restHipsPos + offsetRig
            if let hips {
                hips.simdPosition = simd_mix(hips.simdPosition, targetPos, SIMD3<Float>(repeating: lerpT))
            }
            let rawHipDelta = lhWorld - rhWorld
            let hipHorizLen = hypot(rawHipDelta.x, rawHipDelta.z)
            if hipHorizLen > 0.08 && rawHipDelta.x > 0.02 {
                // World yaw around +Y: rotating +X toward +Z is negative around +Y
                let yaw = atan2(-rawHipDelta.z, rawHipDelta.x)
                let clampedYaw = max(-0.55, min(0.55, yaw))
                hipsWorldRot = simd_quatf(angle: clampedYaw, axis: upAxis)
            }
        }
        slerp(hips, to: hipsWorldRot, t: lerpT)

        var chestWorldRot = hipsWorldRot
        if let ls, let rs, let lh, let rh {
            let midS = (ls + rs) * 0.5
            let midH = (lh + rh) * 0.5
            let torsoDir = safeNormalize(midS - midH, fallback: upAxis)
            let lean = shortestArc(from: upAxis, to: torsoDir, maxAngle: 0.42)
            let rawShDelta = pose[.leftShoulder]!.simd - pose[.rightShoulder]!.simd
            var shYaw: Float = 0
            if hypot(rawShDelta.x, rawShDelta.z) > 0.08 && rawShDelta.x > 0.02 {
                shYaw = max(-0.60, min(0.60, atan2(-rawShDelta.z, rawShDelta.x)))
            }
            chestWorldRot = lean * simd_quatf(angle: shYaw, axis: upAxis)
            let chestLocal = hipsWorldRot.inverse * chestWorldRot
            slerp(spine, to: simd_slerp(simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), chestLocal, 0.45), t: lerpT)
            slerp(chest, to: simd_slerp(simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), chestLocal, 0.55), t: lerpT)
        }

        if let nose = pose[.nose].map({ toRigSpace($0.simd) }), let ls, let rs {
            let midS = (ls + rs) * 0.5
            let headDir = safeNormalize(nose - midS, fallback: upAxis)
            let headWorld = shortestArc(from: upAxis, to: headDir, maxAngle: 0.40) * chestWorldRot
            slerp(head, to: chestWorldRot.inverse * headWorld, t: lerpT)
        }

        if let ls, let le = pose[.leftElbow].map({ toRigSpace($0.simd) }) {
            let upperDir = safeNormalize(le - ls, fallback: leftAxis)
            let localDir = chestWorldRot.inverse.act(upperDir)
            let upperLocal = shortestArc(from: leftAxis, to: localDir)
            slerp(leftUpperArm, to: upperLocal, t: lerpT)
            let upperWorld = chestWorldRot * (leftUpperArm?.simdOrientation ?? upperLocal)

            if let lw = pose[.leftWrist].map({ toRigSpace($0.simd) }) {
                let lowerDir = safeNormalize(lw - le, fallback: upperDir)
                let lowerLocalDir = upperWorld.inverse.act(lowerDir)
                let lowerLocal = shortestArc(from: leftAxis, to: lowerLocalDir)
                slerp(leftLowerArm, to: lowerLocal, t: lerpT)
            }
        }

        if let rs, let re = pose[.rightElbow].map({ toRigSpace($0.simd) }) {
            let upperDir = safeNormalize(re - rs, fallback: rightAxis)
            let localDir = chestWorldRot.inverse.act(upperDir)
            let upperLocal = shortestArc(from: rightAxis, to: localDir)
            slerp(rightUpperArm, to: upperLocal, t: lerpT)
            let upperWorld = chestWorldRot * (rightUpperArm?.simdOrientation ?? upperLocal)

            if let rw = pose[.rightWrist].map({ toRigSpace($0.simd) }) {
                let lowerDir = safeNormalize(rw - re, fallback: upperDir)
                let lowerLocalDir = upperWorld.inverse.act(lowerDir)
                let lowerLocal = shortestArc(from: rightAxis, to: lowerLocalDir)
                slerp(rightLowerArm, to: lowerLocal, t: lerpT)
            }
        }

        if let lh, let lk = pose[.leftKnee].map({ toRigSpace($0.simd) }) {
            let thighDir = safeNormalize(lk - lh, fallback: downAxis)
            let localDir = hipsWorldRot.inverse.act(thighDir)
            let thighLocal = shortestArc(from: downAxis, to: localDir, maxAngle: 1.25)
            slerp(leftUpperLeg, to: thighLocal, t: lerpT)
            let thighWorld = hipsWorldRot * (leftUpperLeg?.simdOrientation ?? thighLocal)

            if let la = pose[.leftAnkle].map({ toRigSpace($0.simd) }) {
                let calfDir = safeNormalize(la - lk, fallback: thighDir)
                let calfLocalDir = thighWorld.inverse.act(calfDir)
                let calfLocal = shortestArc(from: downAxis, to: calfLocalDir, maxAngle: 1.45)
                slerp(leftLowerLeg, to: calfLocal, t: lerpT)
            }
        }

        if let rh, let rk = pose[.rightKnee].map({ toRigSpace($0.simd) }) {
            let thighDir = safeNormalize(rk - rh, fallback: downAxis)
            let localDir = hipsWorldRot.inverse.act(thighDir)
            let thighLocal = shortestArc(from: downAxis, to: localDir, maxAngle: 1.25)
            slerp(rightUpperLeg, to: thighLocal, t: lerpT)
            let thighWorld = hipsWorldRot * (rightUpperLeg?.simdOrientation ?? thighLocal)

            if let ra = pose[.rightAnkle].map({ toRigSpace($0.simd) }) {
                let calfDir = safeNormalize(ra - rk, fallback: thighDir)
                let calfLocalDir = thighWorld.inverse.act(calfDir)
                let calfLocal = shortestArc(from: downAxis, to: calfLocalDir, maxAngle: 1.45)
                slerp(rightLowerLeg, to: calfLocal, t: lerpT)
            }
        }
    }

    private func applyIdleGroove(beatPulse: Float, lerpT: Float) {
        let bounce = beatPulse * 0.035
        let forwardAxis: SIMD3<Float> = usesZUpBoneSpace ? SIMD3(0, -1, 0) : SIMD3(0, 0, 1)
        let upAxis: SIMD3<Float> = usesZUpBoneSpace ? SIMD3(0, 0, 1) : SIMD3(0, 1, 0)
        if let hips {
            hips.simdPosition = simd_mix(hips.simdPosition, restHipsPos + toRigSpace(SIMD3(0, bounce, 0)), SIMD3(repeating: lerpT))
        }
        let relaxedL = simd_quatf(angle: -1.15 + beatPulse * 0.12, axis: forwardAxis)
        let relaxedR = simd_quatf(angle: 1.15 - beatPulse * 0.12, axis: forwardAxis)
        slerp(leftUpperArm, to: relaxedL, t: lerpT)
        slerp(rightUpperArm, to: relaxedR, t: lerpT)
        slerp(leftLowerArm, to: simd_quatf(angle: 0.35, axis: upAxis), t: lerpT)
        slerp(rightLowerArm, to: simd_quatf(angle: -0.35, axis: upAxis), t: lerpT)
        slerp(leftUpperLeg, to: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), t: lerpT)
        slerp(rightUpperLeg, to: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), t: lerpT)
        slerp(leftLowerLeg, to: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), t: lerpT)
        slerp(rightLowerLeg, to: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), t: lerpT)
    }

    private func slerp(_ node: SCNNode?, to target: simd_quatf, t: Float) {
        guard let node else { return }
        let cur = node.simdOrientation
        let aligned = simd_dot(cur, target) < 0 ? -target : target
        node.simdOrientation = simd_slerp(cur, aligned, t)
    }

    private func safeNormalize(_ v: SIMD3<Float>, fallback: SIMD3<Float>) -> SIMD3<Float> {
        let len = simd_length(v)
        return len > 1e-4 ? v / len : fallback
    }

    private func shortestArc(from: SIMD3<Float>, to: SIMD3<Float>, maxAngle: Float? = nil) -> simd_quatf {
        let u = safeNormalize(from, fallback: SIMD3(0, 1, 0))
        let v = safeNormalize(to, fallback: u)
        let dotVal = max(-1.0, min(1.0, simd_dot(u, v)))
        var angle = acos(dotVal)
        if let maxAngle { angle = min(angle, maxAngle) }
        if angle < 1e-4 { return simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) }
        var axis = simd_cross(u, v)
        if simd_length(axis) < 1e-4 {
            axis = abs(u.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)
        } else {
            axis = simd_normalize(axis)
        }
        return simd_quatf(angle: angle, axis: axis)
    }

    private static func buildProceduralFallback() -> SCNNode {
        let root = SCNNode()
        let hips = SCNNode(); hips.name = "Hips"; hips.position = SCNVector3(0, 0.95, 0)
        let spine = SCNNode(); spine.name = "Spine"; spine.position = SCNVector3(0, 0.11, 0)
        let chest = SCNNode(); chest.name = "Chest"; chest.position = SCNVector3(0, 0.18, 0)
        let head = SCNNode(); head.name = "Head"; head.position = SCNVector3(0, 0.28, 0)
        let body = SCNCapsule(capRadius: 0.14, height: 0.45)
        chest.geometry = body
        head.geometry = SCNSphere(radius: 0.12)
        chest.addChildNode(head)
        spine.addChildNode(chest)
        hips.addChildNode(spine)
        root.addChildNode(hips)
        return root
    }
}
