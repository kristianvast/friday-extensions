import AppKit
import FridayDanceCore
import SceneKit
import simd

@MainActor
public final class DanceStageScene {
    public let scene: SCNScene
    public let cameraNode: SCNNode
    public let coachRig: DancerRig
    public private(set) var playerRigs: [DancerRig] = []
    public private(set) var videoBackdropMode: Bool = false
    private let environmentRoot = SCNNode()
    private let coachRoot = SCNNode()
    private var playerPads: [SCNNode] = []
    private var hitWaveRings: [SCNNode] = []
    private var beatRings: [SCNNode] = []
    private var lightPillars: [SCNNode] = []
    private var spotLeft: SCNNode!
    private var spotRight: SCNNode!
    private var goldBurstNode: SCNNode!
    private var coachHaloRing: SCNNode!
    private var baseCameraPos = SCNVector3(0, 1.55, 5.55)
    private var goldFlash: Float = 0
    private var currentPlayerCount: Int = 2

    public init(playerCount: Int = 2) {
        self.scene = SCNScene()
        self.cameraNode = SCNNode()
        self.coachRig = DancerRig(style: .coach)
        self.scene.rootNode.addChildNode(environmentRoot)
        self.scene.rootNode.addChildNode(coachRoot)

        setupEnvironment()
        setupFloorAndGrid()
        setupLightPillarsAndBeams()
        setupCoach()
        configurePlayers(count: playerCount)
    }

    public func setVideoBackdropMode(_ enabled: Bool) {
        videoBackdropMode = enabled
        environmentRoot.isHidden = enabled
        coachRoot.isHidden = enabled
        scene.background.contents = enabled ? NSColor.clear : Self.makeBackdropGradient()
        scene.fogStartDistance = enabled ? 40.0 : 9.0
        scene.fogEndDistance = enabled ? 80.0 : 24.0
        layoutPlayers()
    }

    private func setupEnvironment() {
        scene.background.contents = Self.makeBackdropGradient()
        scene.fogStartDistance = 9.0
        scene.fogEndDistance = 24.0
        scene.fogColor = NSColor(red: 0.05, green: 0.02, blue: 0.14, alpha: 1)

        let cam = SCNCamera()
        cam.fieldOfView = 42
        cam.zNear = 0.1
        cam.zFar = 50
        cam.wantsHDR = true
        cam.bloomIntensity = 0.48
        cam.bloomThreshold = 0.84
        cam.bloomBlurRadius = 9.0
        cam.exposureOffset = 0.05
        cameraNode.camera = cam
        cameraNode.position = baseCameraPos
        cameraNode.look(at: SCNVector3(0, 1.05, -0.30))
        scene.rootNode.addChildNode(cameraNode)

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 380
        ambient.light?.color = NSColor(red: 0.42, green: 0.34, blue: 0.72, alpha: 1)
        scene.rootNode.addChildNode(ambient)

        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 950
        key.light?.color = NSColor(red: 1.0, green: 0.98, blue: 1.0, alpha: 1)
        key.position = SCNVector3(1.5, 5.5, 4.2)
        key.look(at: SCNVector3(0, 1.0, 0))
        scene.rootNode.addChildNode(key)

        spotLeft = makeSpot(color: NSColor(red: 0.0, green: 0.90, blue: 1.0, alpha: 1), pos: SCNVector3(-4.2, 4.8, 1.8))
        spotRight = makeSpot(color: NSColor(red: 1.0, green: 0.18, blue: 0.65, alpha: 1), pos: SCNVector3(4.2, 4.8, 1.8))
        scene.rootNode.addChildNode(spotLeft)
        scene.rootNode.addChildNode(spotRight)

        let rim = SCNNode()
        rim.light = SCNLight()
        rim.light?.type = .omni
        rim.light?.intensity = 700
        rim.light?.color = NSColor(red: 0.55, green: 0.25, blue: 1.0, alpha: 1)
        rim.position = SCNVector3(0, 2.8, -3.5)
        scene.rootNode.addChildNode(rim)
    }

    private func makeSpot(color: NSColor, pos: SCNVector3) -> SCNNode {
        let node = SCNNode()
        let light = SCNLight()
        light.type = .spot
        light.color = color
        light.intensity = 1200
        light.spotInnerAngle = 22
        light.spotOuterAngle = 56
        light.attenuationEndDistance = 16
        node.light = light
        node.position = pos
        node.look(at: SCNVector3(0, 1.0, -0.5))
        return node
    }

    private func setupFloorAndGrid() {
        let floor = SCNFloor()
        floor.reflectivity = 0.22
        floor.reflectionFalloffEnd = 4.0
        floor.reflectionResolutionScaleFactor = 0.5
        let floorMat = SCNMaterial()
        floorMat.diffuse.contents = NSColor(red: 0.04, green: 0.03, blue: 0.12, alpha: 1)
        floorMat.roughness.contents = 0.22
        floorMat.metalness.contents = 0.35
        floor.materials = [floorMat]
        let floorNode = SCNNode(geometry: floor)
        environmentRoot.addChildNode(floorNode)

        let gridMat = SCNMaterial()
        gridMat.diffuse.contents = NSColor(red: 0.35, green: 0.18, blue: 0.95, alpha: 0.45)
        gridMat.emission.contents = NSColor(red: 0.45, green: 0.20, blue: 1.0, alpha: 1)
        gridMat.emission.intensity = 0.85

        for i in -7...7 {
            let line = SCNBox(width: 0.016, height: 0.004, length: 16.0, chamferRadius: 0)
            line.materials = [gridMat]
            let n = SCNNode(geometry: line)
            n.position = SCNVector3(Float(i) * 0.85, 0.003, -2.0)
            environmentRoot.addChildNode(n)
        }
        for i in -8...4 {
            let line = SCNBox(width: 14.0, height: 0.004, length: 0.016, chamferRadius: 0)
            line.materials = [gridMat]
            let n = SCNNode(geometry: line)
            n.position = SCNVector3(0, 0.003, Float(i) * 0.95)
            environmentRoot.addChildNode(n)
        }

        let ringColors: [NSColor] = [
            NSColor(red: 0.0, green: 0.95, blue: 1.0, alpha: 1),
            NSColor(red: 1.0, green: 0.18, blue: 0.65, alpha: 1),
            NSColor(red: 0.58, green: 0.25, blue: 1.0, alpha: 1),
        ]
        for (idx, color) in ringColors.enumerated() {
            let torus = SCNTorus(ringRadius: CGFloat(1.35 + Double(idx) * 0.95), pipeRadius: 0.018)
            let m = SCNMaterial()
            m.diffuse.contents = color
            m.emission.contents = color
            m.emission.intensity = 1.4
            torus.materials = [m]
            let node = SCNNode(geometry: torus)
            node.position = SCNVector3(0, 0.012, -1.05)
            environmentRoot.addChildNode(node)
            beatRings.append(node)
        }
    }

    private func setupLightPillarsAndBeams() {
        let positions: [(Float, Float, NSColor)] = [
            (-4.2, -3.6, NSColor(red: 0.0, green: 0.92, blue: 1.0, alpha: 1)),
            (-2.8, -4.4, NSColor(red: 1.0, green: 0.18, blue: 0.62, alpha: 1)),
            (0.0, -5.0, NSColor(red: 0.62, green: 0.22, blue: 1.0, alpha: 1)),
            (2.8, -4.4, NSColor(red: 1.0, green: 0.18, blue: 0.62, alpha: 1)),
            (4.2, -3.6, NSColor(red: 0.0, green: 0.92, blue: 1.0, alpha: 1)),
        ]
        for (x, z, col) in positions {
            let cyl = SCNCylinder(radius: 0.055, height: 5.8)
            let m = SCNMaterial()
            m.diffuse.contents = col
            m.emission.contents = col
            m.emission.intensity = 1.6
            cyl.materials = [m]
            let n = SCNNode(geometry: cyl)
            n.position = SCNVector3(x, 2.9, z)
            environmentRoot.addChildNode(n)
            lightPillars.append(n)
        }

        let arch = SCNTorus(ringRadius: 2.3, pipeRadius: 0.045)
        let archMat = SCNMaterial()
        archMat.diffuse.contents = NSColor(red: 1.0, green: 0.22, blue: 0.72, alpha: 1)
        archMat.emission.contents = NSColor(red: 1.0, green: 0.22, blue: 0.72, alpha: 1)
        archMat.emission.intensity = 1.4
        arch.materials = [archMat]
        let archNode = SCNNode(geometry: arch)
        archNode.eulerAngles = SCNVector3(Float.pi / 2, 0, 0)
        archNode.position = SCNVector3(0, 1.5, -3.6)
        environmentRoot.addChildNode(archNode)
        lightPillars.append(archNode)

        goldBurstNode = SCNNode()
        goldBurstNode.position = SCNVector3(0, 1.45, -0.8)
        let starTex = Self.makeGlowParticleImage(star: true)
        let orbTex = Self.makeGlowParticleImage(star: false)

        let ps = SCNParticleSystem()
        ps.birthRate = 0
        ps.particleLifeSpan = 1.15
        ps.particleSize = 0.14
        ps.particleVelocity = 3.8
        ps.particleVelocityVariation = 1.6
        ps.spreadingAngle = 180
        ps.particleImage = starTex
        ps.particleColor = NSColor(red: 1.0, green: 0.86, blue: 0.22, alpha: 1)
        ps.blendMode = .additive
        goldBurstNode.addParticleSystem(ps)
        scene.rootNode.addChildNode(goldBurstNode)

        let ambientDust = SCNParticleSystem()
        ambientDust.birthRate = 18
        ambientDust.particleLifeSpan = 6.0
        ambientDust.particleSize = 0.075
        ambientDust.particleVelocity = 0.35
        ambientDust.spreadingAngle = 180
        ambientDust.emitterShape = SCNBox(width: 9, height: 4, length: 6, chamferRadius: 0)
        ambientDust.particleImage = orbTex
        ambientDust.particleColor = NSColor(red: 0.45, green: 0.88, blue: 1.0, alpha: 0.7)
        ambientDust.blendMode = .additive
        let dustNode = SCNNode()
        dustNode.position = SCNVector3(0, 2.2, -1.5)
        dustNode.addParticleSystem(ambientDust)
        scene.rootNode.addChildNode(dustNode)
    }

    private func setupCoach() {
        let podium = SCNCylinder(radius: 0.82, height: 0.16)
        let pMat = SCNMaterial()
        pMat.diffuse.contents = NSColor(red: 0.09, green: 0.08, blue: 0.24, alpha: 1)
        pMat.metalness.contents = 0.55
        pMat.roughness.contents = 0.18
        podium.materials = [pMat]
        let podiumNode = SCNNode(geometry: podium)
        podiumNode.position = SCNVector3(0, 0.08, -1.05)
        coachRoot.addChildNode(podiumNode)

        let rim = SCNTorus(ringRadius: 0.83, pipeRadius: 0.028)
        let rimMat = SCNMaterial()
        rimMat.diffuse.contents = NSColor(red: 1.0, green: 0.84, blue: 0.0, alpha: 1)
        rimMat.emission.contents = NSColor(red: 1.0, green: 0.84, blue: 0.0, alpha: 1)
        rimMat.emission.intensity = 1.9
        rim.materials = [rimMat]
        coachHaloRing = SCNNode(geometry: rim)
        coachHaloRing.position = SCNVector3(0, 0.165, -1.05)
        coachRoot.addChildNode(coachHaloRing)

        coachRig.rootNode.position = SCNVector3(0, 0.16, -1.05)
        coachRig.rootNode.scale = SCNVector3(1.10, 1.10, 1.10)
        coachRoot.addChildNode(coachRig.rootNode)
    }

    public func configurePlayers(count: Int) {
        let clamped = max(1, min(4, count))
        currentPlayerCount = clamped
        for rig in playerRigs { rig.rootNode.removeFromParentNode() }
        for pad in playerPads { pad.removeFromParentNode() }
        for wave in hitWaveRings { wave.removeFromParentNode() }
        playerRigs.removeAll()
        playerPads.removeAll()
        hitWaveRings.removeAll()

        for i in 0..<clamped {
            let style = DancerStyle.player(i)
            let rig = DancerRig(style: style)
            scene.rootNode.addChildNode(rig.rootNode)
            playerRigs.append(rig)

            let pad = SCNTorus(ringRadius: 0.44, pipeRadius: 0.024)
            let m = SCNMaterial()
            m.diffuse.contents = style.neonNS
            m.emission.contents = style.neonNS
            m.emission.intensity = 1.75
            pad.materials = [m]
            let padNode = SCNNode(geometry: pad)
            scene.rootNode.addChildNode(padNode)
            playerPads.append(padNode)

            let wave = SCNTorus(ringRadius: 0.44, pipeRadius: 0.018)
            let wm = SCNMaterial()
            wm.diffuse.contents = style.gloveNS
            wm.emission.contents = style.gloveNS
            wm.emission.intensity = 2.2
            wm.blendMode = .add
            wave.materials = [wm]
            let waveNode = SCNNode(geometry: wave)
            waveNode.opacity = 0
            scene.rootNode.addChildNode(waveNode)
            hitWaveRings.append(waveNode)
        }
        layoutPlayers()
    }

    private func layoutPlayers() {
        let clamped = max(1, min(4, currentPlayerCount))
        let stageLayouts: [[SIMD3<Float>]] = [
            [SIMD3(1.22, 0, 0.45)],
            [SIMD3(-1.38, 0, 0.42), SIMD3(1.38, 0, 0.42)],
            [SIMD3(-1.72, 0, 0.52), SIMD3(0.0, 0, 0.82), SIMD3(1.72, 0, 0.52)],
            [SIMD3(-2.05, 0, 0.48), SIMD3(-0.78, 0, 0.78), SIMD3(0.78, 0, 0.78), SIMD3(2.05, 0, 0.48)],
        ]
        let videoLayouts: [[SIMD3<Float>]] = [
            [SIMD3(1.80, -0.08, 0.85)],
            [SIMD3(-1.90, -0.08, 0.85), SIMD3(1.90, -0.08, 0.85)],
            [SIMD3(-2.15, -0.08, 0.80), SIMD3(1.42, -0.08, 1.05), SIMD3(2.30, -0.08, 0.78)],
            [SIMD3(-2.28, -0.08, 0.72), SIMD3(-1.32, -0.08, 0.98), SIMD3(1.32, -0.08, 0.98), SIMD3(2.28, -0.08, 0.72)],
        ]
        let coords = (videoBackdropMode ? videoLayouts : stageLayouts)[clamped - 1]
        let s: Float = videoBackdropMode ? (clamped >= 3 ? 0.72 : 0.80) : (clamped >= 3 ? 0.86 : 0.94)

        for i in playerRigs.indices {
            let pos = coords[i]
            playerRigs[i].rootNode.position = SCNVector3(pos.x, pos.y, pos.z)
            playerRigs[i].rootNode.scale = SCNVector3(s, s, s)
            playerPads[i].position = SCNVector3(pos.x, pos.y + 0.015, pos.z)
            playerPads[i].scale = SCNVector3(s, s, s)
            hitWaveRings[i].position = SCNVector3(pos.x, pos.y + 0.03, pos.z)
        }
    }

    public func triggerGoldMoveCelebration() {
        goldFlash = 1.0
        coachRig.triggerBurst(strength: 1.5)
        for i in playerRigs.indices {
            triggerPlayerBurst(playerIndex: i, strength: 1.4)
        }
        if let ps = goldBurstNode.particleSystems?.first {
            ps.birthRate = 260
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                ps.birthRate = 0
            }
        }
    }

    public func triggerPlayerBurst(playerIndex: Int, strength: Float) {
        guard playerIndex >= 0 && playerIndex < playerRigs.count else { return }
        playerRigs[playerIndex].triggerBurst(strength: strength)
        guard playerIndex < hitWaveRings.count else { return }
        let ring = hitWaveRings[playerIndex]
        ring.removeAllActions()
        ring.scale = SCNVector3(0.75, 0.75, 0.75)
        ring.opacity = 0.95
        let expand = SCNAction.scale(to: CGFloat(1.9 + strength * 0.4), duration: 0.42)
        expand.timingMode = .easeOut
        let fade = SCNAction.fadeOut(duration: 0.42)
        ring.runAction(.group([expand, fade]))
    }

    public func update(
        songTime: Double,
        bpm: Double,
        dt: Float,
        coachPose: Pose3D,
        players: [TrackedPlayer],
        leaderIndex: Int?
    ) {
        let beatPhase = (songTime * max(60, bpm) / 60.0).truncatingRemainder(dividingBy: 1.0)
        let beatPulse = Float(pow(max(0, 1.0 - beatPhase * 2.2), 2.0))
        goldFlash = max(0, goldFlash - dt * 1.8)

        if !videoBackdropMode {
            coachRig.apply(pose: coachPose, dt: dt, beatPulse: beatPulse)
        }

        for i in playerRigs.indices {
            let pPose = players.first(where: { $0.id == i })?.pose3D ?? Pose3D()
            playerRigs[i].setCrownVisible(leaderIndex == i && players.count > 1)
            playerRigs[i].apply(pose: pPose, dt: dt, beatPulse: beatPulse)
            playerPads[i].geometry?.firstMaterial?.emission.intensity = CGFloat(1.4 + beatPulse * 0.7 + goldFlash * 1.4)
        }

        if !videoBackdropMode {
            for (idx, ring) in beatRings.enumerated() {
                let scale = 1.0 + beatPulse * (0.045 + Float(idx) * 0.015) + goldFlash * 0.08
                ring.scale = SCNVector3(scale, 1, scale)
                ring.geometry?.firstMaterial?.emission.intensity = CGFloat(1.2 + beatPulse * 0.9 + goldFlash * 1.5)
            }

            let sway = Float(sin(songTime * 0.7)) * 0.22
            let zoomKick = beatPulse * 0.07 + goldFlash * 0.28
            cameraNode.position = SCNVector3(
                baseCameraPos.x + CGFloat(sway),
                baseCameraPos.y + CGFloat(beatPulse * 0.03),
                baseCameraPos.z - CGFloat(zoomKick)
            )
            cameraNode.look(at: SCNVector3(0, 1.02, -0.35))

            for (idx, pillar) in lightPillars.enumerated() {
                let wave = Float(sin(songTime * 4.0 + Double(idx) * 0.9)) * 0.35 + 1.35
                pillar.geometry?.firstMaterial?.emission.intensity = CGFloat(wave + beatPulse * 0.6 + goldFlash * 1.2)
            }
            coachHaloRing.geometry?.firstMaterial?.emission.intensity = CGFloat(1.6 + beatPulse * 0.8 + goldFlash * 2.0)
        } else {
            let zoomKick = beatPulse * 0.04 + goldFlash * 0.14
            cameraNode.position = SCNVector3(
                baseCameraPos.x,
                baseCameraPos.y,
                baseCameraPos.z - CGFloat(zoomKick)
            )
            cameraNode.look(at: SCNVector3(0, 1.02, -0.25))
        }

        let spotAngle = Float(sin(songTime * 1.4)) * 0.45
        spotLeft.look(at: SCNVector3(CGFloat(spotAngle * 2.0), 1.0, -0.6))
        spotRight.look(at: SCNVector3(CGFloat(-spotAngle * 2.0), 1.0, -0.6))
    }

    private static func makeGlowParticleImage(star: Bool) -> NSImage {
        let size = NSSize(width: 64, height: 64)
        let img = NSImage(size: size)
        img.lockFocus()
        let rect = NSRect(origin: .zero, size: size)
        NSColor.clear.setFill()
        rect.fill()
        let grad = NSGradient(colors: [
            NSColor.white,
            NSColor.white.withAlphaComponent(0.75),
            NSColor.white.withAlphaComponent(0.18),
            NSColor.clear,
        ])
        let center = NSPoint(x: 32, y: 32)
        grad?.draw(fromCenter: center, radius: 0, toCenter: center, radius: 30, options: [])
        if star {
            NSColor.white.setFill()
            let hBar = NSBezierPath(ovalIn: NSRect(x: 4, y: 29, width: 56, height: 6))
            let vBar = NSBezierPath(ovalIn: NSRect(x: 29, y: 4, width: 6, height: 56))
            hBar.fill()
            vBar.fill()
        }
        img.unlockFocus()
        return img
    }

    private static func makeBackdropGradient() -> NSImage {
        let size = NSSize(width: 512, height: 512)
        let img = NSImage(size: size)
        img.lockFocus()
        let grad = NSGradient(colors: [
            NSColor(red: 0.03, green: 0.01, blue: 0.11, alpha: 1),
            NSColor(red: 0.11, green: 0.03, blue: 0.27, alpha: 1),
            NSColor(red: 0.20, green: 0.04, blue: 0.32, alpha: 1),
            NSColor(red: 0.04, green: 0.02, blue: 0.14, alpha: 1),
        ])
        grad?.draw(in: NSRect(origin: .zero, size: size), angle: 90)
        img.unlockFocus()
        return img
    }
}
