import Foundation

public enum MoveRating: String, Codable, CaseIterable, Sendable {
    case yeah = "YEAH!"
    case perfect = "PERFECT"
    case superMove = "SUPER"
    case good = "GOOD"
    case ok = "OK"
    case miss = "X"
}

public enum DifficultyPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case easy = "Easy"
    case medium = "Medium"
    case hard = "Hard"

    public var id: String { rawValue }

    public var thresholds: (perfect: Double, superMove: Double, good: Double, ok: Double) {
        switch self {
        case .easy: return (0.24, 0.36, 0.50, 0.66)
        case .medium: return (0.16, 0.28, 0.42, 0.56)
        case .hard: return (0.09, 0.18, 0.28, 0.40)
        }
    }

    public var angleWeight: Double {
        switch self {
        case .easy: return 0.15
        case .medium: return 0.25
        case .hard: return 0.35
        }
    }
}

public struct StarRank: Equatable, Sendable {
    public let stars: Int
    public let isSuperstar: Bool
    public let isMegastar: Bool
    public let starProgress: Double

    public var title: String {
        if isMegastar { return "MEGASTAR" }
        if isSuperstar { return "SUPERSTAR" }
        return "\(stars) STAR\(stars == 1 ? "" : "S")"
    }

    public static func from(score: Int) -> StarRank {
        let s = max(0, min(13_333, score))
        let starThresholds = [2000, 4000, 6000, 8000, 10000]
        var count = 0
        for t in starThresholds where s >= t { count += 1 }
        let progress: Double
        if s >= 12000 {
            progress = 1.0
        } else if s >= 10000 {
            progress = Double(s - 10000) / 2000.0
        } else {
            progress = Double(s % 2000) / 2000.0
        }
        return StarRank(
            stars: count,
            isSuperstar: s >= 11000,
            isMegastar: s >= 12000,
            starProgress: progress
        )
    }
}

public struct PlayerScoreState: Identifiable, Equatable, Sendable {
    public let id: Int
    public var name: String
    public var score: Int = 0
    public var combo: Int = 0
    public var maxCombo: Int = 0
    public var lastRating: MoveRating? = nil
    public var lastRatingTimestamp: TimeInterval = 0
    public var yeahCount: Int = 0
    public var perfectCount: Int = 0
    public var superCount: Int = 0
    public var goodCount: Int = 0
    public var okCount: Int = 0
    public var missCount: Int = 0
    public var claimedGoldMoves: Set<Int> = []

    public init(id: Int, name: String) {
        self.id = id
        self.name = name
    }

    public var starRank: StarRank { StarRank.from(score: score) }

    public var accuracyPercent: Int {
        let total = yeahCount + perfectCount + superCount + goodCount + okCount + missCount
        guard total > 0 else { return 0 }
        let weighted = Double(yeahCount + perfectCount) * 1.0
            + Double(superCount) * 0.8
            + Double(goodCount) * 0.6
            + Double(okCount) * 0.35
        return Int((weighted / Double(total) * 100.0).rounded())
    }
}

public struct DanceScorer: Sendable {
    public let difficulty: DifficultyPreset
    public let totalBeats: Int

    public init(difficulty: DifficultyPreset = .medium, totalBeats: Int = 180) {
        self.difficulty = difficulty
        self.totalBeats = max(20, totalBeats)
    }

    public func rate(error: Double?, isGoldMove: Bool = false) -> MoveRating {
        guard let error else { return .miss }
        let t = difficulty.thresholds
        if isGoldMove && error <= t.superMove { return .yeah }
        if error <= t.perfect { return .perfect }
        if error <= t.superMove { return .superMove }
        if error <= t.good { return .good }
        if error <= t.ok { return .ok }
        return .miss
    }

    public func evaluate(
        state: inout PlayerScoreState,
        error: Double?,
        at time: TimeInterval,
        goldMoveIndex: Int?
    ) -> MoveRating {
        let canClaimGold = goldMoveIndex.map { !state.claimedGoldMoves.contains($0) } ?? false
        let rating = rate(error: error, isGoldMove: canClaimGold)
        let basePerBeat = 11_500.0 / Double(totalBeats)

        let gained: Int
        switch rating {
        case .yeah:
            if let idx = goldMoveIndex { state.claimedGoldMoves.insert(idx) }
            state.yeahCount += 1
            state.combo += 1
            gained = 1200
        case .perfect:
            state.perfectCount += 1
            state.combo += 1
            gained = Int((basePerBeat * 1.15).rounded())
        case .superMove:
            state.superCount += 1
            state.combo += 1
            gained = Int((basePerBeat * 0.88).rounded())
        case .good:
            state.goodCount += 1
            state.combo += 1
            gained = Int((basePerBeat * 0.62).rounded())
        case .ok:
            state.okCount += 1
            state.combo = 0
            gained = Int((basePerBeat * 0.35).rounded())
        case .miss:
            state.missCount += 1
            state.combo = 0
            gained = 0
        }

        let comboBonus = min(15, state.combo / 5) * 4
        state.maxCombo = max(state.maxCombo, state.combo)
        state.score = min(13_333, state.score + gained + (gained > 0 ? comboBonus : 0))
        state.lastRating = rating
        state.lastRatingTimestamp = time
        return rating
    }
}
