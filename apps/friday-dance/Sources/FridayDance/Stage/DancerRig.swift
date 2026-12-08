import AppKit
import FridayDanceCore
import SceneKit
import simd

private struct OneEuroVec3 {
    private var prevX: SIMD3<Float>?
    private var prevDX: SIMD3<Float> = .zero
    private let minCutoff: Float
    private let beta: Float
    private let dCutoff: Float = 1.0

    init(minCutoff: Float = 1.6, beta: Float = 0.45) {
        self.minCutoff = minCutoff
        self.beta = beta
    }

    private func alpha(cutoff: Float, dt: Float) -> Float {
        let tau = 1.0 / (2.0 * Float.pi * max(0.01, cutoff))
        return 1.0 / (1.0 + tau / max(0.001, dt))
    }

    mutating func filter(_ x: SIMD3<Float>, dt: Float) -> SIMD3<Float> {
        guard let prev = prevX else {
            prevX = x
            return x
        }
        let dx = (x - prev) / max(0.004, dt)
        let aD = alpha(cutoff: dCutoff, dt: dt)
        let smoothDX = prevDX + (dx - prevDX) * aD
        prevDX = smoothDX

        let speed = simd_length(smoothDX)
        let cutoff = minCutoff + beta * speed
        let a = alpha(cutoff: cutoff, dt: dt)
        let filtered = prev + (x - prev) * a
        prevX = filtered
        return filtered
    }
}

private struct BoneBinding {
    let node: SCNNode
    let bindLocalRot: simd_quatf
    let bindWorldRot: simd_quatf
    let bindWorldDir: SIMD3<Float>
}

@MainActor
public final class DancerRig {
    public let rootNode: SCNNode
    public let style: DancerStyle

    private let modelContainer: SCNNode
    private var hips: BoneBinding?
    private var spine: BoneBinding?
    private var chest: BoneBinding?
    private var head: BoneBinding?
    private var leftUpperArm: BoneBinding?
    private var leftLowerArm: BoneBinding?
    private var rightUpperArm: BoneBinding?
    private var rightLowerArm: BoneBinding?
    private var leftUpperLeg: BoneBinding?
    private var leftLowerLeg: BoneBinding?
    private var rightUpperLeg: BoneBinding?
    private var rightLowerLeg: BoneBinding?
    private var leftFootNode: SCNNode?
    private var rightFootNode: SCNNode?
    private var crownNode: SCNNode?

    private var rimMaterials: [SCNMaterial] = []
    private var gloveMaterials: [SCNMaterial] = []
    private var restHipsLocalPos: SIMD3<Float> = .zero
    private var restRootOffset: SIMD3<Float> = .zero
    private var bindFootY: Float = 0.08
    private var flashAmount: Float = 0
    private var filters: [JointName: OneEuroVec3] = [:]

    public init(style: DancerStyle) {
        self.style = style
        self.rootNode = SCNNode()
        self.rootNode.name = "Dancer_\(style.id)"
        self.modelContainer = Self.loadAvatarContainer(named: style.avatarName)
        self.rootNode.addChildNode(modelContainer)

        normalizeAvatarScaleAndGround()
        bindSkinnedBones()
        applyJustDanceRimAndAccessories()
        setCrownVisible(style.showCrown)
    }

    private static func loadAvatarContainer(named avatarName: String) -> SCNNode {
        let candidates: [URL?] = [
            Bundle.main.url(forResource: avatarName, withExtension: "usdz", subdirectory: "avatars"),
            Bundle.main.url(forResource: avatarName, withExtension: "usdz"),
            URL(fileURLWithPath: "/Applications/Friday Dance.app/Contents/Resources/avatars/\(avatarName).usdz"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("assets/avatars/\(avatarName).usdz"),
            URL(fileURLWithPath: "/Users/kristianvastveit/projects/friday-extensions/apps/friday-dance/assets/avatars/\(avatarName).usdz"),
        ]
        for case let url? in candidates where FileManager.default.fileExists(atPath: url.path) {
            if let scene = try? SCNScene(url: url, options: [.checkConsistency: false]) {
                let container = SCNNode()
                container.name = "AvatarContainer_\(avatarName)"
                for child in scene.rootNode.childNodes {
                    container.addChildNode(child)
                }
                return container
            }
        }
        return buildProceduralFallback()
    }

    private func findBone(_ suffix: String) -> SCNNode? {
        var exact: SCNNode?
        var suffixMatch: SCNNode?
        modelContainer.enumerateChildNodes { node, stop in
            guard let name = node.name else { return }
            if name == suffix {
                exact = node
                stop.pointee = true
            } else if name.hasSuffix("_" + suffix) || name.hasSuffix(":" + suffix) {
                suffixMatch = node
            }
        }
        return exact ?? suffixMatch
    }

    private func normalizeAvatarScaleAndGround() {
        let headN = findBone("HeadTop_End") ?? findBone("Head")
        let lFoot = findBone("LeftToe_End") ?? findBone("LeftToeBase") ?? findBone("LeftFoot")
        let rFoot = findBone("RightToe_End") ?? findBone("RightToeBase") ?? findBone("RightFoot")

        if let headN, let lf = lFoot, let rf = rFoot {
            let topY = headN.simdWorldPosition.y + (headN.name?.contains("Top") == true ? 0.02 : 0.16)
            let botY = min(lf.simdWorldPosition.y, rf.simdWorldPosition.y) - 0.04
            let span = max(0.4, topY - botY)
            let targetHeight: Float = 1.66
            let scale = targetHeight / span
            modelContainer.simdScale = SIMD3<Float>(repeating: scale)

            let newBotY = min(lf.simdWorldPosition.y, rf.simdWorldPosition.y) - 0.04 * scale
            let hipsX = (findBone("Hips")?.simdWorldPosition.x) ?? 0
            let hipsZ = (findBone("Hips")?.simdWorldPosition.z) ?? 0
            restRootOffset = SIMD3<Float>(-hipsX, -newBotY, -hipsZ)
            modelContainer.simdPosition = restRootOffset
            bindFootY = min(lf.simdWorldPosition.y, rf.simdWorldPosition.y)
        }
    }

    private func makeBinding(_ node: SCNNode?, child: SCNNode?, fallbackDir: SIMD3<Float>) -> BoneBinding? {
        guard let node else { return nil }
        let dir: SIMD3<Float>
        if let child {
            dir = safeNormalize(child.simdWorldPosition - node.simdWorldPosition, fallback: fallbackDir)
        } else {
            dir = fallbackDir
        }
        return BoneBinding(
            node: node,
            bindLocalRot: node.simdOrientation,
            bindWorldRot: node.simdWorldOrientation,
            bindWorldDir: dir
        )
    }

    private func bindSkinnedBones() {
        let hipsN = findBone("Hips")
        let spineN = findBone("Spine")
        let chestN = findBone("Spine2") ?? findBone("Spine1") ?? findBone("Chest")
        let neckN = findBone("Neck")
        let headN = findBone("Head")
        let headTopN = findBone("HeadTop_End")

        let lArmN = findBone("LeftArm") ?? findBone("LeftUpperArm")
        let lForeN = findBone("LeftForeArm") ?? findBone("LeftLowerArm")
        let lHandN = findBone("LeftHand")

        let rArmN = findBone("RightArm") ?? findBone("RightUpperArm")
        let rForeN = findBone("RightForeArm") ?? findBone("RightLowerArm")
        let rHandN = findBone("RightHand")

        let lUpLegN = findBone("LeftUpLeg") ?? findBone("LeftUpperLeg")
        let lLegN = findBone("LeftLeg") ?? findBone("LeftLowerLeg")
        let lFootN = findBone("LeftFoot")

        let rUpLegN = findBone("RightUpLeg") ?? findBone("RightUpperLeg")
        let rLegN = findBone("RightLeg") ?? findBone("RightLowerLeg")
        let rFootN = findBone("RightFoot")

        hips = makeBinding(hipsN, child: spineN, fallbackDir: SIMD3(0, 1, 0))
        spine = makeBinding(spineN, child: chestN, fallbackDir: SIMD3(0, 1, 0))
        chest = makeBinding(chestN, child: neckN ?? headN, fallbackDir: SIMD3(0, 1, 0))
        head = makeBinding(headN, child: headTopN, fallbackDir: SIMD3(0, 1, 0))

        leftUpperArm = makeBinding(lArmN, child: lForeN, fallbackDir: SIMD3(1, 0, 0))
        leftLowerArm = makeBinding(lForeN, child: lHandN, fallbackDir: SIMD3(1, 0, 0))
        rightUpperArm = makeBinding(rArmN, child: rForeN, fallbackDir: SIMD3(-1, 0, 0))
        rightLowerArm = makeBinding(rForeN, child: rHandN, fallbackDir: SIMD3(-1, 0, 0))

        leftUpperLeg = makeBinding(lUpLegN, child: lLegN, fallbackDir: SIMD3(0, -1, 0))
        leftLowerLeg = makeBinding(lLegN, child: lFootN, fallbackDir: SIMD3(0, -1, 0))
        rightUpperLeg = makeBinding(rUpLegN, child: rLegN, fallbackDir: SIMD3(0, -1, 0))
        rightLowerLeg = makeBinding(rLegN, child: rFootN, fallbackDir: SIMD3(0, -1, 0))

        leftFootNode = lFootN
        rightFootNode = rFootN

        if let hipsN {
            restHipsLocalPos = hipsN.simdPosition
        }
    }

    private func applyJustDanceRimAndAccessories() {
        let neon = style.neonNS.usingColorSpace(.sRGB) ?? style.neonNS
        let nr = Float(neon.redComponent)
        let ng = Float(neon.greenComponent)
        let nb = Float(neon.blueComponent)

        let rimShader = """
        #pragma arguments
        float3 uRimColor;
        float uRimStrength;
        #pragma body
        float3 n = normalize(_surface.normal);
        float3 v = normalize(_surface.view);
        float fresnel = pow(1.0 - saturate(dot(n, v)), 2.6);
        _output.color.rgb += uRimColor * fresnel * uRimStrength;
        """

        modelContainer.enumerateChildNodes { node, _ in
            guard let geom = node.geometry else { return }
            let mats = geom.materials.map { orig -> SCNMaterial in
                let m = orig.copy() as! SCNMaterial
                m.shaderModifiers = [.fragment: rimShader]
                m.setValue(SCNVector3(nr, ng, nb), forKey: "uRimColor")
                m.setValue(NSNumber(value: 0.65), forKey: "uRimStrength")
                rimMaterials.append(m)
                return m
            }
            geom.materials = mats
        }

        if let rightHand = findBone("RightHand") {
            let worldScale = max(0.01, simd_length(rightHand.simdWorldTransform.columns.0))
            let invS = 1.0 / worldScale

            let gloveMat = SCNMaterial()
            gloveMat.diffuse.contents = style.gloveNS
            gloveMat.emission.contents = style.gloveNS
            gloveMat.emission.intensity = 1.8
            gloveMat.transparency = 0.85
            gloveMat.roughness.contents = 0.12
            gloveMaterials.append(gloveMat)

            let cuff = SCNTorus(ringRadius: CGFloat(0.048 * invS), pipeRadius: CGFloat(0.012 * invS))
            cuff.materials = [gloveMat]
            let cuffNode = SCNNode(geometry: cuff)
            cuffNode.name = "JustDanceGloveCuff"
            rightHand.addChildNode(cuffNode)

            let aura = SCNSphere(radius: CGFloat(0.068 * invS))
            let auraMat = SCNMaterial()
            auraMat.diffuse.contents = style.gloveNS.withAlphaComponent(0.35)
            auraMat.emission.contents = style.gloveNS
            auraMat.emission.intensity = 1.6
            auraMat.blendMode = .add
            auraMat.writesToDepthBuffer = false
            aura.materials = [auraMat]
            gloveMaterials.append(auraMat)
            let auraNode = SCNNode(geometry: aura)
            auraNode.name = "JustDanceGloveAura"
            rightHand.addChildNode(auraNode)
        }

        if let headNode = findBone("Head") {
            let worldScale = max(0.01, simd_length(headNode.simdWorldTransform.columns.0))
            let invS = 1.0 / worldScale
            let halo = SCNTorus(ringRadius: CGFloat(0.115 * invS), pipeRadius: CGFloat(0.014 * invS))
            let haloMat = SCNMaterial()
            haloMat.diffuse.contents = style.gloveNS
            haloMat.emission.contents = style.gloveNS
            haloMat.emission.intensity = 2.0
            halo.materials = [haloMat]
            gloveMaterials.append(haloMat)
            let node = SCNNode(geometry: halo)
            node.position = SCNVector3(0, CGFloat(0.28 * invS), 0)
            node.name = "LeaderHalo"
            headNode.addChildNode(node)
            crownNode = node
        }
    }

    public func setCrownVisible(_ visible: Bool) {
        crownNode?.isHidden = !visible
    }

    public func triggerBurst(strength: Float = 1.0) {
        flashAmount = max(flashAmount, strength)
    }

    private func filteredJoint(_ name: JointName, from pose: Pose3D, dt: Float) -> SIMD3<Float>? {
        guard let raw = pose[name]?.simd else { return nil }
        var f = filters[name] ?? OneEuroVec3(minCutoff: 2.0, beta: 0.55)
        let out = f.filter(raw, dt: dt)
        filters[name] = f
        return out
    }

    public func apply(pose: Pose3D, dt: Float, beatPulse: Float) {
        let lerpT = min(1.0, max(0.12, dt * 16.0))
        flashAmount = max(0, flashAmount - dt * 2.6)

        let rimStrength = NSNumber(value: 0.62 + beatPulse * 0.35 + flashAmount * 1.1)
        for m in rimMaterials { m.setValue(rimStrength, forKey: "uRimStrength") }
        let gloveIntensity = CGFloat(1.45 + beatPulse * 0.55 + flashAmount * 1.5)
        for m in gloveMaterials { m.emission.intensity = gloveIntensity }

        guard !pose.isEmpty else {
            applyIdleGroove(beatPulse: beatPulse, lerpT: lerpT)
            return
        }

        let ls = filteredJoint(.leftShoulder, from: pose, dt: dt)
        let rs = filteredJoint(.rightShoulder, from: pose, dt: dt)
        let lh = filteredJoint(.leftHip, from: pose, dt: dt)
        let rh = filteredJoint(.rightHip, from: pose, dt: dt)
        let nose = filteredJoint(.nose, from: pose, dt: dt)
        let le = filteredJoint(.leftElbow, from: pose, dt: dt)
        let lw = filteredJoint(.leftWrist, from: pose, dt: dt)
        let re = filteredJoint(.rightElbow, from: pose, dt: dt)
        let rw = filteredJoint(.rightWrist, from: pose, dt: dt)
        let lk = filteredJoint(.leftKnee, from: pose, dt: dt)
        let la = filteredJoint(.leftAnkle, from: pose, dt: dt)
        let rk = filteredJoint(.rightKnee, from: pose, dt: dt)
        let ra = filteredJoint(.rightAnkle, from: pose, dt: dt)

        var hipsDeltaWorld = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        var swayX: Float = 0
        var bounceY: Float = beatPulse * 0.024
        if let lh, let rh {
            let hipMid = (lh + rh) * 0.5
            swayX = max(-0.20, min(0.20, hipMid.x * 0.28))
            bounceY += max(-0.07, min(0.07, hipMid.y * 0.16))
            let hipVec = lh - rh
            if hypot(hipVec.x, hipVec.z) > 0.08 && hipVec.x > 0.02 {
                let yaw = max(-0.48, min(0.48, atan2(-hipVec.z, hipVec.x)))
                hipsDeltaWorld = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))
            }
        }
        applyBoneDelta(hips, deltaWorld: hipsDeltaWorld, lerpT: lerpT)

        if let ls, let rs, let lh, let rh {
            let midS = (ls + rs) * 0.5
            let midH = (lh + rh) * 0.5
            let torsoDir = safeNormalize(midS - midH, fallback: SIMD3(0, 1, 0))
            let lean = shortestArc(from: SIMD3(0, 1, 0), to: torsoDir, maxAngle: 0.36)
            let shVec = ls - rs
            var shYaw: Float = 0
            if hypot(shVec.x, shVec.z) > 0.08 && shVec.x > 0.02 {
                shYaw = max(-0.52, min(0.52, atan2(-shVec.z, shVec.x)))
            }
            let chestDelta = lean * simd_quatf(angle: shYaw, axis: SIMD3(0, 1, 0))
            let halfDelta = simd_slerp(hipsDeltaWorld, chestDelta, 0.45)
            applyBoneDelta(spine, deltaWorld: halfDelta, lerpT: lerpT)
            applyBoneDelta(chest, deltaWorld: chestDelta, lerpT: lerpT)
        } else {
            applyBoneDelta(spine, deltaWorld: hipsDeltaWorld, lerpT: lerpT)
            applyBoneDelta(chest, deltaWorld: hipsDeltaWorld, lerpT: lerpT)
        }

        if let nose, let ls, let rs {
            let midS = (ls + rs) * 0.5
            let headDir = safeNormalize(nose - midS, fallback: SIMD3(0, 1, 0))
            let headDelta = shortestArc(from: SIMD3(0, 1, 0), to: headDir, maxAngle: 0.34)
            applyBoneDelta(head, deltaWorld: headDelta, lerpT: lerpT)
        }

        if let ls, let le {
            let upperDir = safeNormalize(le - ls, fallback: SIMD3(1, -0.3, 0))
            applyLimb(leftUpperArm, targetWorldDir: upperDir, maxAngle: 2.6, lerpT: lerpT)
            if let lw {
                let lowerDir = safeNormalize(lw - le, fallback: upperDir)
                applyLimb(leftLowerArm, targetWorldDir: lowerDir, maxAngle: 2.6, lerpT: lerpT)
            }
        }

        if let rs, let re {
            let upperDir = safeNormalize(re - rs, fallback: SIMD3(-1, -0.3, 0))
            applyLimb(rightUpperArm, targetWorldDir: upperDir, maxAngle: 2.6, lerpT: lerpT)
            if let rw {
                let lowerDir = safeNormalize(rw - re, fallback: upperDir)
                applyLimb(rightLowerArm, targetWorldDir: lowerDir, maxAngle: 2.6, lerpT: lerpT)
            }
        }

        if let lh, let lk {
            let thighDir = safeNormalize(lk - lh, fallback: SIMD3(0, -1, 0))
            applyLimb(leftUpperLeg, targetWorldDir: thighDir, maxAngle: 1.15, lerpT: lerpT)
            if let la {
                let calfDir = safeNormalize(la - lk, fallback: thighDir)
                applyLimb(leftLowerLeg, targetWorldDir: calfDir, maxAngle: 1.35, lerpT: lerpT)
            }
        }

        if let rh, let rk {
            let thighDir = safeNormalize(rk - rh, fallback: SIMD3(0, -1, 0))
            applyLimb(rightUpperLeg, targetWorldDir: thighDir, maxAngle: 1.15, lerpT: lerpT)
            if let ra {
                let calfDir = safeNormalize(ra - rk, fallback: thighDir)
                applyLimb(rightLowerLeg, targetWorldDir: calfDir, maxAngle: 1.35, lerpT: lerpT)
            }
        }

        var groundAdjustY: Float = 0
        if let lf = leftFootNode, let rf = rightFootNode {
            let curMinFootY = min(lf.simdWorldPosition.y, rf.simdWorldPosition.y) - rootNode.simdWorldPosition.y
            groundAdjustY = max(-0.22, min(0.22, bindFootY - curMinFootY))
        }
        let desiredRoot = restRootOffset + SIMD3<Float>(swayX, bounceY + groundAdjustY, 0)
        modelContainer.simdPosition = simd_mix(modelContainer.simdPosition, desiredRoot, SIMD3<Float>(repeating: lerpT))
    }

    private func applyIdleGroove(beatPulse: Float, lerpT: Float) {
        let bounce = beatPulse * 0.028
        modelContainer.simdPosition = simd_mix(
            modelContainer.simdPosition,
            restRootOffset + SIMD3<Float>(0, bounce, 0),
            SIMD3<Float>(repeating: lerpT)
        )
        let idQ = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        applyBoneDelta(hips, deltaWorld: idQ, lerpT: lerpT)
        applyBoneDelta(spine, deltaWorld: idQ, lerpT: lerpT)
        applyBoneDelta(chest, deltaWorld: idQ, lerpT: lerpT)
        applyBoneDelta(head, deltaWorld: idQ, lerpT: lerpT)

        applyLimb(leftUpperArm, targetWorldDir: safeNormalize(SIMD3(0.45, -0.88 + beatPulse * 0.08, 0.08), fallback: SIMD3(0, -1, 0)), maxAngle: 2.4, lerpT: lerpT)
        applyLimb(leftLowerArm, targetWorldDir: safeNormalize(SIMD3(0.28, -0.82, 0.42), fallback: SIMD3(0, -1, 0)), maxAngle: 2.4, lerpT: lerpT)
        applyLimb(rightUpperArm, targetWorldDir: safeNormalize(SIMD3(-0.45, -0.88 + beatPulse * 0.08, 0.08), fallback: SIMD3(0, -1, 0)), maxAngle: 2.4, lerpT: lerpT)
        applyLimb(rightLowerArm, targetWorldDir: safeNormalize(SIMD3(-0.28, -0.82, 0.42), fallback: SIMD3(0, -1, 0)), maxAngle: 2.4, lerpT: lerpT)

        applyLimb(leftUpperLeg, targetWorldDir: SIMD3(0.06, -0.99, 0), maxAngle: 1.0, lerpT: lerpT)
        applyLimb(leftLowerLeg, targetWorldDir: SIMD3(0.02, -1.0, 0), maxAngle: 1.0, lerpT: lerpT)
        applyLimb(rightUpperLeg, targetWorldDir: SIMD3(-0.06, -0.99, 0), maxAngle: 1.0, lerpT: lerpT)
        applyLimb(rightLowerLeg, targetWorldDir: SIMD3(-0.02, -1.0, 0), maxAngle: 1.0, lerpT: lerpT)
    }

    private func applyLimb(_ binding: BoneBinding?, targetWorldDir: SIMD3<Float>, maxAngle: Float, lerpT: Float) {
        guard let binding else { return }
        let deltaWorld = shortestArc(from: binding.bindWorldDir, to: targetWorldDir, maxAngle: maxAngle)
        applyBoneDelta(binding, deltaWorld: deltaWorld, lerpT: lerpT)
    }

    private func applyBoneDelta(_ binding: BoneBinding?, deltaWorld: simd_quatf, lerpT: Float) {
        guard let binding else { return }
        let rootWorld = rootNode.simdWorldOrientation
        let parentWorld = binding.node.parent?.simdWorldOrientation ?? rootWorld
        let parentInRoot = rootWorld.inverse * parentWorld
        let targetInRoot = deltaWorld * binding.bindWorldRot
        let targetLocal = parentInRoot.inverse * targetInRoot
        slerp(binding.node, to: targetLocal, t: lerpT)
    }

    private func slerp(_ node: SCNNode, to target: simd_quatf, t: Float) {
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
        let chest = SCNNode(); chest.name = "Chest"; chest.position = SCNVector3(0, 0.30, 0)
        chest.geometry = SCNCapsule(capRadius: 0.14, height: 0.45)
        hips.addChildNode(chest)
        root.addChildNode(hips)
        return root
    }
}
