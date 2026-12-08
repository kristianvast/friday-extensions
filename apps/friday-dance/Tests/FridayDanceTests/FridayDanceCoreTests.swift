import CoreGraphics
import Foundation
import FridayDanceCore
import ImageIO
import XCTest

final class FridayDanceCoreTests: XCTestCase {
    private func sampleStandingPose(armsUp: Bool = false, aspectScaleX: Double = 1.0) -> Pose2D {
        let wristY = armsUp ? 0.14 : 0.48
        let elbowY = armsUp ? 0.24 : 0.40
        let raw: [JointName: (Double, Double)] = [
            .nose: (0.50, 0.22),
            .leftShoulder: (0.56, 0.32),
            .rightShoulder: (0.44, 0.32),
            .leftElbow: (0.62, elbowY),
            .rightElbow: (0.38, elbowY),
            .leftWrist: (0.66, wristY),
            .rightWrist: (0.34, wristY),
            .leftHip: (0.54, 0.54),
            .rightHip: (0.46, 0.54),
            .leftKnee: (0.55, 0.72),
            .rightKnee: (0.45, 0.72),
            .leftAnkle: (0.55, 0.90),
            .rightAnkle: (0.45, 0.90),
        ]
        var joints: [JointName: Joint2D] = [:]
        for (name, pt) in raw {
            let x = 0.5 + (pt.0 - 0.5) * aspectScaleX
            joints[name] = Joint2D(x: x, y: pt.1, visibility: 0.95)
        }
        return Pose2D(joints: joints)
    }

    func testNormalizerAndAspectPrescale() {
        let normalizer = BodyNormalizer(visibilityThreshold: 0.3)
        let refVertical = sampleStandingPose(armsUp: true, aspectScaleX: 1.0 / (9.0 / 16.0))
        let liveHorizontal = sampleStandingPose(armsUp: true, aspectScaleX: 1.0 / (16.0 / 9.0))

        let k = BodyNormalizer.compareSpacePrescale(refAspect: 9.0 / 16.0, liveAspect: 16.0 / 9.0)
        XCTAssertGreaterThan(k, 3.0)

        let refNorm = normalizer.normalize(refVertical)
        let livePrescaled = BodyNormalizer.toCompareSpace(liveHorizontal, factor: k)
        let liveNorm = normalizer.normalize(livePrescaled)

        let cmp = PoseComparator(angleWeight: 0.3, smoothFactor: 0)
        let result = cmp.compare(player: liveNorm, reference: refNorm)
        XCTAssertTrue(result.tracking)
        XCTAssertNotNil(result.error)
        XCTAssertLessThan(result.error ?? 1.0, 0.05)
    }

    func testNormalizerDoesNotExplodeOnSideProfile() {
        let normalizer = BodyNormalizer(visibilityThreshold: 0.2)
        // Side-profile dancer where left/right shoulders nearly overlap horizontally
        let side = Pose2D(joints: [
            .nose: Joint2D(x: 0.50, y: 0.22, visibility: 0.9),
            .leftShoulder: Joint2D(x: 0.501, y: 0.34, visibility: 0.95),
            .rightShoulder: Joint2D(x: 0.500, y: 0.34, visibility: 0.95),
            .leftHip: Joint2D(x: 0.501, y: 0.54, visibility: 0.95),
            .rightHip: Joint2D(x: 0.500, y: 0.54, visibility: 0.95),
            .leftAnkle: Joint2D(x: 0.51, y: 0.88, visibility: 0.9),
        ])
        let norm = normalizer.normalize(side)
        XCTAssertFalse(norm.isEmpty)
        XCTAssertGreaterThan(norm[.nose]?.y ?? -99, 0.5)
        XCTAssertLessThan(norm[.nose]?.y ?? 99, 4.0)
        XCTAssertLessThan(norm[.leftAnkle]?.y ?? 99, -0.5)
        XCTAssertGreaterThan(norm[.leftAnkle]?.y ?? -99, -4.0)
    }

    func testComparatorDistinguishesDifferentPoses() {
        let normalizer = BodyNormalizer(visibilityThreshold: 0.3)
        let armsUp = normalizer.normalize(sampleStandingPose(armsUp: true))
        let armsDown = normalizer.normalize(sampleStandingPose(armsUp: false))

        let cmp = PoseComparator(angleWeight: 0.3, smoothFactor: 0)
        let same = cmp.compare(player: armsUp, reference: armsUp)
        XCTAssertLessThan(same.error ?? 1.0, 0.001)

        cmp.reset()
        let diff = cmp.compare(player: armsDown, reference: armsUp)
        XCTAssertGreaterThan(diff.error ?? 0.0, 0.35)
    }

    func testDanceScorerGoldMoveAndRanks() {
        let scorer = DanceScorer(difficulty: .medium, totalBeats: 100)
        var state = PlayerScoreState(id: 0, name: "Player 1")

        let r1 = scorer.evaluate(state: &state, error: 0.12, at: 20.0, goldMoveIndex: 0)
        XCTAssertEqual(r1, .yeah)
        XCTAssertEqual(state.yeahCount, 1)
        XCTAssertGreaterThanOrEqual(state.score, 1200)

        let r2 = scorer.evaluate(state: &state, error: 0.12, at: 20.3, goldMoveIndex: 0)
        XCTAssertEqual(r2, .perfect)
        XCTAssertEqual(state.yeahCount, 1)

        let rMiss = scorer.evaluate(state: &state, error: 0.90, at: 21.0, goldMoveIndex: nil)
        XCTAssertEqual(rMiss, .miss)
        XCTAssertEqual(state.combo, 0)

        XCTAssertEqual(StarRank.from(score: 11_200).title, "SUPERSTAR")
        XCTAssertEqual(StarRank.from(score: 12_400).title, "MEGASTAR")
        XCTAssertEqual(StarRank.from(score: 6_500).stars, 3)
    }

    func testSongSynchronizerLookupAndLyrics() {
        let song = SongLibrary.builtInWarmupSong()
        let sync = SongSynchronizer(song: song)

        let f = sync.frame(at: 12.34)
        XCTAssertNotNil(f)
        XCTAssertLessThan(abs((f?.time ?? 0) - 12.34), 0.1)

        let pose3D = sync.coachPose3D(at: 12.34)
        XCTAssertFalse(pose3D.isEmpty)
        XCTAssertNotNil(pose3D[.rightWrist])

        let lyric = sync.activeLyric(at: 6.0)
        XCTAssertNotNil(lyric.current)
        XCTAssertTrue(lyric.current?.text.contains("Friday") == true)

        let pictos = sync.upcomingPictograms(at: 10.0, window: 6.0)
        XCTAssertFalse(pictos.isEmpty)
    }

    func testMultiPlayerSlotPersistence() {
        let tracker = PlayerSlotTracker(maxPlayers: 4)
        let p = sampleStandingPose()

        let frame1 = [
            DetectedPerson(bbox: BoundingBox(x: 0.10, y: 0.15, width: 0.18, height: 0.72), confidence: 0.9, pose2D: p),
            DetectedPerson(bbox: BoundingBox(x: 0.42, y: 0.15, width: 0.18, height: 0.72), confidence: 0.9, pose2D: p),
            DetectedPerson(bbox: BoundingBox(x: 0.72, y: 0.15, width: 0.18, height: 0.72), confidence: 0.9, pose2D: p),
        ]
        let t1 = tracker.update(detections: frame1, referenceAspect: 16.0 / 9.0, liveAspect: 16.0 / 9.0, timestamp: 1.0)
        XCTAssertEqual(t1.count, 3)
        XCTAssertEqual(t1.map(\.id), [0, 1, 2])

        let frame2 = [
            DetectedPerson(bbox: BoundingBox(x: 0.74, y: 0.15, width: 0.18, height: 0.72), confidence: 0.9, pose2D: p),
            DetectedPerson(bbox: BoundingBox(x: 0.12, y: 0.15, width: 0.18, height: 0.72), confidence: 0.9, pose2D: p),
            DetectedPerson(bbox: BoundingBox(x: 0.40, y: 0.15, width: 0.18, height: 0.72), confidence: 0.9, pose2D: p),
        ]
        let t2 = tracker.update(detections: frame2, referenceAspect: 16.0 / 9.0, liveAspect: 16.0 / 9.0, timestamp: 1.1)
        XCTAssertEqual(t2.count, 3)
        XCTAssertLessThan(t2[0].bbox.centerX, 0.30)
        XCTAssertGreaterThan(t2[2].bbox.centerX, 0.70)
    }

    func testYoloCoreMLInferenceOnRealDanceFrame() throws {
        guard let modelURL = YoloPoseDetector.locateDefaultModel() else {
            throw XCTSkip("yolo11n-pose model not present")
        }
        let samplePath = "/var/folders/x8/7wh9r8wx4_q47yf73zz25ht00000gn/T/tmp.mFI9ZtOYsj/friday_frame25.png"
        guard FileManager.default.fileExists(atPath: samplePath),
              let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: samplePath) as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw XCTSkip("Sample dance frame not present")
        }

        let detector = try YoloPoseDetector(modelURL: modelURL)
        let pipeline = MultiPerson3DPosePipeline(yolo: detector)
        let people = pipeline.detect(cgImage: cg, maxPlayers: 4, mirror: false, enableVision3D: true)

        XCTAssertGreaterThanOrEqual(people.count, 1)
        let dancer = people[0]
        let visibleCount = dancer.pose2D.joints.values.filter { $0.visibility >= 0.35 }.count
        XCTAssertGreaterThanOrEqual(visibleCount, 10)
        XCTAssertNotNil(dancer.pose3D)
        XCTAssertFalse(dancer.pose3D?.isEmpty ?? true)
    }
}
