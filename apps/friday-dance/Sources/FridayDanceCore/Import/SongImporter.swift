import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum SongImporterError: LocalizedError {
    case ytDlpNotFound
    case downloadFailed(String)
    case unreadableVideo
    case noFramesExtracted

    public var errorDescription: String? {
        switch self {
        case .ytDlpNotFound:
            return "Could not find yt-dlp or uvx to download YouTube videos."
        case .downloadFailed(let msg):
            return "Video download failed: \(msg)"
        case .unreadableVideo:
            return "Could not read video tracks from the selected file."
        case .noFramesExtracted:
            return "No dancer poses could be detected in this video."
        }
    }
}

public final class SongImporter: @unchecked Sendable {
    public let pipeline: MultiPerson3DPosePipeline

    public init(pipeline: MultiPerson3DPosePipeline) {
        self.pipeline = pipeline
    }

    public func importFromYouTube(
        urlString: String,
        title: String? = nil,
        artist: String? = nil,
        bpm: Double = 122,
        songsRoot: URL = SongLibrary.defaultSongsFolder,
        progress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> (song: DanceSong, folder: URL) {
        progress(0.05, "Downloading video from YouTube...")
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("friday-dance-dl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let videoOut = tempDir.appendingPathComponent("downloaded.mp4")
        let titleOut = try await downloadYouTubeVideo(urlString: urlString, outputFile: videoOut)

        let resolvedTitle = (title?.isEmpty == false ? title! : titleOut)
        let resolvedArtist = (artist?.isEmpty == false ? artist! : "Imported Routine")

        return try await importLocalVideo(
            videoURL: videoOut,
            title: resolvedTitle,
            artist: resolvedArtist,
            bpm: bpm,
            sourceURL: urlString,
            songsRoot: songsRoot,
            progress: { frac, msg in
                progress(0.20 + frac * 0.80, msg)
            }
        )
    }

    public func importLocalVideo(
        videoURL: URL,
        title: String,
        artist: String,
        bpm: Double = 122,
        sourceURL: String? = nil,
        sampleFPS: Double = 12.0,
        songsRoot: URL = SongLibrary.defaultSongsFolder,
        progress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> (song: DanceSong, folder: URL) {
        let slug = Self.slugify(title)
        let folder = songsRoot.appendingPathComponent(slug)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let storedVideo = folder.appendingPathComponent("video.mp4")
        if FileManager.default.fileExists(atPath: storedVideo.path) {
            try FileManager.default.removeItem(at: storedVideo)
        }
        try FileManager.default.copyItem(at: videoURL, to: storedVideo)

        progress(0.05, "Extracting audio track...")
        let asset = AVURLAsset(url: storedVideo)
        let durationSeconds = try await asset.load(.duration).seconds
        guard durationSeconds > 1.0 else { throw SongImporterError.unreadableVideo }

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let vTrack = videoTracks.first else { throw SongImporterError.unreadableVideo }
        let naturalSize = try await vTrack.load(.naturalSize)
        let transform = try await vTrack.load(.preferredTransform)
        let transformed = naturalSize.applying(transform)
        let refAspect = abs(transformed.width) / max(1.0, abs(transformed.height))

        let audioOut = folder.appendingPathComponent("audio.m4a")
        try? await extractAudio(from: asset, to: audioOut)

        progress(0.12, "Extracting 2D & 3D dancer choreography...")
        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ]
        let trackOutput = AVAssetReaderTrackOutput(track: vTrack, outputSettings: outputSettings)
        trackOutput.alwaysCopiesSampleData = false
        reader.add(trackOutput)
        guard reader.startReading() else { throw SongImporterError.unreadableVideo }

        let ciContext = CIContext(options: [.useSoftwareRenderer: false])
        let normalizer = BodyNormalizer(visibilityThreshold: 0.15)
        let smoother = PoseSmoother(alpha: 0.60)
        let step = 1.0 / max(4.0, sampleFPS)
        var nextSampleTime = 0.0
        var frames: [DanceFrame] = []
        var savedCover = false
        var prevPose3D: Pose3D? = nil

        while let sampleBuffer = trackOutput.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
            if pts < nextSampleTime { continue }
            nextSampleTime = pts + step

            guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { continue }
            let ciImg = CIImage(cvPixelBuffer: pb)
            guard let cgImg = ciContext.createCGImage(ciImg, from: ciImg.extent) else { continue }

            if !savedCover && pts >= min(15.0, durationSeconds * 0.15) {
                Self.savePNG(cgImg, to: folder.appendingPathComponent("cover.png"))
                savedCover = true
            }

            let detected = pipeline.detect(cgImage: cgImg, maxPlayers: 1, mirror: false, enableVision3D: true)
            if let primary = detected.first {
                let raw = smoother.update(primary.pose2D)
                let norm = normalizer.normalize(raw)
                var p3d = primary.pose3D ?? Pose3D.from2DFallback(raw, aspect: refAspect)
                if let prev = prevPose3D {
                    p3d = Pose3D.interpolate(prev, p3d, t: 0.58)
                }
                prevPose3D = p3d
                frames.append(DanceFrame(time: pts, normalized2D: norm, raw2D: raw, pose3D: p3d))
            }

            let frac = min(0.95, 0.12 + 0.80 * (pts / durationSeconds))
            progress(frac, String(format: "Analyzing choreography %.0f%%...", (pts / durationSeconds) * 100))
        }

        if !savedCover {
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            if let cg = try? gen.copyCGImage(at: CMTime(seconds: min(5, durationSeconds * 0.2), preferredTimescale: 600), actualTime: nil) {
                Self.savePNG(cg, to: folder.appendingPathComponent("cover.png"))
            }
        }

        guard !frames.isEmpty else { throw SongImporterError.noFramesExtracted }

        progress(0.95, "Generating Gold Moves & beat pictograms...")
        let goldMoves = Self.detectGoldMoves(frames: frames, duration: durationSeconds)
        let pictograms = Self.generatePictograms(frames: frames, bpm: bpm, goldMoves: goldMoves)
        let lowerTitle = title.lowercased()
        let lyrics = lowerTitle.contains("friday") ? FridayLyrics.dopamineReEdit : []

        let song = DanceSong(
            id: slug,
            title: title,
            artist: artist,
            bpm: bpm,
            duration: durationSeconds,
            fps: sampleFPS,
            referenceAspect: refAspect,
            sourceURL: sourceURL,
            frames: frames,
            goldMoveTimes: goldMoves,
            pictograms: pictograms,
            lyrics: lyrics
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(song)
        try data.write(to: folder.appendingPathComponent("song.json"), options: .atomic)

        progress(1.0, "Ready to dance!")
        return (song, folder)
    }

    private func downloadYouTubeVideo(urlString: String, outputFile: URL) async throws -> String {
        let env = Self.cleanNetworkEnv()
        let (exec, prefixArgs) = try Self.locateYtDlp()

        let titleResult = try await Self.runProcess(
            executable: exec,
            arguments: prefixArgs + ["--get-title", "--no-playlist", urlString],
            environment: env
        )
        let rawTitle = titleResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = rawTitle.isEmpty ? "YouTube Dance" : rawTitle

        let dlResult = try await Self.runProcess(
            executable: exec,
            arguments: prefixArgs + [
                "-f", "bv*[height<=720][ext=mp4]+ba[ext=m4a]/b[height<=720][ext=mp4]/b[ext=mp4]",
                "--merge-output-format", "mp4",
                "--no-playlist",
                "-o", outputFile.path,
                urlString,
            ],
            environment: env
        )
        guard dlResult.status == 0, FileManager.default.fileExists(atPath: outputFile.path) else {
            throw SongImporterError.downloadFailed(dlResult.stderr.isEmpty ? dlResult.stdout : dlResult.stderr)
        }
        return title
    }

    private func extractAudio(from asset: AVURLAsset, to outURL: URL) async throws {
        if FileManager.default.fileExists(atPath: outURL.path) {
            try FileManager.default.removeItem(at: outURL)
        }
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { return }
        exporter.outputURL = outURL
        exporter.outputFileType = .m4a
        await exporter.export()
    }

    public static func detectGoldMoves(frames: [DanceFrame], duration: Double) -> [Double] {
        guard frames.count > 20 else { return [] }
        var energies: [(time: Double, score: Double)] = []
        for i in 1..<frames.count {
            let f = frames[i]
            let prev = frames[i - 1]
            guard f.time > 18.0, f.time < duration - 10.0 else { continue }
            var ext = 0.0
            if let lw = f.normalized2D[.leftWrist], let rw = f.normalized2D[.rightWrist] {
                ext += hypot(lw.x, lw.y) + hypot(rw.x, rw.y)
                if lw.y > 0.45 { ext += 0.8 }
                if rw.y > 0.45 { ext += 0.8 }
            }
            var vel = 0.0
            for j in [JointName.leftWrist, .rightWrist, .leftAnkle, .rightAnkle] {
                if let a = f.normalized2D[j], let b = prev.normalized2D[j] {
                    vel += hypot(a.x - b.x, a.y - b.y)
                }
            }
            energies.append((f.time, ext + vel * 1.4))
        }
        energies.sort { $0.score > $1.score }
        var picked: [Double] = []
        for e in energies {
            if picked.allSatisfy({ abs($0 - e.time) >= 24.0 }) {
                picked.append(e.time)
                if picked.count >= 4 { break }
            }
        }
        return picked.sorted()
    }

    public static func generatePictograms(frames: [DanceFrame], bpm: Double, goldMoves: [Double]) -> [PictogramCue] {
        guard !frames.isEmpty else { return [] }
        let beatInterval = (60.0 / max(60.0, bpm)) * 4.0
        var cues: [PictogramCue] = []
        var t = 4.0
        let lastTime = frames.last?.time ?? 0
        var cursor = 0
        while t < lastTime - 1.5 {
            while cursor + 1 < frames.count && frames[cursor].time < t {
                cursor += 1
            }
            let windowEnd = min(frames.count - 1, cursor + 10)
            let windowStart = max(0, cursor - 6)
            let best = (windowStart...windowEnd).map { frames[$0] }.max { a, b in
                let aVis = a.normalized2D.joints.values.filter { $0.visibility >= 0.35 }.count
                let bVis = b.normalized2D.joints.values.filter { $0.visibility >= 0.35 }.count
                return aVis < bVis
            }
            if let frame = best, frame.normalized2D.joints.values.filter({ $0.visibility >= 0.35 }).count >= 8 {
                let isGold = goldMoves.contains { abs($0 - frame.time) <= 1.2 }
                cues.append(PictogramCue(time: frame.time, pose: frame.normalized2D, isGoldMove: isGold, label: isGold ? "GOLD!" : ""))
            }
            t += beatInterval
        }
        for gm in goldMoves {
            if !cues.contains(where: { abs($0.time - gm) < 1.2 }) {
                if let nearest = frames.min(by: { abs($0.time - gm) < abs($1.time - gm) }) {
                    cues.append(PictogramCue(time: nearest.time, pose: nearest.normalized2D, isGoldMove: true, label: "GOLD!"))
                }
            }
        }
        return cues.sorted { $0.time < $1.time }
    }

    public static func slugify(_ text: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let parts = text.lowercased().unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(parts).split(separator: "-").joined(separator: "-")
        return collapsed.isEmpty ? "dance-\(Int(Date().timeIntervalSince1970))" : String(collapsed.prefix(48))
    }

    private static func savePNG(_ image: CGImage, to url: URL) {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }

    private static func locateYtDlp() throws -> (String, [String]) {
        for path in ["/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp"] {
            if FileManager.default.isExecutableFile(atPath: path) {
                return (path, [])
            }
        }
        for uvx in ["/opt/homebrew/bin/uvx", "/usr/local/bin/uvx"] {
            if FileManager.default.isExecutableFile(atPath: uvx) {
                return (uvx, ["yt-dlp"])
            }
        }
        throw SongImporterError.ytDlpNotFound
    }

    private static func cleanNetworkEnv() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "SSL_CERT_FILE")
        env.removeValue(forKey: "SSL_CERT_DIR")
        let extraPaths = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["PATH"] = (env["PATH"].map { "\($0):\(extraPaths)" }) ?? extraPaths
        return env
    }

    private static func runProcess(
        executable: String,
        arguments: [String],
        environment: [String: String]
    ) async throws -> (status: Int32, stdout: String, stderr: String) {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                proc.environment = environment
                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                    let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                    cont.resume(returning: (proc.terminationStatus, out, err))
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }
}
