import Foundation

public struct SongEntry: Identifiable, Equatable, Sendable {
    public var id: String { song.id }
    public let song: DanceSong
    public let folderURL: URL?
    public let isBuiltIn: Bool

    public var audioURL: URL? {
        guard let folderURL else { return nil }
        let m4a = folderURL.appendingPathComponent("audio.m4a")
        if FileManager.default.fileExists(atPath: m4a.path) { return m4a }
        let mp4 = folderURL.appendingPathComponent("video.mp4")
        return FileManager.default.fileExists(atPath: mp4.path) ? mp4 : nil
    }

    public var videoURL: URL? {
        guard let folderURL else { return nil }
        let mp4 = folderURL.appendingPathComponent("video.mp4")
        return FileManager.default.fileExists(atPath: mp4.path) ? mp4 : nil
    }

    public var coverURL: URL? {
        guard let folderURL else { return nil }
        let png = folderURL.appendingPathComponent("cover.png")
        return FileManager.default.fileExists(atPath: png.path) ? png : nil
    }

    public init(song: DanceSong, folderURL: URL?, isBuiltIn: Bool = false) {
        self.song = song
        self.folderURL = folderURL
        self.isBuiltIn = isBuiltIn
    }
}

public enum SongLibrary {
    public static var appSupportFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Friday Dance", isDirectory: true)
    }

    public static var defaultSongsFolder: URL {
        appSupportFolder.appendingPathComponent("songs", isDirectory: true)
    }

    public static var lastResultURL: URL {
        appSupportFolder.appendingPathComponent("last-result.json")
    }

    public static func loadAll(from root: URL = defaultSongsFolder) -> [SongEntry] {
        var entries: [SongEntry] = []
        if let subdirs = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) {
            let decoder = JSONDecoder()
            for dir in subdirs {
                let jsonURL = dir.appendingPathComponent("song.json")
                guard let data = try? Data(contentsOf: jsonURL),
                      let song = try? decoder.decode(DanceSong.self, from: data) else { continue }
                entries.append(SongEntry(song: song, folderURL: dir, isBuiltIn: false))
            }
        }
        entries.sort { a, b in
            let aFri = a.song.title.lowercased().contains("friday")
            let bFri = b.song.title.lowercased().contains("friday")
            if aFri != bFri { return aFri }
            return a.song.title.localizedCaseInsensitiveCompare(b.song.title) == .orderedAscending
        }
        entries.append(SongEntry(song: builtInWarmupSong(), folderURL: nil, isBuiltIn: true))
        return entries
    }

    public static func builtInWarmupSong() -> DanceSong {
        let bpm = 122.0
        let duration = 48.0
        let fps = 15.0
        let normalizer = BodyNormalizer(visibilityThreshold: 0.1)
        var frames: [DanceFrame] = []
        let totalFrames = Int(duration * fps)

        for i in 0...totalFrames {
            let t = Double(i) / fps
            let beat = t * (bpm / 60.0)
            let phase = beat * .pi
            let phrase = Int(beat / 8.0) % 4

            let bounce = sin(phase * 2.0) * 0.04
            let hipSway = sin(phase) * 0.06
            let lArmUp: Double
            let rArmUp: Double
            let lArmOut: Double
            let rArmOut: Double

            switch phrase {
            case 0:
                lArmUp = 0.25 + sin(phase) * 0.25
                rArmUp = 0.25 - sin(phase) * 0.25
                lArmOut = 0.24
                rArmOut = 0.24
            case 1:
                lArmUp = 0.55 + cos(phase) * 0.15
                rArmUp = 0.55 + cos(phase) * 0.15
                lArmOut = 0.16 + sin(phase) * 0.08
                rArmOut = 0.16 - sin(phase) * 0.08
            case 2:
                lArmUp = 0.15 + sin(phase * 2) * 0.30
                rArmUp = 0.58
                lArmOut = 0.28
                rArmOut = 0.12
            default:
                lArmUp = 0.62
                rArmUp = 0.62
                lArmOut = 0.26
                rArmOut = 0.26
            }

            let stepL = max(0, sin(phase)) * 0.07
            let stepR = max(0, -sin(phase)) * 0.07

            let pose3D = Pose3D(joints: [
                .nose: Joint3D(x: Float(hipSway * 0.5), y: Float(0.66 + bounce), z: 0.04),
                .leftShoulder: Joint3D(x: Float(0.19 + hipSway * 0.4), y: Float(0.45 + bounce), z: 0),
                .rightShoulder: Joint3D(x: Float(-0.19 + hipSway * 0.4), y: Float(0.45 + bounce), z: 0),
                .leftElbow: Joint3D(x: Float(0.36 + lArmOut * 0.4), y: Float(0.34 + lArmUp * 0.38), z: Float(0.08 * sin(phase))),
                .rightElbow: Joint3D(x: Float(-0.36 - rArmOut * 0.4), y: Float(0.34 + rArmUp * 0.38), z: Float(-0.08 * sin(phase))),
                .leftWrist: Joint3D(x: Float(0.46 + lArmOut * 0.6), y: Float(0.28 + lArmUp * 0.65), z: Float(0.16 * cos(phase))),
                .rightWrist: Joint3D(x: Float(-0.46 - rArmOut * 0.6), y: Float(0.28 + rArmUp * 0.65), z: Float(0.16 * sin(phase))),
                .leftHip: Joint3D(x: Float(0.11 + hipSway), y: Float(0.0 + bounce), z: 0),
                .rightHip: Joint3D(x: Float(-0.11 + hipSway), y: Float(0.0 + bounce), z: 0),
                .leftKnee: Joint3D(x: Float(0.13 + hipSway * 0.6), y: Float(-0.42 + stepL), z: Float(0.08 + stepL)),
                .rightKnee: Joint3D(x: Float(-0.13 + hipSway * 0.6), y: Float(-0.42 + stepR), z: Float(0.08 + stepR)),
                .leftAnkle: Joint3D(x: Float(0.14), y: Float(-0.84 + stepL * 1.4), z: 0),
                .rightAnkle: Joint3D(x: Float(-0.14), y: Float(-0.84 + stepR * 1.4), z: 0),
            ])

            var rawJoints: [JointName: Joint2D] = [:]
            for (k, v) in pose3D.joints {
                rawJoints[k] = Joint2D(x: 0.5 + Double(v.x) * 0.35, y: 0.52 - Double(v.y) * 0.42, visibility: 0.98)
            }
            let raw = Pose2D(joints: rawJoints)
            let norm = normalizer.normalize(raw)
            frames.append(DanceFrame(time: t, normalized2D: norm, raw2D: raw, pose3D: pose3D))
        }

        let goldMoves = [15.7, 31.5, 43.2]
        let pictos = SongImporter.generatePictograms(frames: frames, bpm: bpm, goldMoves: goldMoves)
        return DanceSong(
            id: "friday-neon-warmup",
            title: "Friday Neon Warmup (Built-in)",
            artist: "FRIDAY Synth Groove",
            bpm: bpm,
            duration: duration,
            fps: fps,
            referenceAspect: 16.0 / 9.0,
            frames: frames,
            goldMoveTimes: goldMoves,
            pictograms: pictos,
            lyrics: Array(FridayLyrics.dopamineReEdit.prefix(11))
        )
    }
}
