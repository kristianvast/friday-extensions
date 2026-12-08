import AVFoundation
import AVKit
import FridayDanceCore
import QuartzCore
import SceneKit
import SwiftUI

public struct CameraPreviewView: NSViewRepresentable {
    public let session: AVCaptureSession

    public func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.transform = CATransform3DMakeScale(-1, 1, 1)
        preview.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer?.addSublayer(preview)
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        if let preview = nsView.layer?.sublayers?.first as? AVCaptureVideoPreviewLayer {
            preview.frame = nsView.bounds
        }
    }
}

public struct StageVideoBackgroundView: NSViewRepresentable {
    public let player: AVPlayer

    public func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer?.addSublayer(layer)
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        if let layer = nsView.layer?.sublayers?.first as? AVPlayerLayer {
            if layer.player !== player {
                layer.player = player
            }
            layer.frame = nsView.bounds
        }
    }
}

public struct StageSceneContainer: NSViewRepresentable {
    public let stage: DanceStageScene
    public let transparent: Bool

    public func makeNSView(context: Context) -> SCNView {
        let view = SCNView()
        view.wantsLayer = true
        view.scene = stage.scene
        view.pointOfView = stage.cameraNode
        view.allowsCameraControl = false
        view.antialiasingMode = .multisampling2X
        view.preferredFramesPerSecond = 60
        view.isPlaying = true
        view.backgroundColor = transparent ? .clear : NSColor(red: 0.04, green: 0.02, blue: 0.12, alpha: 1)
        view.layer?.isOpaque = !transparent
        return view
    }

    public func updateNSView(_ nsView: SCNView, context: Context) {
        if nsView.scene !== stage.scene {
            nsView.scene = stage.scene
            nsView.pointOfView = stage.cameraNode
        }
        nsView.backgroundColor = transparent ? .clear : NSColor(red: 0.04, green: 0.02, blue: 0.12, alpha: 1)
        nsView.layer?.isOpaque = !transparent
    }
}

public struct JustDanceStageHUDOverlayOnly: View {
    @ObservedObject public var controller: DanceGameController

    public var body: some View {
        JustDanceStageView(controller: controller, includeSceneBackground: false)
    }
}

public struct JustDanceStageView: View {
    @ObservedObject public var controller: DanceGameController
    public var includeSceneBackground: Bool = true

    public var body: some View {
        ZStack {
            if includeSceneBackground {
                if controller.hasVideoBackdrop, let player = controller.activeVideoPlayer {
                    StageVideoBackgroundView(player: player)
                        .ignoresSafeArea()
                    LinearGradient(
                        colors: [
                            Color.black.opacity(0.45),
                            Color.clear,
                            Color.clear,
                            Color.black.opacity(0.58),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                }

                StageSceneContainer(stage: controller.stageScene, transparent: controller.hasVideoBackdrop)
                    .ignoresSafeArea()
            }

            if controller.goldMoveBannerActive {
                RadialGradient(
                    colors: [Color.yellow.opacity(0.24), Color.orange.opacity(0.08), Color.clear],
                    center: .center,
                    startRadius: 80,
                    endRadius: 560
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }

            VStack(spacing: 0) {
                topPlayerBar
                    .padding(.horizontal, 28)
                    .padding(.top, 20)

                if !controller.goldMoveBannerActive {
                    floatingRatingRow
                        .padding(.top, 14)
                }

                Spacer()

                if controller.goldMoveBannerActive {
                    goldMoveCallout
                        .transition(.scale.combined(with: .opacity))
                }

                Spacer()

                bottomHUDBar
                    .padding(.horizontal, 28)
                    .padding(.bottom, 22)
            }

            if case let .countdown(num) = controller.screen {
                countdownOverlay(number: num)
            }

            if controller.isPaused {
                pauseOverlay
            }
        }
        .background(includeSceneBackground ? Color(red: 0.04, green: 0.02, blue: 0.12) : Color.clear)
    }

    private var topPlayerBar: some View {
        HStack(alignment: .top, spacing: 14) {
            ForEach(controller.playerScores) { player in
                PlayerScoreCard(
                    state: player,
                    style: DancerStyle.player(player.id),
                    badge: controller.playerTrackBadges[player.id]
                )
            }

            Spacer(minLength: 12)

            VStack(alignment: .trailing, spacing: 8) {
                HStack(spacing: 8) {
                    if let song = controller.selectedSong?.song {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(song.title)
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(controller.hudTimeText + " / " + formatTime(song.duration))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.black.opacity(0.62), in: Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.22), lineWidth: 1))
                    }

                    Button(action: { controller.showWebcamPiP.toggle() }) {
                        Image(systemName: controller.showWebcamPiP ? "video.fill" : "video.slash.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(.black.opacity(0.45), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Toggle Webcam Preview")

                    Button(action: { controller.togglePause() }) {
                        Image(systemName: controller.isPaused ? "play.fill" : "pause.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(.black.opacity(0.45), in: Circle())
                    }
                    .buttonStyle(.plain)

                    Button(action: { controller.stopToSongSelect() }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(.black.opacity(0.45), in: Circle())
                    }
                    .buttonStyle(.plain)
                }

                if controller.showWebcamPiP && controller.cameraActive && includeSceneBackground {
                    CameraPreviewView(session: controller.webcam.captureSession)
                        .frame(width: 172, height: 98)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.cyan.opacity(0.8), lineWidth: 2)
                        )
                        .shadow(color: .cyan.opacity(0.35), radius: 10)
                }
            }
        }
    }

    private var goldMoveCallout: some View {
        VStack(spacing: 4) {
            Text("★ GOLD MOVE ★")
                .font(.system(size: 20, weight: .black, design: .rounded))
                .tracking(3)
                .foregroundStyle(Color(red: 1.0, green: 0.92, blue: 0.35))
            Text("YEAH!")
                .font(.system(size: 64, weight: .black, design: .rounded))
                .italic()
                .foregroundStyle(
                    LinearGradient(
                        colors: [.white, Color(red: 1.0, green: 0.86, blue: 0.12), Color.orange],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .shadow(color: .yellow.opacity(0.95), radius: 22)
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 14)
        .background(
            Capsule()
                .fill(Color.black.opacity(0.48))
                .overlay(Capsule().stroke(Color.yellow.opacity(0.9), lineWidth: 3))
        )
        .padding(8)
    }

    private var floatingRatingRow: some View {
        HStack(spacing: 40) {
            ForEach(controller.playerScores) { player in
                if let popup = controller.activePopups.last(where: { $0.playerIndex == player.id }) {
                    RatingBadgeView(rating: popup.rating, accent: DancerStyle.player(player.id).neonColor)
                        .id(popup.id)
                } else {
                    Color.clear.frame(width: 140, height: 50)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private var bottomHUDBar: some View {
        HStack(alignment: .bottom, spacing: 24) {
            karaokeLyricsBox
                .frame(maxWidth: 460, alignment: .leading)

            Spacer()

            if let song = controller.selectedSong?.song {
                PictogramTrackView(
                    cues: controller.upcomingPictograms,
                    clock: controller.pictogramClock,
                    aspect: song.referenceAspect
                )
                .frame(width: 470, height: 112)
            }
        }
    }

    private var karaokeLyricsBox: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 3)
                .fill(
                    LinearGradient(
                        colors: [Color.cyan, Color(red: 1.0, green: 0.18, blue: 0.62)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 6, height: 58)

            VStack(alignment: .leading, spacing: 5) {
                Text(controller.currentLyricText)
                    .font(.system(size: 22, weight: .black, design: .rounded))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [.white, Color(red: 0.72, green: 0.98, blue: 1.0)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .shadow(color: .cyan.opacity(0.65), radius: 10)
                    .lineLimit(2)

                if !controller.nextLyricText.isEmpty {
                    Text(controller.nextLyricText)
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
    }

    private func countdownOverlay(number: Int) -> some View {
        ZStack {
            Color.black.opacity(0.48).ignoresSafeArea()
            VStack(spacing: 12) {
                Text("GET READY!")
                    .font(.system(size: 24, weight: .black, design: .rounded))
                    .tracking(4)
                    .foregroundStyle(.cyan)
                Text("\(number)")
                    .font(.system(size: 132, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(color: Color(red: 1.0, green: 0.18, blue: 0.62), radius: 28)
                Text("Step into view — match the Neon Coach!")
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
    }

    private var pauseOverlay: some View {
        ZStack {
            Color.black.opacity(0.65).ignoresSafeArea()
            VStack(spacing: 18) {
                Text("PAUSED")
                    .font(.system(size: 46, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                HStack(spacing: 14) {
                    Button("Resume") { controller.togglePause() }
                        .buttonStyle(NeonPillButtonStyle(color: .cyan))
                    Button("Restart") { controller.startSong() }
                        .buttonStyle(NeonPillButtonStyle(color: Color(red: 1.0, green: 0.18, blue: 0.62)))
                    Button("Songs") { controller.stopToSongSelect() }
                        .buttonStyle(NeonPillButtonStyle(color: .purple))
                }
            }
            .padding(36)
            .background(Color(red: 0.08, green: 0.05, blue: 0.20).opacity(0.92), in: RoundedRectangle(cornerRadius: 24))
            .overlay(RoundedRectangle(cornerRadius: 24).stroke(Color.cyan.opacity(0.5), lineWidth: 2))
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

public struct PlayerScoreCard: View {
    public let state: PlayerScoreState
    public let style: DancerStyle
    public let badge: PlayerTrackBadge?

    public var body: some View {
        let rank = state.starRank
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(style.label)
                    .font(.system(size: 12, weight: .black, design: .rounded))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(style.neonColor, in: Capsule())

                Text(state.name)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)

                Spacer(minLength: 6)

                if state.combo >= 3 {
                    Text("\(state.combo)x")
                        .font(.system(size: 12, weight: .black, design: .rounded))
                        .foregroundStyle(.yellow)
                }

                Circle()
                    .fill((badge?.isActive == true) ? (badge?.usedTrue3D == true ? Color.green : Color.cyan) : Color.gray.opacity(0.5))
                    .frame(width: 8, height: 8)
            }

            HStack(alignment: .center, spacing: 6) {
                Text(String(state.score))
                    .font(.system(size: 26, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Spacer(minLength: 4)

                if rank.isMegastar {
                    Text("MEGASTAR")
                        .font(.system(size: 9, weight: .black, design: .rounded))
                        .foregroundStyle(.black)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            LinearGradient(colors: [.cyan, .purple, .pink], startPoint: .leading, endPoint: .trailing),
                            in: Capsule()
                        )
                } else if rank.isSuperstar {
                    Text("SUPERSTAR")
                        .font(.system(size: 9, weight: .black, design: .rounded))
                        .foregroundStyle(.black)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.cyan, in: Capsule())
                }
            }

            HStack(spacing: 4) {
                ForEach(0..<5, id: \.self) { idx in
                    Image(systemName: idx < rank.stars ? "star.fill" : "star")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(idx < rank.stars ? (rank.isMegastar ? Color.cyan : Color.yellow) : Color.white.opacity(0.28))
                        .shadow(color: idx < rank.stars ? Color.yellow.opacity(0.7) : .clear, radius: 4)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.15))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [style.neonColor, style.gloveColor],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(6, geo.size.width * min(1, Double(state.score) / 13_333.0)))
                }
            }
            .frame(height: 6)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 214)
        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(style.neonColor.opacity(0.75), lineWidth: 2)
        )
        .shadow(color: style.neonColor.opacity(0.25), radius: 10)
    }
}

public struct RatingBadgeView: View {
    public let rating: MoveRating
    public let accent: Color
    @State private var popped = false

    private var color: Color {
        switch rating {
        case .yeah: return Color(red: 1.0, green: 0.86, blue: 0.12)
        case .perfect: return Color(red: 0.20, green: 1.0, blue: 0.62)
        case .superMove: return Color(red: 0.0, green: 0.90, blue: 1.0)
        case .good: return Color(red: 0.72, green: 0.45, blue: 1.0)
        case .ok: return Color.orange
        case .miss: return Color(red: 1.0, green: 0.25, blue: 0.35)
        }
    }

    public var body: some View {
        Text(rating.rawValue)
            .font(.system(size: rating == .yeah ? 40 : 32, weight: .black, design: .rounded))
            .italic()
            .foregroundStyle(
                LinearGradient(
                    colors: [.white, color],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .shadow(color: color.opacity(0.95), radius: 14)
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
            .background(Color.black.opacity(0.52), in: Capsule())
            .overlay(Capsule().stroke(color.opacity(0.85), lineWidth: 2))
            .overlay {
                if rating == .yeah || rating == .perfect {
                    Capsule()
                        .stroke(color.opacity(popped ? 0.0 : 0.9), lineWidth: 4)
                        .scaleEffect(popped ? 1.38 : 0.85)
                        .animation(.easeOut(duration: 0.45), value: popped)
                }
            }
            .scaleEffect(popped ? 1.0 : 0.45)
            .onAppear {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.52)) {
                    popped = true
                }
            }
            .padding(6)
    }
}

public struct PictogramTrackView: View {
    public let cues: [PictogramCue]
    @ObservedObject public var clock: PictogramClock
    public var aspect: Double = 16.0 / 9.0
    private let windowSeconds: Double = 5.5

    public var body: some View {
        let currentTime = clock.time
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.black.opacity(0.68), Color(red: 0.08, green: 0.04, blue: 0.20).opacity(0.56)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(
                                LinearGradient(
                                    colors: [Color.cyan.opacity(0.85), Color(red: 1.0, green: 0.18, blue: 0.62).opacity(0.85)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                ),
                                lineWidth: 2
                            )
                    )

                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [.clear, .cyan, .white, .cyan, .clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 4, height: geo.size.height - 12)
                    .shadow(color: .cyan.opacity(0.9), radius: 8)
                    .offset(x: 56)

                ForEach(Array(cues.enumerated()), id: \.element.id) { idx, cue in
                    let delta = cue.time - currentTime
                    let frac = max(0.0, min(1.05, delta / windowSeconds))
                    let xPos = 68 + frac * (geo.size.width - 120)
                    let isHit = abs(delta) < 0.32
                    let prevPose: Pose2D? = idx > 0 ? cues[idx - 1].pose : nil
                    PictogramCard(cue: cue, previousPose: prevPose, isHit: isHit, aspect: aspect)
                        .position(x: xPos, y: geo.size.height * 0.5)
                        .scaleEffect(isHit ? 1.12 : 0.96)
                }
            }
            .clipped()
        }
    }
}

public struct PictogramCard: View {
    public let cue: PictogramCue
    public var previousPose: Pose2D? = nil
    public let isHit: Bool
    public var aspect: Double = 16.0 / 9.0

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    cue.isGoldMove
                        ? LinearGradient(colors: [Color.yellow.opacity(0.32), Color.orange.opacity(0.20)], startPoint: .top, endPoint: .bottom)
                        : LinearGradient(colors: [Color(red: 0.12, green: 0.08, blue: 0.30).opacity(0.92), Color.black.opacity(0.78)], startPoint: .top, endPoint: .bottom)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(cue.isGoldMove ? Color.yellow : (isHit ? Color.cyan : Color.white.opacity(0.35)), lineWidth: cue.isGoldMove || isHit ? 2.5 : 1.3)
                )
                .shadow(color: cue.isGoldMove ? Color.yellow.opacity(0.55) : (isHit ? Color.cyan.opacity(0.55) : .clear), radius: 10)

            Canvas { ctx, size in
                drawJustDancePictogram(ctx: ctx, size: size, pose: cue.pose, prev: previousPose, isGold: cue.isGoldMove, aspect: aspect)
            }
            .padding(5)

            if cue.isGoldMove {
                VStack {
                    Text("★ GOLD")
                        .font(.system(size: 8, weight: .black, design: .rounded))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.yellow, in: Capsule())
                    Spacer()
                }
                .padding(.top, 4)
            }
        }
        .frame(width: 82, height: 96)
    }

    private func drawJustDancePictogram(ctx: GraphicsContext, size: CGSize, pose: Pose2D, prev: Pose2D?, isGold: Bool, aspect: Double) {
        let relevant: [JointName] = [
            .nose, .leftShoulder, .rightShoulder, .leftElbow, .rightElbow,
            .leftWrist, .rightWrist, .leftHip, .rightHip, .leftKnee, .rightKnee,
            .leftAnkle, .rightAnkle,
        ]
        let xAspect = max(0.5, min(2.2, aspect))
        let scaled: [(JointName, Double, Double)] = relevant.compactMap { j in
            guard let v = pose[j], v.visibility >= 0.20 else { return nil }
            return (j, v.x * xAspect, v.y)
        }
        guard scaled.count >= 4 else { return }

        let minX = scaled.map(\.1).min() ?? -1
        let maxX = scaled.map(\.1).max() ?? 1
        let minY = scaled.map(\.2).min() ?? -2
        let maxY = scaled.map(\.2).max() ?? 2
        let spanX = max(1.8, maxX - minX)
        let spanY = max(2.6, maxY - minY)
        let midX = (minX + maxX) * 0.5
        let midY = (minY + maxY) * 0.5

        let padX: CGFloat = 10
        let padTop: CGFloat = isGold ? 18 : 10
        let padBot: CGFloat = 8
        let availW = max(10, size.width - padX * 2)
        let availH = max(10, size.height - padTop - padBot)
        let scale = min(availW / CGFloat(spanX), availH / CGFloat(spanY))
        let cx = size.width * 0.5
        let cy = padTop + availH * 0.5

        func pt(_ p: Pose2D, _ j: JointName) -> CGPoint? {
            guard let v = p[j], v.visibility >= 0.20 else { return nil }
            return CGPoint(
                x: cx + CGFloat(v.x * xAspect - midX) * scale,
                y: cy - CGFloat(v.y - midY) * scale
            )
        }

        let outlineColor: Color = isGold ? Color.orange : Color.cyan
        let bodyColor: Color = isGold ? Color(red: 1.0, green: 0.94, blue: 0.45) : .white

        let bones: [(JointName, JointName, CGFloat)] = [
            (.leftShoulder, .leftElbow, 6.2), (.leftElbow, .leftWrist, 5.2),
            (.rightShoulder, .rightElbow, 6.2), (.rightElbow, .rightWrist, 5.2),
            (.leftHip, .leftKnee, 7.2), (.leftKnee, .leftAnkle, 5.8),
            (.rightHip, .rightKnee, 7.2), (.rightKnee, .rightAnkle, 5.8),
        ]

        for (a, b, w) in bones {
            guard let pa = pt(pose, a), let pb = pt(pose, b) else { continue }
            var path = Path()
            path.move(to: pa); path.addLine(to: pb)
            ctx.stroke(path, with: .color(outlineColor.opacity(0.65)), style: StrokeStyle(lineWidth: w + 3.2, lineCap: .round))
        }

        if let ls = pt(pose, .leftShoulder), let rs = pt(pose, .rightShoulder),
           let lh = pt(pose, .leftHip), let rh = pt(pose, .rightHip) {
            var torso = Path()
            torso.move(to: ls); torso.addLine(to: rs); torso.addLine(to: rh); torso.addLine(to: lh)
            torso.closeSubpath()
            ctx.stroke(torso, with: .color(outlineColor.opacity(0.75)), style: StrokeStyle(lineWidth: 3.5, lineJoin: .round))
            ctx.fill(torso, with: .color(bodyColor))
        }

        for (a, b, w) in bones {
            guard let pa = pt(pose, a), let pb = pt(pose, b) else { continue }
            var path = Path()
            path.move(to: pa); path.addLine(to: pb)
            ctx.stroke(path, with: .color(bodyColor), style: StrokeStyle(lineWidth: w, lineCap: .round))
        }

        if let head = pt(pose, .nose) {
            ctx.fill(Path(ellipseIn: CGRect(x: head.x - 7.5, y: head.y - 7.5, width: 15, height: 15)), with: .color(outlineColor.opacity(0.65)))
            ctx.fill(Path(ellipseIn: CGRect(x: head.x - 6, y: head.y - 6, width: 12, height: 12)), with: .color(bodyColor))
        }

        if let prev, let p0 = pt(prev, .rightWrist), let p1 = pt(pose, .rightWrist) {
            let dx = p1.x - p0.x
            let dy = p1.y - p0.y
            let dist = hypot(dx, dy)
            if dist > 9 {
                let arrowColor: Color = isGold ? .yellow : Color(red: 1.0, green: 0.22, blue: 0.65)
                var arrow = Path()
                arrow.move(to: p0)
                let ctrl = CGPoint(x: (p0.x + p1.x) * 0.5 - dy * 0.22, y: (p0.y + p1.y) * 0.5 + dx * 0.22)
                arrow.addQuadCurve(to: p1, control: ctrl)
                ctx.stroke(arrow, with: .color(arrowColor), style: StrokeStyle(lineWidth: 2.6, lineCap: .round))

                let ang = atan2(p1.y - ctrl.y, p1.x - ctrl.x)
                let headLen: CGFloat = 6.5
                var tip = Path()
                tip.move(to: p1)
                tip.addLine(to: CGPoint(x: p1.x - cos(ang - 0.55) * headLen, y: p1.y - sin(ang - 0.55) * headLen))
                tip.move(to: p1)
                tip.addLine(to: CGPoint(x: p1.x - cos(ang + 0.55) * headLen, y: p1.y - sin(ang + 0.55) * headLen))
                ctx.stroke(tip, with: .color(arrowColor), style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
            }
        }

        if let rw = pt(pose, .rightWrist) {
            let gloveCol: Color = isGold ? .yellow : Color(red: 1.0, green: 0.16, blue: 0.58)
            ctx.fill(Path(ellipseIn: CGRect(x: rw.x - 8, y: rw.y - 8, width: 16, height: 16)), with: .color(gloveCol.opacity(0.38)))
            ctx.fill(Path(ellipseIn: CGRect(x: rw.x - 5.5, y: rw.y - 5.5, width: 11, height: 11)), with: .color(gloveCol))
        }
    }
}

public struct NeonPillButtonStyle: ButtonStyle {
    public let color: Color

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .black, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 22)
            .padding(.vertical, 11)
            .background(
                LinearGradient(
                    colors: [color, color.opacity(0.68)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: Capsule()
            )
            .shadow(color: color.opacity(0.55), radius: configuration.isPressed ? 4 : 12)
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
    }
}
