import AppKit
import Foundation
import SceneKit
import simd

struct PaperConstraint {
    let a: Int
    let b: Int
    let rest: Float
    let stiffness: Float
    let isBend: Bool
}

enum SheetMode {
    case resting
    case flipping
    case tearing
    case autoForward
    case autoBack
    case settling
}

struct SheetScript {
    let fromPhi: Float
    let toPhi: Float
    let duration: Float
    var elapsed: Float
}

final class PaperSheet {
    let date: Date
    let isCover: Bool
    var stale: Bool
    var pos: [SIMD3<Float>]
    var prev: [SIMD3<Float>]
    var inv: [Float]
    var pins: [Int]
    var rippedFlags: [Bool] = [false, false]
    var grab: Int?
    var target: SIMD3<Float> = .zero
    var mode: SheetMode = .resting
    var script: SheetScript?
    var phi: Float = 0
    var speed: Float = 0
    var airborne: Bool = false
    var sink: Float = 0
    var sinkTarget: Float = 0

    let front: SCNNode
    let rear: SCNNode
    let frontMaterial: SCNMaterial
    let rearMaterial: SCNMaterial

    private var cons: [PaperConstraint] = []
    private static let triangles: (front: [Int32], rear: [Int32]) = {
        var frontIdx: [Int32] = []
        var rearIdx: [Int32] = []
        let vc = DaypadGeo.vertCols
        for r in 0..<DaypadGeo.rows {
            for c in 0..<DaypadGeo.cols {
                let i0 = Int32(r * vc + c)
                let i1 = i0 + 1
                let i2 = Int32((r + 1) * vc + c)
                let i3 = i2 + 1
                frontIdx.append(contentsOf: [i0, i2, i1, i1, i2, i3])
                rearIdx.append(contentsOf: [i0, i1, i2, i1, i3, i2])
            }
        }
        return (frontIdx, rearIdx)
    }()

    private static let uvSource: SCNGeometrySource = {
        var uvs: [CGPoint] = []
        uvs.reserveCapacity(DaypadGeo.vertCount)
        for r in 0..<DaypadGeo.vertRows {
            let v = CGFloat(r) / CGFloat(DaypadGeo.rows)
            for c in 0..<DaypadGeo.vertCols {
                let u = CGFloat(c) / CGFloat(DaypadGeo.cols)
                uvs.append(CGPoint(x: u, y: v))
            }
        }
        return SCNGeometrySource(textureCoordinates: uvs)
    }()

    init(
        date: Date,
        today: Date,
        agenda: DayAgenda?,
        dark: Bool,
        showAgenda: Bool,
        language: String?,
        stale: Bool,
        cover: Bool
    ) {
        self.date = date
        self.isCover = cover
        self.stale = stale && !cover
        self.pos = [SIMD3<Float>](repeating: .zero, count: DaypadGeo.vertCount)
        self.prev = [SIMD3<Float>](repeating: .zero, count: DaypadGeo.vertCount)
        self.inv = [Float](repeating: 1.0, count: DaypadGeo.vertCount)
        self.pins = DaypadGeo.pinIndices
        self.front = SCNNode()
        self.rear = SCNNode()
        self.frontMaterial = SCNMaterial()
        self.rearMaterial = SCNMaterial()

        frontMaterial.lightingModel = .lambert
        frontMaterial.isDoubleSided = false
        rearMaterial.lightingModel = .lambert
        rearMaterial.isDoubleSided = false

        buildConstraints()
        reprint(today: today, agenda: agenda, dark: dark, showAgenda: showAgenda, language: language)
        layFlat()
    }

    private func buildConstraints() {
        let vc = DaypadGeo.vertCols
        let cw = DaypadGeo.cw
        let ch = DaypadGeo.ch
        let diag = hypot(cw, ch)
        cons.reserveCapacity(DaypadGeo.vertCount * 5)

        for r in 0..<DaypadGeo.vertRows {
            for c in 0..<DaypadGeo.vertCols {
                let i = r * vc + c
                if c + 1 < vc {
                    cons.append(PaperConstraint(a: i, b: i + 1, rest: cw, stiffness: 1.0, isBend: false))
                }
                if r + 1 < DaypadGeo.vertRows {
                    cons.append(PaperConstraint(a: i, b: i + vc, rest: ch, stiffness: 1.0, isBend: false))
                }
                if c + 1 < vc && r + 1 < DaypadGeo.vertRows {
                    cons.append(PaperConstraint(a: i, b: i + vc + 1, rest: diag, stiffness: 0.92, isBend: false))
                    cons.append(PaperConstraint(a: i + 1, b: i + vc, rest: diag, stiffness: 0.92, isBend: false))
                }
                if c + 2 < vc {
                    cons.append(PaperConstraint(a: i, b: i + 2, rest: cw * 2, stiffness: 0.28, isBend: true))
                }
                if r + 2 < DaypadGeo.vertRows {
                    cons.append(PaperConstraint(a: i, b: i + vc * 2, rest: ch * 2, stiffness: 0.26, isBend: true))
                }
            }
        }
    }

    func reprint(today: Date, agenda: DayAgenda?, dark: Bool, showAgenda: Bool, language: String?) {
        let frontImg: CGImage?
        if isCover {
            frontImg = PageRenderer.renderCoverTexture(dark: dark, language: language, ripped: rippedFlags)
        } else {
            frontImg = PageRenderer.renderPageTexture(
                date: date,
                today: today,
                agenda: agenda,
                dark: dark,
                showAgenda: showAgenda,
                language: language,
                ripped: rippedFlags
            )
        }
        let backImg = PageRenderer.renderBackTexture(dark: dark, ripped: rippedFlags)
        frontMaterial.diffuse.contents = frontImg
        rearMaterial.diffuse.contents = backImg
    }

    func pinPoint(x: Float) -> SIMD3<Float> {
        let lift = max(0, min(1, (phi - 20.0) / 90.0))
        let back = max(0, min(1, (phi - 80.0) / 90.0))
        let y = DaypadGeo.topY - DaypadGeo.ch + lift * 12.0 - sink * 4.0
        let z = 1.2 + sin(lift * Float.pi) * 14.0 - back * 10.0
        return SIMD3<Float>(x, y, z)
    }

    func layFlat() {
        let w = Float(DaypadGeo.pageRect.width)
        let h = Float(DaypadGeo.pageRect.height)
        for r in 0..<DaypadGeo.vertRows {
            let py = Float(r) * DaypadGeo.ch
            for c in 0..<DaypadGeo.vertCols {
                let px = Float(c) * DaypadGeo.cw
                var x = px
                var y = py
                var z: Float = 0.6

                if stale {
                    let d = (px - w) * 0.7071 + (py - h) * 0.7071 + 62.0
                    if d > 0 {
                        let angle = d / 30.0
                        let shift = (sin(angle) * 30.0 - d) * 0.7071
                        x = px + shift
                        y = py + shift
                        z = (1.0 - cos(angle)) * 30.0 + 0.6
                    }
                }
                let idx = r * DaypadGeo.vertCols + c
                pos[idx] = SIMD3<Float>(DaypadGeo.x0 + x, DaypadGeo.topY - y, z)
            }
        }
        prev = pos
        phi = 0
        rebuild()
    }

    func setStraight(phi newPhi: Float) {
        phi = newPhi
        let rad = newPhi * Float.pi / 180.0
        let s = sin(rad)
        let c = cos(rad)
        let p0 = pinPoint(x: 0)
        for row in 0..<DaypadGeo.vertRows {
            let dy = DaypadGeo.ch * Float(row - 1)
            for col in 0..<DaypadGeo.vertCols {
                let x = DaypadGeo.x0 + DaypadGeo.cw * Float(col)
                let idx = row * DaypadGeo.vertCols + col
                pos[idx] = SIMD3<Float>(x, p0.y - c * dy, p0.z + s * dy)
            }
        }
        prev = pos
        rebuild()
    }

    func take(nearest point: SIMD3<Float>, minRow: Int = 3) -> Int {
        var bestIdx = minRow * DaypadGeo.vertCols + DaypadGeo.vertCols / 2
        var bestDist = Float.greatestFiniteMagnitude
        for r in minRow..<DaypadGeo.vertRows {
            for c in 0..<DaypadGeo.vertCols {
                let idx = r * DaypadGeo.vertCols + c
                let d = simd_distance_squared(pos[idx], point)
                if d < bestDist {
                    bestDist = d
                    bestIdx = idx
                }
            }
        }
        grab = bestIdx
        target = pos[bestIdx]
        return bestIdx
    }

    func rip(pin: Int) -> Bool {
        guard let posInPins = pins.firstIndex(of: pin) else { return false }
        pins.remove(at: posInPins)
        for (i, orig) in DaypadGeo.pinIndices.enumerated() {
            rippedFlags[i] = !pins.contains(orig)
        }
        return true
    }

    func advance(_ dt: Float) {
        if sink != sinkTarget {
            let delta = dt / 0.32
            if sink < sinkTarget { sink = min(sinkTarget, sink + delta) }
            else { sink = max(sinkTarget, sink - delta) }
        }
        if airborne {
            stepAir(dt)
        } else {
            step(dt)
        }
    }

    private func updatePhi() {
        let bottomCenter = DaypadGeo.rows * DaypadGeo.vertCols + DaypadGeo.cols / 2
        let topCenter = DaypadGeo.pinRow * DaypadGeo.vertCols + DaypadGeo.cols / 2
        let v = pos[bottomCenter] - pos[topCenter]
        let deg = atan2f(v.z, -v.y) * 180.0 / Float.pi
        phi = max(0, min(220, deg < -30 ? deg + 360 : deg))
    }

    private func step(_ dt: Float) {
        updatePhi()

        if var s = script, let g = grab {
            s.elapsed = min(s.duration, s.elapsed + dt)
            let u = s.duration > 0 ? s.elapsed / s.duration : 1
            let smooth = u * u * (3 - 2 * u)
            let angle = (s.fromPhi + (s.toPhi - s.fromPhi) * smooth) * Float.pi / 180.0
            let row = g / DaypadGeo.vertCols
            let col = g % DaypadGeo.vertCols
            let x = DaypadGeo.x0 + DaypadGeo.cw * Float(col)
            let anchor = pinPoint(x: x)
            let dist = DaypadGeo.ch * Float(row - 1)
            target = SIMD3<Float>(x, anchor.y - cos(angle) * dist, anchor.z + sin(angle) * dist)
            script = s
        }

        let gravity = SIMD3<Float>(0, -1400, 0)
        let damping: Float = 0.94
        var maxMove: Float = 0

        for i in 0..<pos.count {
            if let g = grab, i == g {
                prev[i] = pos[i]
                pos[i] = target
                continue
            }
            if pins.contains(i) {
                let col = i % DaypadGeo.vertCols
                let x = DaypadGeo.x0 + DaypadGeo.cw * Float(col)
                let p = pinPoint(x: x)
                prev[i] = p
                pos[i] = p
                continue
            }
            let vel = (pos[i] - prev[i]) * damping
            maxMove = max(maxMove, simd_length(vel))
            prev[i] = pos[i]
            pos[i] += vel + gravity * (dt * dt)
        }
        speed = dt > 0 ? maxMove / dt : 0

        solve(iterations: 6, collisions: true)
    }

    private func stepAir(_ dt: Float) {
        var center = SIMD3<Float>.zero
        for p in pos { center += p }
        center /= Float(pos.count)

        let vc = DaypadGeo.vertCols
        var nextPos = pos
        var maxMove: Float = 0

        for r in 0..<DaypadGeo.vertRows {
            let rUp = max(0, r - 1)
            let rDn = min(DaypadGeo.rows, r + 1)
            for c in 0..<vc {
                let idx = r * vc + c
                if let g = grab, idx == g {
                    nextPos[idx] = target
                    continue
                }
                let cL = max(0, c - 1)
                let cR = min(DaypadGeo.cols, c + 1)
                let tx = pos[r * vc + cR] - pos[r * vc + cL]
                let ty = pos[rDn * vc + c] - pos[rUp * vc + c]
                var n = simd_cross(tx, ty)
                let nLen = simd_length(n)
                n = nLen > 0.0001 ? n / nLen : SIMD3<Float>(0, 0, 1)

                let disp = pos[idx] - prev[idx]
                maxMove = max(maxMove, simd_length(disp))
                let vel = disp / max(0.0001, dt)

                let vn = simd_dot(vel, n)
                let vt = vel - n * vn
                let vtLen = simd_length(vt)
                var liftScale: Float = 1.0
                if vtLen > 1.0 {
                    let align = simd_dot(pos[idx] - center, vt / vtLen) / 180.0
                    liftScale = 1.0 + max(-1.0, min(1.0, align)) * 0.75
                }
                let dragN = n * (vn * 5.5 * liftScale)
                let dragT = vt * 0.55
                let accel = SIMD3<Float>(
                    -dragN.x - dragT.x,
                    -1400.0 - dragN.y - dragT.y,
                    -dragN.z - dragT.z - pos[idx].z * 3.0
                )
                nextPos[idx] = pos[idx] + disp + accel * (dt * dt)
            }
        }
        prev = pos
        pos = nextPos
        speed = dt > 0 ? maxMove / dt : 0
        solve(iterations: 5, collisions: false)
    }

    private func solve(iterations: Int, collisions: Bool) {
        for _ in 0..<iterations {
            for c in cons {
                let aPinned = pins.contains(c.a) || grab == c.a
                let bPinned = pins.contains(c.b) || grab == c.b
                let wa: Float = aPinned ? 0 : inv[c.a]
                let wb: Float = bPinned ? 0 : inv[c.b]
                let wSum = wa + wb
                if wSum == 0 { continue }

                let delta = pos[c.b] - pos[c.a]
                let dist = simd_length(delta)
                if dist < 0.0001 { continue }
                if c.isBend && dist >= c.rest { continue }

                let corr = ((dist - c.rest) / dist) * c.stiffness / wSum
                let offset = delta * corr
                if wa > 0 { pos[c.a] += offset * wa }
                if wb > 0 { pos[c.b] -= offset * wb }
            }
            if collisions { collide() }
        }
    }

    private func collide() {
        let boardTop = DaypadGeo.boardTopY
        for i in 0..<pos.count {
            if pins.contains(i) || grab == i { continue }
            if pos[i].y < boardTop {
                if phi <= 90 {
                    if pos[i].z < 0.6 { pos[i].z = 0.6 }
                } else if phi >= 175 {
                    if pos[i].z > -12.0 { pos[i].z = -12.0 }
                }
            }
        }
    }

    func rebuild() {
        let vc = DaypadGeo.vertCols
        var normals = [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 1), count: pos.count)
        for r in 0..<DaypadGeo.vertRows {
            let rUp = max(0, r - 1)
            let rDn = min(DaypadGeo.rows, r + 1)
            for c in 0..<vc {
                let cL = max(0, c - 1)
                let cR = min(DaypadGeo.cols, c + 1)
                let dx = pos[r * vc + cR] - pos[r * vc + cL]
                let dy = pos[rUp * vc + c] - pos[rDn * vc + c]
                let n = simd_cross(dx, dy)
                let len = simd_length(n)
                normals[r * vc + c] = len > 0.0001 ? n / len : SIMD3<Float>(0, 0, 1)
            }
        }
        let rearNormals = normals.map { -$0 }

        let vSrc = SCNGeometrySource(vertices: pos.map { SCNVector3($0.x, $0.y, $0.z) })
        let fNSrc = SCNGeometrySource(normals: normals.map { SCNVector3($0.x, $0.y, $0.z) })
        let rNSrc = SCNGeometrySource(normals: rearNormals.map { SCNVector3($0.x, $0.y, $0.z) })

        let fElem = SCNGeometryElement(indices: Self.triangles.front, primitiveType: .triangles)
        let rElem = SCNGeometryElement(indices: Self.triangles.rear, primitiveType: .triangles)

        let fGeo = SCNGeometry(sources: [vSrc, fNSrc, Self.uvSource], elements: [fElem])
        fGeo.materials = [frontMaterial]
        front.geometry = fGeo

        let rGeo = SCNGeometry(sources: [vSrc, rNSrc, Self.uvSource], elements: [rElem])
        rGeo.materials = [rearMaterial]
        rear.geometry = rGeo
    }
}

enum TearEvent {
    case none
    case firstRip
    case detached(PaperSheet)
}

@MainActor
final class FlightController {
    let scene = SCNScene()
    let cameraNode = SCNNode()
    private var overlay: NSWindow?
    private var flying: [(sheet: PaperSheet, container: SCNNode, age: Float)] = []
    private var timer: Timer?

    init() {
        let cam = SCNCamera()
        cam.zNear = 10
        cam.zFar = 8000
        cam.usesOrthographicProjection = true
        cam.orthographicScale = 500
        cameraNode.camera = cam
        cameraNode.position = SCNVector3(0, 0, 2200)
        scene.rootNode.addChildNode(cameraNode)
        PaperScene.addLighting(to: scene)
    }

    func launch(sheet: PaperSheet, fromWindow window: NSWindow, scale: CGFloat, level: NSWindow.Level) {
        let screen = window.screen ?? NSScreen.main
        guard let screen else { return }
        let frame = screen.frame

        ensureOverlay(frame: frame, level: level)
        if let cam = cameraNode.camera {
            cam.usesOrthographicProjection = true
            cam.orthographicScale = frame.height / 2.0
        }
        cameraNode.position = SCNVector3(frame.width / 2.0, -frame.height / 2.0, 2200)

        let padOriginX = Float(window.frame.minX - frame.minX)
        let padOriginY = Float(frame.maxY - window.frame.maxY)

        let container = SCNNode()
        container.simdPosition = SIMD3<Float>(padOriginX, -padOriginY, 0)
        container.simdScale = SIMD3<Float>(Float(scale), Float(scale), Float(scale))
        sheet.front.removeFromParentNode()
        sheet.rear.removeFromParentNode()
        sheet.grab = nil
        sheet.pins = []
        sheet.airborne = true

        let sideSign: Float = Bool.random() ? 1.0 : -1.0
        for i in 0..<sheet.pos.count {
            let impulse = SIMD3<Float>(sideSign * Float.random(in: 0.4...1.3), Float.random(in: -0.6...0.4), Float.random(in: -0.8...0.8))
            sheet.prev[i] = sheet.pos[i] - impulse
        }

        container.addChildNode(sheet.front)
        container.addChildNode(sheet.rear)
        scene.rootNode.addChildNode(container)
        flying.append((sheet: sheet, container: container, age: 0))

        overlay?.orderFrontRegardless()
        startTimerIfNeeded()
    }

    private func ensureOverlay(frame: CGRect, level: NSWindow.Level) {
        if overlay == nil {
            let win = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            win.isOpaque = false
            win.backgroundColor = .clear
            win.hasShadow = false
            win.ignoresMouseEvents = true
            win.isReleasedWhenClosed = false
            win.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]

            let scnView = SCNView(frame: CGRect(origin: .zero, size: frame.size))
            scnView.scene = scene
            scnView.pointOfView = cameraNode
            scnView.backgroundColor = .clear
            scnView.antialiasingMode = .multisampling2X
            scnView.autoenablesDefaultLighting = false
            scnView.rendersContinuously = false
            scnView.autoresizingMask = [.width, .height]
            win.contentView = scnView
            overlay = win
        }
        overlay?.setFrame(frame, display: false)
        overlay?.level = level
    }

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        for i in 0..<flying.count {
            flying[i].sheet.advance(1.0 / 120.0)
            flying[i].sheet.advance(1.0 / 120.0)
            flying[i].sheet.rebuild()
            flying[i].age += 1.0 / 60.0
        }
        flying.removeAll { item in
            if item.age > 3.6 {
                item.container.removeFromParentNode()
                return true
            }
            return false
        }
        if flying.isEmpty {
            timer?.invalidate()
            timer = nil
            overlay?.orderOut(nil)
        }
    }

    func teardown() {
        timer?.invalidate()
        timer = nil
        for item in flying { item.container.removeFromParentNode() }
        flying.removeAll()
        overlay?.orderOut(nil)
        overlay = nil
    }
}

@MainActor
final class PaperScene {
    let scene = SCNScene()
    let cameraNode = SCNNode()

    var date: Date
    var today: Date
    var dark: Bool
    var showAgenda: Bool
    var language: String?
    var agendaProvider: ((Date) -> DayAgenda?)?
    var onDateChange: ((Date) -> Void)?
    var onTurn: (() -> Void)?
    var onLand: (() -> Void)?
    var onCoverGone: (() -> Void)?

    private(set) var top: PaperSheet
    private let baseNode = SCNNode()
    private let baseMaterial = SCNMaterial()
    private var incoming: PaperSheet?
    private var leaving: [PaperSheet] = []
    private var timer: Timer?
    private var grabOffset: SIMD3<Float> = .zero
    private let cal = Calendar.current

    init(
        date: Date,
        today: Date,
        dark: Bool,
        showAgenda: Bool,
        language: String?,
        cover: Bool,
        agendaProvider: ((Date) -> DayAgenda?)?
    ) {
        self.date = date
        self.today = today
        self.dark = dark
        self.showAgenda = showAgenda
        self.language = language
        self.agendaProvider = agendaProvider

        let cam = SCNCamera()
        cam.usesOrthographicProjection = true
        cam.orthographicScale = Double(DaypadGeo.canvasHeight / 2.0)
        cam.zNear = 10
        cam.zFar = 5000
        cameraNode.camera = cam
        cameraNode.position = SCNVector3(
            Double(DaypadGeo.canvasWidth / 2.0),
            -Double(DaypadGeo.canvasHeight / 2.0),
            Double(DaypadGeo.camera.z)
        )
        scene.rootNode.addChildNode(cameraNode)

        Self.addLighting(to: scene)

        let plane = SCNPlane(width: DaypadGeo.pageRect.width, height: DaypadGeo.pageRect.height)
        baseMaterial.lightingModel = .lambert
        plane.materials = [baseMaterial]
        baseNode.geometry = plane
        baseNode.position = SCNVector3(
            Double(DaypadGeo.pageRect.midX),
            -Double(DaypadGeo.pageRect.midY),
            -0.4
        )
        scene.rootNode.addChildNode(baseNode)

        let isStale = cal.startOfDay(for: date) < cal.startOfDay(for: today)
        self.top = PaperSheet(
            date: date,
            today: today,
            agenda: agendaProvider?(date),
            dark: dark,
            showAgenda: showAgenda,
            language: language,
            stale: isStale,
            cover: cover
        )
        addRings()
        attach(top)
        refreshBaseTexture()
    }

    static func addLighting(to scene: SCNScene) {
        let ambient = SCNNode()
        let ambLight = SCNLight()
        ambLight.type = .ambient
        ambLight.intensity = 680
        ambLight.color = NSColor(srgbRed: 1.0, green: 0.98, blue: 0.95, alpha: 1)
        ambient.light = ambLight
        scene.rootNode.addChildNode(ambient)

        let sun = SCNNode()
        let dirLight = SCNLight()
        dirLight.type = .directional
        dirLight.intensity = 520
        dirLight.color = NSColor(srgbRed: 1.0, green: 0.99, blue: 0.97, alpha: 1)
        sun.light = dirLight
        sun.position = SCNVector3(180, 260, 1200)
        sun.look(at: SCNVector3(188, -234, 0))
        scene.rootNode.addChildNode(sun)
    }

    private func addRings() {
        let brass = SCNMaterial()
        brass.lightingModel = .blinn
        brass.diffuse.contents = NSColor(srgbRed: 0.80, green: 0.63, blue: 0.27, alpha: 1.0)
        brass.specular.contents = NSColor(srgbRed: 1.0, green: 0.95, blue: 0.75, alpha: 1.0)
        brass.shininess = 0.35
        brass.emission.contents = NSColor(srgbRed: 0.16, green: 0.11, blue: 0.03, alpha: 1.0)

        let r = CGFloat(DaypadGeo.ringRadius)
        let pipe = CGFloat(DaypadGeo.ringPipeRadius)
        for hx in DaypadGeo.holeXs {
            let torus = SCNTorus(ringRadius: r, pipeRadius: pipe)
            torus.ringSegmentCount = 72
            torus.pipeSegmentCount = 24
            torus.materials = [brass]
            let node = SCNNode(geometry: torus)
            node.position = SCNVector3(
                Double(DaypadGeo.pageRect.minX + hx),
                Double(DaypadGeo.ringCenterY),
                4.0
            )
            node.eulerAngles = SCNVector3(0, 0, Double.pi / 2.0)
            scene.rootNode.addChildNode(node)
        }
    }

    private func attach(_ sheet: PaperSheet) {
        scene.rootNode.addChildNode(sheet.front)
        scene.rootNode.addChildNode(sheet.rear)
    }

    private func detach(_ sheet: PaperSheet) {
        sheet.front.removeFromParentNode()
        sheet.rear.removeFromParentNode()
    }

    private var underDate: Date {
        if top.isCover { return date }
        return cal.date(byAdding: .day, value: 1, to: date) ?? date
    }

    private func refreshBaseTexture() {
        let nextDate = underDate
        baseMaterial.diffuse.contents = PageRenderer.renderPageTexture(
            date: nextDate,
            today: today,
            agenda: agendaProvider?(nextDate),
            dark: dark,
            showAgenda: showAgenda,
            language: language
        )
    }

    func repaint() {
        top.reprint(today: today, agenda: agendaProvider?(top.date), dark: dark, showAgenda: showAgenda, language: language)
        refreshBaseTexture()
    }

    func showCover() {
        detach(top)
        top = PaperSheet(
            date: date,
            today: today,
            agenda: agendaProvider?(date),
            dark: dark,
            showAgenda: showAgenda,
            language: language,
            stale: false,
            cover: true
        )
        attach(top)
        refreshBaseTexture()
    }

    func beginFlip(at point: CGPoint) {
        let pt3 = SIMD3<Float>(Float(point.x), -Float(point.y), 1.0)
        let idx = top.take(nearest: pt3, minRow: 4)
        grabOffset = top.pos[idx] - pt3
        top.mode = .flipping
        top.script = nil
        runTimer()
    }

    func dragFlip(to point: CGPoint) {
        guard let g = top.grab else { return }
        let row = g / DaypadGeo.vertCols
        let col = g % DaypadGeo.vertCols
        let x = DaypadGeo.x0 + DaypadGeo.cw * Float(col)
        let anchor = top.pinPoint(x: x)
        let radius = max(12.0, DaypadGeo.ch * Float(row - 1))
        let dy = Float(point.y) - (-anchor.y)
        let clamped = max(-radius, min(radius, dy))
        let ratio = max(-1.0, min(1.0, clamped / radius))
        let phiRad = acos(ratio)
        top.target = SIMD3<Float>(
            x,
            anchor.y - cos(phiRad) * radius,
            anchor.z + sin(phiRad) * radius
        )
    }

    func endFlip(upwardSpeed: CGFloat) {
        if top.phi > 86.0 || (top.phi > 30.0 && upwardSpeed > 600.0) {
            commitForward()
        } else {
            top.grab = nil
            top.script = nil
            top.mode = .settling
            runTimer()
        }
    }

    func beginBack() {
        guard incoming == nil else { return }
        let prevDate = cal.date(byAdding: .day, value: -1, to: date) ?? date
        let sheet = PaperSheet(
            date: prevDate,
            today: today,
            agenda: agendaProvider?(prevDate),
            dark: dark,
            showAgenda: showAgenda,
            language: language,
            stale: false,
            cover: false
        )
        sheet.setStraight(phi: 195)
        let idx = DaypadGeo.rows * DaypadGeo.vertCols + DaypadGeo.cols / 2
        sheet.grab = idx
        sheet.mode = .flipping
        attach(sheet)
        incoming = sheet
        runTimer()
    }

    func dragBack(to point: CGPoint) {
        guard let sheet = incoming else { return }
        let frac = max(0, min(1, Float(point.y - DaypadGeo.pageRect.minY) / Float(DaypadGeo.pageRect.height)))
        let angle = (195.0 * (1.0 - frac)) * Float.pi / 180.0
        let x = DaypadGeo.x0 + DaypadGeo.cw * Float(DaypadGeo.cols / 2)
        let anchor = sheet.pinPoint(x: x)
        let radius = DaypadGeo.ch * Float(DaypadGeo.rows - 1)
        sheet.target = SIMD3<Float>(x, anchor.y - cos(angle) * radius, anchor.z + sin(angle) * radius)
    }

    func endBack() {
        guard let sheet = incoming else { return }
        if sheet.phi < 120.0 {
            sheet.grab = nil
            sheet.script = SheetScript(fromPhi: sheet.phi, toPhi: 0, duration: 0.24, elapsed: 0)
            sheet.grab = DaypadGeo.rows * DaypadGeo.vertCols + DaypadGeo.cols / 2
            sheet.mode = .autoBack
        } else {
            detach(sheet)
            incoming = nil
        }
        runTimer()
    }

    func beginTear(at point: CGPoint, pullRight: Bool) {
        let pt3 = SIMD3<Float>(Float(point.x), -Float(point.y), 1.0)
        let idx = top.take(nearest: pt3, minRow: 4)
        grabOffset = top.pos[idx] - pt3
        top.mode = .tearing
        top.script = nil
        _ = pullRight
        runTimer()
    }

    func dragTear(to point: CGPoint, pulled: CGFloat, pullRight: Bool) -> TearEvent {
        let pt3 = SIMD3<Float>(Float(point.x), -Float(point.y), 6.0)
        top.target = pt3 + grabOffset

        if top.pins.count == 2 && pulled > 46.0 {
            let firstPin = pullRight ? DaypadGeo.pinIndices[0] : DaypadGeo.pinIndices[1]
            if top.rip(pin: firstPin) {
                top.reprint(today: today, agenda: agendaProvider?(top.date), dark: dark, showAgenda: showAgenda, language: language)
                return .firstRip
            }
        } else if top.pins.count == 1 && pulled > 130.0 {
            let lastPin = top.pins[0]
            _ = top.rip(pin: lastPin)
            top.reprint(today: today, agenda: agendaProvider?(top.date), dark: dark, showAgenda: showAgenda, language: language)
            let torn = top
            replaceTopAfterRemoval()
            return .detached(torn)
        }
        return .none
    }

    func endTear() {
        top.grab = nil
        top.mode = .settling
        runTimer()
    }

    func turn(delta: Int) {
        if delta > 0 {
            commitForward()
        } else if delta < 0 {
            let prevDate = cal.date(byAdding: .day, value: -1, to: date) ?? date
            let sheet = PaperSheet(
                date: prevDate,
                today: today,
                agenda: agendaProvider?(prevDate),
                dark: dark,
                showAgenda: showAgenda,
                language: language,
                stale: false,
                cover: false
            )
            sheet.setStraight(phi: 190)
            sheet.grab = DaypadGeo.rows * DaypadGeo.vertCols + DaypadGeo.cols / 2
            sheet.script = SheetScript(fromPhi: 190, toPhi: 0, duration: 0.30, elapsed: 0)
            sheet.mode = .autoBack
            attach(sheet)
            incoming = sheet
            onTurn?()
            runTimer()
        }
    }

    func tearImmediately() -> PaperSheet {
        for pin in DaypadGeo.pinIndices { _ = top.rip(pin: pin) }
        top.reprint(today: today, agenda: agendaProvider?(top.date), dark: dark, showAgenda: showAgenda, language: language)
        let torn = top
        replaceTopAfterRemoval()
        return torn
    }

    func jump(to targetDate: Date) {
        let wasCover = top.isCover
        detach(top)
        date = targetDate
        let isStale = cal.startOfDay(for: date) < cal.startOfDay(for: today)
        top = PaperSheet(
            date: date,
            today: today,
            agenda: agendaProvider?(date),
            dark: dark,
            showAgenda: showAgenda,
            language: language,
            stale: isStale,
            cover: false
        )
        attach(top)
        refreshBaseTexture()
        if wasCover { onCoverGone?() }
        onDateChange?(date)
    }

    func riffle(to targetDate: Date) {
        if cal.isDate(date, inSameDayAs: targetDate) && !top.isCover { return }
        onTurn?()
        jump(to: targetDate)
        onLand?()
    }

    private func commitForward() {
        let leavingSheet = top
        leavingSheet.grab = DaypadGeo.rows * DaypadGeo.vertCols + DaypadGeo.cols / 2
        leavingSheet.script = SheetScript(fromPhi: leavingSheet.phi, toPhi: 205, duration: 0.28, elapsed: 0)
        leavingSheet.mode = .autoForward
        leaving.append(leavingSheet)

        let wasCover = leavingSheet.isCover
        if !wasCover {
            date = cal.date(byAdding: .day, value: 1, to: date) ?? date
        }
        let isStale = cal.startOfDay(for: date) < cal.startOfDay(for: today)
        top = PaperSheet(
            date: date,
            today: today,
            agenda: agendaProvider?(date),
            dark: dark,
            showAgenda: showAgenda,
            language: language,
            stale: isStale,
            cover: false
        )
        attach(top)
        refreshBaseTexture()
        onTurn?()
        if wasCover { onCoverGone?() }
        onDateChange?(date)
        runTimer()
    }

    private func replaceTopAfterRemoval() {
        let wasCover = top.isCover
        if !wasCover {
            date = cal.date(byAdding: .day, value: 1, to: date) ?? date
        }
        let isStale = cal.startOfDay(for: date) < cal.startOfDay(for: today)
        top = PaperSheet(
            date: date,
            today: today,
            agenda: agendaProvider?(date),
            dark: dark,
            showAgenda: showAgenda,
            language: language,
            stale: isStale,
            cover: false
        )
        attach(top)
        refreshBaseTexture()
        if wasCover { onCoverGone?() }
        onDateChange?(date)
    }

    private func runTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        var active = false

        if top.mode != .resting {
            top.advance(1.0 / 120.0)
            top.advance(1.0 / 120.0)
            top.rebuild()
            if top.mode == .settling && top.speed < 2.0 && top.pins.count == 2 {
                top.layFlat()
                top.mode = .resting
            } else {
                active = true
            }
        }

        if let inc = incoming {
            inc.advance(1.0 / 120.0)
            inc.advance(1.0 / 120.0)
            inc.rebuild()
            if inc.mode == .autoBack, let s = inc.script, s.elapsed >= s.duration {
                detach(top)
                date = inc.date
                inc.grab = nil
                inc.script = nil
                inc.layFlat()
                inc.mode = .resting
                top = inc
                incoming = nil
                refreshBaseTexture()
                onLand?()
                onDateChange?(date)
            } else {
                active = true
            }
        }

        leaving.removeAll { sheet in
            sheet.advance(1.0 / 120.0)
            sheet.advance(1.0 / 120.0)
            sheet.rebuild()
            if let s = sheet.script, s.elapsed >= s.duration {
                detach(sheet)
                onLand?()
                return true
            }
            active = true
            return false
        }

        if !active {
            timer?.invalidate()
            timer = nil
        }
    }

    func teardown() {
        timer?.invalidate()
        timer = nil
    }
}
