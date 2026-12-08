import Foundation

enum TapLevel: String, Codable, CaseIterable {
    case gentle, medium, strong, jab, mega

    var rank: Int {
        switch self {
        case .gentle: return 0
        case .medium: return 1
        case .strong: return 2
        case .jab: return 3
        case .mega: return 4
        }
    }

    var tuning: TapTuning {
        switch self {
        case .gentle: return TapTuning(lift: 0.055, strike: 0.048, settle: 0.17, swing: 0.08, grow: 0.09, press: 0.92, bounceAt: nil)
        case .medium: return TapTuning(lift: 0.065, strike: 0.052, settle: 0.21, swing: 0.13, grow: 0.14, press: 0.88, bounceAt: nil)
        case .strong: return TapTuning(lift: 0.072, strike: 0.056, settle: 0.25, swing: 0.18, grow: 0.19, press: 0.84, bounceAt: nil)
        case .jab:    return TapTuning(lift: 0.078, strike: 0.060, settle: 0.30, swing: 0.25, grow: 0.25, press: 0.79, bounceAt: 0.42)
        case .mega:   return TapTuning(lift: 0.085, strike: 0.062, settle: 0.36, swing: 0.32, grow: 0.32, press: 0.74, bounceAt: 0.38)
        }
    }

    static func fromRank(_ value: Int) -> TapLevel {
        allCases[max(0, min(allCases.count - 1, value))]
    }
}

struct TapTuning {
    let lift: Double
    let strike: Double
    let settle: Double
    let swing: Double
    let grow: Double
    let press: Double
    let bounceAt: Double?
}

struct TapFlash {
    let x: Double
    let y: Double
    let level: TapLevel
    let startedAt: Double
    let duration: Double
    let seed: Int
}

final class TapPhysics {
    private enum Phase { case idle, lift, strike, settle }

    private var phase: Phase = .idle
    private var level: TapLevel = .gentle
    private var phaseStart: Double = 0
    private var fromSwing: Double = 0
    private var fromScale: Double = 1
    private var queued: [TapLevel] = []
    private var bounceAt: Double?
    private var lastClickAt: Double = -10
    private(set) var streak: Int = 0
    private var gripX: Double = 0
    private var gripInitialized = false
    private var flashCounter = 0

    private(set) var swing: Double = 0
    private(set) var scale: Double = 1
    private(set) var tiltAngle: Double = 0
    private(set) var flashes: [TapFlash] = []

    func triggerClick(at now: Double, x: Double, y: Double, mood: Double, flashesEnabled: Bool, forcedLevel: TapLevel? = nil) -> TapLevel {
        streak = (now - lastClickAt > 0.42) ? 1 : streak + 1
        lastClickAt = now

        let computed: TapLevel
        if let forcedLevel {
            computed = forcedLevel
        } else {
            let moodBoost = mood >= 0.85 ? 2 : (mood >= 0.55 ? 1 : (mood <= 0.15 ? -1 : 0))
            computed = TapLevel.fromRank(min(4, max(0, streak - 1)) + moodBoost)
        }

        advance(to: now)
        switch phase {
        case .idle, .settle:
            start(computed, at: now)
        case .lift:
            enterStrike(at: now)
            queued.append(computed)
        case .strike:
            queued.append(computed)
        }

        if flashesEnabled && (computed.rank >= 1 || mood >= 0.65) {
            flashCounter += 1
            flashes.append(TapFlash(x: x, y: y, level: computed, startedAt: now, duration: 0.24 + Double(computed.rank) * 0.04, seed: flashCounter))
            if flashes.count > 12 { flashes.removeFirst(flashes.count - 12) }
        }
        return computed
    }

    func step(now: Double, dt: Double, cursorX: Double, cursorY: Double, screenWidth: Double, mood: Double) {
        let clampedDt = min(max(dt, 0), 1.0 / 30.0)
        let targetGrip = min(max(cursorX + 0.18 * screenWidth, 0.08 * screenWidth), 1.05 * screenWidth)
        if !gripInitialized {
            gripX = targetGrip
            gripInitialized = true
        }
        let alpha = 1.0 - exp(-clampedDt / 0.095)
        gripX += (targetGrip - gripX) * alpha
        let rawTilt = atan2(gripX - cursorX, max(160.0, screenWidth * 0.22))
        let limit = 0.55 * (0.6 + mood * 0.9)
        tiltAngle = min(max(rawTilt * 0.65, -limit), limit)

        advance(to: now)
        flashes.removeAll { now - $0.startedAt >= $0.duration }
    }

    func reset() {
        phase = .idle
        queued.removeAll()
        flashes.removeAll()
        swing = 0
        scale = 1
        streak = 0
        bounceAt = nil
    }

    private func start(_ next: TapLevel, at now: Double) {
        level = next
        phase = .lift
        phaseStart = now
        fromSwing = swing
        fromScale = scale
        let t = next.tuning
        bounceAt = t.bounceAt.map { now + $0 * (t.lift + t.strike + t.settle) }
    }

    private func enterStrike(at now: Double) {
        phase = .strike
        phaseStart = now
        fromSwing = swing
        fromScale = scale
    }

    private func advance(to now: Double) {
        while true {
            let t = level.tuning
            switch phase {
            case .idle:
                swing = 0
                scale = 1
                return
            case .lift:
                let p = (now - phaseStart) / t.lift
                if p >= 1 {
                    swing = t.swing
                    scale = 1 + t.grow
                    enterStrike(at: phaseStart + t.lift)
                    continue
                }
                let e = easeOutCubic(max(0, p))
                swing = lerp(fromSwing, t.swing, e)
                scale = lerp(fromScale, 1 + t.grow, e)
                return
            case .strike:
                let p = (now - phaseStart) / t.strike
                if p >= 1 {
                    let end = phaseStart + t.strike
                    swing = -t.swing * 0.35
                    scale = t.press
                    if let next = queued.first {
                        queued.removeFirst()
                        start(next, at: end)
                    } else {
                        phase = .settle
                        phaseStart = end
                        fromSwing = swing
                        fromScale = t.press
                    }
                    continue
                }
                let e = easeInQuad(max(0, p))
                swing = lerp(fromSwing, -t.swing * 0.35, e)
                scale = lerp(fromScale, t.press, e)
                return
            case .settle:
                let p = (now - phaseStart) / t.settle
                if p >= 1 {
                    phase = .idle
                    bounceAt = nil
                    continue
                }
                let e = easeOutCubic(max(0, p))
                swing = lerp(fromSwing, 0, e)
                scale = lerp(fromScale, 1, e) - bounceDip(at: now)
                return
            }
        }
    }

    private func bounceDip(at now: Double) -> Double {
        guard let b = bounceAt else { return 0 }
        let dist = abs(now - b) / 0.045
        return dist < 1 ? 0.08 * (1 - dist * dist) : 0
    }

    private func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
    private func easeOutCubic(_ x: Double) -> Double { 1 - pow(1 - x, 3) }
    private func easeInQuad(_ x: Double) -> Double { x * x }
}
