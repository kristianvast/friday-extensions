import AppKit
import AVFoundation
import Combine
import FridayDanceCore
import SceneKit
import SwiftUI

public enum DanceScreen: Equatable {
    case songSelect
    case countdown(Int)
    case playing
    case results
}

public struct RatingPopup: Identifiable, Equatable {
    public let id = UUID()
    public let playerIndex: Int
    public let rating: MoveRating
    public let createdAt: TimeInterval
}

public struct PlayerTrackBadge: Equatable, Sendable {
    public let isActive: Bool
    public let usedTrue3D: Bool
}

@MainActor
public final class PictogramClock: ObservableObject {
    @Published public var time: Double = 0
}

private final class CameraGate: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    private var refAspect: Double = 16.0 / 9.0

    func tryAcquire() -> (acquired: Bool, refAspect: Double) {
        lock.lock()
        defer { lock.unlock() }
        if busy { return (false, refAspect) }
        busy = true
        return (true, refAspect)
    }

    func release() {
        lock.lock()
        busy = false
        lock.unlock()
    }

    func setRefAspect(_ aspect: Double) {
        lock.lock()
        refAspect = aspect
        lock.unlock()
    }
}

@MainActor
public final class DanceGameController: ObservableObject {
    @Published public var screen: DanceScreen = .songSelect
    @Published public var songs: [SongEntry] = []
    @Published public var selectedSong: SongEntry?
    @Published public var playerCount: Int = 2
    @Published public var difficulty: DifficultyPreset = .medium
    @Published public var isPaused: Bool = false
    @Published public var showWebcamPiP: Bool = true
    @Published public var hasVideoBackdrop: Bool = false
    @Published public var activeVideoPlayer: AVPlayer?
    @Published public var hudTimeText: String = "0:00"
    @Published public var currentLyricText: String = "Get ready to dance!"
    @Published public var nextLyricText: String = ""
    @Published public var upcomingPictograms: [PictogramCue] = []
    @Published public var playerScores: [PlayerScoreState] = []
    @Published public var playerTrackBadges: [Int: PlayerTrackBadge] = [:]
    @Published public var activePopups: [RatingPopup] = []
    @Published public var goldMoveBannerActive: Bool = false
    @Published public var cameraAuthorized: Bool = false
    @Published public var cameraActive: Bool = false
    @Published public var demoMirrorMode: Bool = false
    @Published public var youtubeURLInput: String = ""
    @Published public var isImporting: Bool = false
    @Published public var importProgress: Double = 0
    @Published public var importStatus: String = ""
    @Published public var errorMessage: String?

    public let pictogramClock = PictogramClock()
    public private(set) var songTime: Double = 0
    private var latestTrackedPlayers: [TrackedPlayer] = []
    private var lastHUDClockSecond: Int = -1
    private var lastPictoTick: CFTimeInterval = 0
    private var lastPictoIDs: [Double] = []

    public let stageScene: DanceStageScene
    public let audioPlayer = DanceAudioPlayer()
    public let pipeline: MultiPerson3DPosePipeline
    public let importer: SongImporter
    public let webcam = WebcamCapture()

    private var synchronizer: SongSynchronizer?
    private var scorer = DanceScorer()
    private var comparators: [PoseComparator] = []
    private let slotTracker = PlayerSlotTracker(maxPlayers: 4)
    private var gameLoopTimer: Timer?
    private var lastFrameTick: CFTimeInterval = 0
    private var lastBeatEvaluated: Int = -1
    private let cameraGate = CameraGate()
    private var goldBannerTimer: Timer?

    public init(songsRoot: URL = SongLibrary.defaultSongsFolder) {
        let yolo = YoloPoseDetector.locateDefaultModel().flatMap { try? YoloPoseDetector(modelURL: $0) }
        self.pipeline = MultiPerson3DPosePipeline(yolo: yolo)
        self.importer = SongImporter(pipeline: pipeline)
        self.stageScene = DanceStageScene(playerCount: 2)
        self.cameraAuthorized = WebcamCapture.authorizationStatus() == .authorized
        reloadSongs(from: songsRoot)
        setupWebcamHandler()
    }

    public func reloadSongs(from root: URL = SongLibrary.defaultSongsFolder) {
        songs = SongLibrary.loadAll(from: root)
        if selectedSong == nil || !songs.contains(where: { $0.id == selectedSong?.id }) {
            selectedSong = songs.first
        }
    }

    private func setupWebcamHandler() {
        let gate = cameraGate
        let pipe = pipeline
        let tracker = slotTracker
        webcam.onPixelBuffer = { [weak self] pixelBuffer in
            let state = gate.tryAcquire()
            guard state.acquired else { return }

            let maxP = tracker.maxPlayers
            let liveAspect = Double(CVPixelBufferGetWidth(pixelBuffer)) / max(1.0, Double(CVPixelBufferGetHeight(pixelBuffer)))
            let detections = pipe.detect(
                pixelBuffer: pixelBuffer,
                maxPlayers: maxP,
                mirror: true,
                enableVision3D: false
            )
            let now = CACurrentMediaTime()
            let tracked = tracker.update(
                detections: detections,
                referenceAspect: state.refAspect,
                liveAspect: liveAspect,
                timestamp: now
            )

            DispatchQueue.main.async { [weak self] in
                if let self, !self.demoMirrorMode {
                    self.latestTrackedPlayers = tracked
                    var badges: [Int: PlayerTrackBadge] = [:]
                    for p in tracked {
                        badges[p.id] = PlayerTrackBadge(isActive: p.isActive, usedTrue3D: p.usedTrue3D)
                    }
                    if badges != self.playerTrackBadges {
                        self.playerTrackBadges = badges
                    }
                }
                gate.release()
            }
        }
    }

    public func requestCameraAndStart() {
        Task {
            let granted = await WebcamCapture.requestAccess()
            cameraAuthorized = granted
            if granted {
                cameraActive = webcam.start()
            }
        }
    }

    public func startSong(_ entry: SongEntry? = nil) {
        let target = entry ?? selectedSong ?? songs.first
        guard let target else { return }
        selectedSong = target
        synchronizer = SongSynchronizer(song: target.song)
        cameraGate.setRefAspect(target.song.referenceAspect)
        let hasVideo = target.videoURL != nil
        hasVideoBackdrop = hasVideo
        stageScene.setVideoBackdropMode(hasVideo)
        stageScene.configurePlayers(count: playerCount)
        slotTracker.configure(maxPlayers: playerCount)
        slotTracker.reset()

        let totalBeats = max(40, Int(target.song.duration * target.song.bpm / 60.0))
        scorer = DanceScorer(difficulty: difficulty, totalBeats: totalBeats)
        comparators = (0..<playerCount).map { _ in
            PoseComparator(angleWeight: difficulty.angleWeight)
        }
        playerScores = (0..<playerCount).map { i in
            PlayerScoreState(id: i, name: DancerStyle.player(i).displayName)
        }
        activePopups = []
        goldMoveBannerActive = false
        songTime = 0
        pictogramClock.time = 0
        hudTimeText = "0:00"
        currentLyricText = "Get ready to dance!"
        nextLyricText = ""
        upcomingPictograms = []
        lastHUDClockSecond = -1
        lastPictoTick = 0
        lastPictoIDs = []
        latestTrackedPlayers = []
        playerTrackBadges = [:]
        lastBeatEvaluated = -1
        isPaused = false
        errorMessage = nil

        requestCameraAndStart()

        screen = .countdown(3)
        Task {
            for count in [3, 2, 1] {
                if case .countdown = screen {
                    screen = .countdown(count)
                    try? await Task.sleep(nanoseconds: 850_000_000)
                } else {
                    return
                }
            }
            if case .countdown = screen {
                beginPlayback(entry: target)
            }
        }
    }

    private func beginPlayback(entry: SongEntry) {
        screen = .playing
        let mediaURL = entry.videoURL ?? entry.audioURL
        audioPlayer.start(url: mediaURL, bpm: entry.song.bpm)
        activeVideoPlayer = entry.videoURL != nil ? audioPlayer.playerForVideo : nil
        lastFrameTick = CACurrentMediaTime()
        gameLoopTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tickFrame()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        gameLoopTimer = timer
    }

    public func togglePause() {
        guard screen == .playing else { return }
        isPaused.toggle()
        if isPaused {
            audioPlayer.pause()
        } else {
            lastFrameTick = CACurrentMediaTime()
            audioPlayer.resume()
        }
    }

    public func stopToSongSelect() {
        gameLoopTimer?.invalidate()
        gameLoopTimer = nil
        audioPlayer.stop()
        activeVideoPlayer = nil
        webcam.stop()
        cameraActive = false
        goldMoveBannerActive = false
        screen = .songSelect
    }

    private func tickFrame() {
        guard screen == .playing, !isPaused, let sync = synchronizer else { return }
        let now = CACurrentMediaTime()
        let dt = Float(min(0.05, max(0.004, now - lastFrameTick)))
        lastFrameTick = now

        let currentT = audioPlayer.currentTime()
        songTime = currentT

        if currentT >= sync.song.duration - 0.15 {
            finishSong()
            return
        }

        let coachPose = sync.coachPose3D(at: currentT)
        let activePlayers = demoMirrorMode ? simulatedPlayers(coachPose: coachPose, time: currentT) : latestTrackedPlayers
        if demoMirrorMode {
            latestTrackedPlayers = activePlayers
            var badges: [Int: PlayerTrackBadge] = [:]
            for p in activePlayers {
                badges[p.id] = PlayerTrackBadge(isActive: p.isActive, usedTrue3D: p.usedTrue3D)
            }
            if badges != playerTrackBadges {
                playerTrackBadges = badges
            }
        }

        let leaderIndex = playerScores.max(by: { $0.score < $1.score }).flatMap { $0.score > 0 ? $0.id : nil }
        stageScene.update(
            songTime: currentT,
            bpm: sync.song.bpm,
            dt: dt,
            coachPose: coachPose,
            players: activePlayers,
            leaderIndex: leaderIndex
        )

        updateHUDIfNeeded(time: currentT, now: now, sync: sync)

        let beatDuration = 60.0 / max(60.0, sync.song.bpm)
        let beatIndex = Int(currentT / beatDuration)
        if beatIndex > lastBeatEvaluated && currentT > 2.5 {
            lastBeatEvaluated = beatIndex
            evaluateBeat(at: currentT, sync: sync, activePlayers: activePlayers)
        }

        if !activePopups.isEmpty && activePopups.contains(where: { now - $0.createdAt > 0.95 }) {
            activePopups.removeAll { now - $0.createdAt > 0.95 }
        }
    }

    private func updateHUDIfNeeded(time currentT: Double, now: CFTimeInterval, sync: SongSynchronizer) {
        let sec = max(0, Int(currentT))
        if sec != lastHUDClockSecond {
            lastHUDClockSecond = sec
            hudTimeText = String(format: "%d:%02d", sec / 60, sec % 60)
        }

        let lyricInfo = sync.activeLyric(at: currentT)
        let curLyric = lyricInfo.current?.text ?? "Get ready to dance!"
        let nxtLyric = lyricInfo.next?.text ?? ""
        if curLyric != currentLyricText { currentLyricText = curLyric }
        if nxtLyric != nextLyricText { nextLyricText = nxtLyric }

        if now - lastPictoTick >= 0.05 {
            lastPictoTick = now
            pictogramClock.time = currentT
            let cues = sync.upcomingPictograms(at: currentT, window: 5.5)
            let ids = cues.map(\.id)
            if ids != lastPictoIDs {
                lastPictoIDs = ids
                upcomingPictograms = cues
            }
        }
    }

    private func evaluateBeat(at time: Double, sync: SongSynchronizer, activePlayers: [TrackedPlayer]) {
        guard let refFrame = sync.frame(at: time), !refFrame.normalized2D.isEmpty else { return }
        let goldIdx = sync.activeGoldMoveIndex(at: time)
        let now = CACurrentMediaTime()
        var triggeredGold = false

        for i in 0..<playerScores.count {
            guard let player = activePlayers.first(where: { $0.id == i && $0.isActive }) else { continue }
            let cmp = comparators[i].compare(player: player.normalizedPose2D, reference: refFrame.normalized2D)
            guard cmp.tracking else { continue }

            let rating = scorer.evaluate(state: &playerScores[i], error: cmp.error, at: time, goldMoveIndex: goldIdx)
            activePopups.append(RatingPopup(playerIndex: i, rating: rating, createdAt: now))
            if rating == .yeah {
                triggeredGold = true
                stageScene.triggerPlayerBurst(playerIndex: i, strength: 1.4)
            } else if rating == .perfect {
                stageScene.triggerPlayerBurst(playerIndex: i, strength: 0.9)
            } else if rating == .superMove {
                stageScene.triggerPlayerBurst(playerIndex: i, strength: 0.5)
            }
        }

        if triggeredGold {
            showGoldBanner()
            stageScene.triggerGoldMoveCelebration()
        }
    }

    private func showGoldBanner() {
        goldMoveBannerActive = true
        goldBannerTimer?.invalidate()
        goldBannerTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.goldMoveBannerActive = false
            }
        }
    }

    public func finishSong() {
        gameLoopTimer?.invalidate()
        gameLoopTimer = nil
        audioPlayer.stop()
        activeVideoPlayer = nil
        webcam.stop()
        cameraActive = false
        goldMoveBannerActive = false
        saveLastResult()
        screen = .results
    }

    private func saveLastResult() {
        guard let song = selectedSong?.song else { return }
        let sorted = playerScores.sorted { $0.score > $1.score }
        let payload: [String: Any] = [
            "timestamp": Date().timeIntervalSince1970,
            "songTitle": song.title,
            "artist": song.artist,
            "players": sorted.map { p in
                [
                    "name": p.name,
                    "score": p.score,
                    "rank": p.starRank.title,
                    "stars": p.starRank.stars,
                    "accuracy": p.accuracyPercent,
                    "maxCombo": p.maxCombo,
                ]
            },
        ]
        try? FileManager.default.createDirectory(at: SongLibrary.appSupportFolder, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted]) {
            try? data.write(to: SongLibrary.lastResultURL, options: .atomic)
        }
    }

    public func importYouTubeURL(_ url: String? = nil) {
        let raw = (url ?? youtubeURLInput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        isImporting = true
        importProgress = 0.05
        importStatus = "Starting YouTube import..."
        errorMessage = nil

        Task { [weak self] in
            guard let self else { return }
            do {
                let (song, _) = try await self.importer.importFromYouTube(
                    urlString: raw,
                    progress: { [weak self] frac, msg in
                        Task { @MainActor [weak self] in
                            self?.importProgress = frac
                            self?.importStatus = msg
                        }
                    }
                )
                self.reloadSongs()
                if let entry = self.songs.first(where: { $0.id == song.id }) {
                    self.selectedSong = entry
                }
                self.youtubeURLInput = ""
                self.isImporting = false
                self.importStatus = "Imported \(song.title)"
            } catch {
                self.isImporting = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    public func importVideoFile(_ fileURL: URL) {
        isImporting = true
        importProgress = 0.05
        importStatus = "Importing \(fileURL.lastPathComponent)..."
        errorMessage = nil

        let title = fileURL.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
        Task { [weak self] in
            guard let self else { return }
            do {
                let (song, _) = try await self.importer.importLocalVideo(
                    videoURL: fileURL,
                    title: title,
                    artist: "Local Routine",
                    progress: { [weak self] frac, msg in
                        Task { @MainActor [weak self] in
                            self?.importProgress = frac
                            self?.importStatus = msg
                        }
                    }
                )
                self.reloadSongs()
                if let entry = self.songs.first(where: { $0.id == song.id }) {
                    self.selectedSong = entry
                }
                self.isImporting = false
                self.importStatus = "Imported \(song.title)"
            } catch {
                self.isImporting = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    public func handleIncomingURL(_ url: URL) {
        guard url.scheme == "friday-dance" else { return }
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let query = Dictionary(uniqueKeysWithValues: (comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        if let playersStr = query["players"], let count = Int(playersStr) {
            playerCount = max(1, min(4, count))
        }
        switch url.host {
        case "play":
            reloadSongs()
            if let q = query["song"]?.lowercased(), !q.isEmpty,
               let match = songs.first(where: { $0.song.title.lowercased().contains(q) || $0.id.contains(q) }) {
                startSong(match)
            } else {
                startSong(selectedSong ?? songs.first)
            }
        case "import":
            if let targetURL = query["url"], !targetURL.isEmpty {
                importYouTubeURL(targetURL)
            } else if let path = query["file"], !path.isEmpty {
                importVideoFile(URL(fileURLWithPath: path))
            }
        default:
            reloadSongs()
        }
    }

    private func simulatedPlayers(coachPose: Pose3D, time: Double) -> [TrackedPlayer] {
        (0..<playerCount).map { i in
            let jitter = Float(sin(time * 2.2 + Double(i) * 1.4)) * 0.05
            var joints: [JointName: Joint3D] = [:]
            for (k, v) in coachPose.joints {
                joints[k] = Joint3D(x: v.x + jitter * 0.5, y: v.y + jitter * 0.4, z: v.z, confidence: v.confidence)
            }
            let p3 = Pose3D(joints: joints)
            let refNorm = synchronizer?.frame(at: time)?.normalized2D ?? Pose2D()
            return TrackedPlayer(
                id: i,
                name: "Player \(i + 1)",
                bbox: BoundingBox(x: Double(i) * 0.22 + 0.08, y: 0.12, width: 0.20, height: 0.78),
                rawPose2D: refNorm,
                normalizedPose2D: refNorm,
                pose3D: p3,
                usedTrue3D: true,
                isActive: true,
                lastSeen: time
            )
        }
    }

    public func configureQASnapshot(
        screen targetScreen: DanceScreen,
        players: Int,
        time: Double,
        goldActive: Bool
    ) {
        playerCount = players
        if let entry = selectedSong ?? songs.first {
            selectedSong = entry
            let hasVideo = entry.videoURL != nil
            hasVideoBackdrop = hasVideo
            stageScene.setVideoBackdropMode(hasVideo)
            stageScene.configurePlayers(count: players)
            synchronizer = SongSynchronizer(song: entry.song)
            songTime = time
            pictogramClock.time = time
            let sec = max(0, Int(time))
            hudTimeText = String(format: "%d:%02d", sec / 60, sec % 60)
            let lyricInfo = synchronizer!.activeLyric(at: time)
            currentLyricText = lyricInfo.current?.text ?? "Get ready to dance!"
            nextLyricText = lyricInfo.next?.text ?? ""
            upcomingPictograms = synchronizer!.upcomingPictograms(at: time, window: 5.5)
            let coachPose = synchronizer!.coachPose3D(at: time)
            let sim = simulatedPlayers(coachPose: coachPose, time: time)
            latestTrackedPlayers = sim
            var badges: [Int: PlayerTrackBadge] = [:]
            for p in sim { badges[p.id] = PlayerTrackBadge(isActive: p.isActive, usedTrue3D: p.usedTrue3D) }
            playerTrackBadges = badges
            let scores = [12_480, 11_320, 9_840, 8_690]
            let ratings: [MoveRating] = goldActive ? [.yeah, .yeah, .perfect, .superMove] : [.perfect, .superMove, .perfect, .good]
            let now = CACurrentMediaTime()
            playerScores = (0..<players).map { i in
                var st = PlayerScoreState(id: i, name: DancerStyle.player(i).displayName)
                st.score = scores[i % scores.count]
                st.combo = 18 - i * 3
                st.maxCombo = 24 - i * 4
                st.yeahCount = 3 - min(2, i)
                st.perfectCount = 46 - i * 6
                st.superCount = 18 + i * 2
                st.goodCount = 8 + i * 3
                st.okCount = 3 + i
                st.missCount = 1 + i
                st.lastRating = ratings[i % ratings.count]
                st.lastRatingTimestamp = time
                return st
            }
            activePopups = (0..<players).map { i in
                RatingPopup(playerIndex: i, rating: ratings[i % ratings.count], createdAt: now)
            }
            goldMoveBannerActive = goldActive
            for _ in 0..<8 {
                stageScene.update(songTime: time, bpm: entry.song.bpm, dt: 0.16, coachPose: coachPose, players: sim, leaderIndex: 0)
            }
            if goldActive {
                stageScene.triggerGoldMoveCelebration()
            }
        }
        screen = targetScreen
    }
}
