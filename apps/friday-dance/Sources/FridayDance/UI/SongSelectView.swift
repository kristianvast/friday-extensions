import AppKit
import FridayDanceCore
import SwiftUI
import UniformTypeIdentifiers

public struct SongSelectView: View {
    @ObservedObject public var controller: DanceGameController
    @State private var isDropTargeted = false

    public var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.05, green: 0.02, blue: 0.15),
                    Color(red: 0.12, green: 0.04, blue: 0.28),
                    Color(red: 0.04, green: 0.02, blue: 0.12),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 20) {
                headerBar
                if let featured = controller.selectedSong ?? controller.songs.first {
                    heroCard(for: featured)
                }
                importBar
                songGridSection
            }
            .padding(28)

            if isDropTargeted {
                RoundedRectangle(cornerRadius: 24)
                    .stroke(Color.cyan, style: StrokeStyle(lineWidth: 4, dash: [12, 8]))
                    .background(Color.cyan.opacity(0.15), in: RoundedRectangle(cornerRadius: 24))
                    .overlay(
                        VStack(spacing: 10) {
                            Image(systemName: "film.fill")
                                .font(.system(size: 52))
                                .foregroundStyle(.cyan)
                            Text("Drop Dance Video to Extract 3D Choreography")
                                .font(.system(size: 22, weight: .black, design: .rounded))
                                .foregroundStyle(.white)
                        }
                    )
                    .padding(20)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard let first = providers.first else { return false }
            first.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                Task { @MainActor in
                    controller.importVideoFile(url)
                }
            }
            return true
        }
    }

    private var headerBar: some View {
        HStack(spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "figure.dance")
                    .font(.system(size: 28, weight: .black))
                    .foregroundStyle(
                        LinearGradient(colors: [.cyan, Color(red: 1.0, green: 0.18, blue: 0.62)], startPoint: .top, endPoint: .bottom)
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text("FRIDAY DANCE")
                        .font(.system(size: 24, weight: .black, design: .rounded))
                        .tracking(1.5)
                        .foregroundStyle(.white)
                    Text("YOLO11-Pose Core ML · Live 3D Neon Stage")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(.cyan.opacity(0.85))
                }
            }

            Spacer()

            HStack(spacing: 6) {
                Text("PLAYERS")
                    .font(.system(size: 11, weight: .black, design: .rounded))
                    .foregroundStyle(.white.opacity(0.65))
                ForEach(1...4, id: \.self) { count in
                    Button("\(count)P") {
                        controller.playerCount = count
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .black, design: .rounded))
                    .foregroundStyle(controller.playerCount == count ? .black : .white)
                    .frame(width: 34, height: 30)
                    .background(
                        controller.playerCount == count ? DancerStyle.player(count - 1).neonColor : Color.white.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))

            Picker("", selection: $controller.difficulty) {
                ForEach(DifficultyPreset.allCases) { preset in
                    Text(preset.rawValue).tag(preset)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 210)
        }
    }

    private func heroCard(for entry: SongEntry) -> some View {
        HStack(spacing: 24) {
            ZStack {
                if let coverURL = entry.coverURL, let nsImage = NSImage(contentsOf: coverURL) {
                    Image(nsImage: nsImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    LinearGradient(
                        colors: [Color.cyan.opacity(0.55), Color(red: 1.0, green: 0.16, blue: 0.60), Color.purple],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "figure.dance")
                        .font(.system(size: 64, weight: .black))
                        .foregroundStyle(.white)
                        .shadow(color: .cyan, radius: 16)
                }
            }
            .frame(width: 290, height: 175)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.cyan.opacity(0.75), lineWidth: 2)
            )

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(entry.isBuiltIn ? "BUILT-IN GROOVE" : "FEATURED ROUTINE")
                        .font(.system(size: 11, weight: .black, design: .rounded))
                        .tracking(1.5)
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.yellow, in: Capsule())

                    Text("\(Int(entry.song.bpm)) BPM")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(.cyan)

                    Text("★ \(entry.song.goldMoveTimes.count) Gold Moves")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(.yellow)
                }

                Text(entry.song.title)
                    .font(.system(size: 30, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(2)

                Text(entry.song.artist)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.75))

                HStack(spacing: 14) {
                    Button(action: { controller.startSong(entry) }) {
                        HStack(spacing: 8) {
                            Image(systemName: "play.fill")
                            Text("DANCE NOW (\(controller.playerCount)P)")
                        }
                    }
                    .buttonStyle(NeonPillButtonStyle(color: Color(red: 1.0, green: 0.16, blue: 0.58)))

                    Toggle("Demo Auto-Dancers (No Cam)", isOn: $controller.demoMirrorMode)
                        .toggleStyle(.switch)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.8))
                }
                .padding(.top, 4)
            }
            Spacer()
        }
        .padding(20)
        .background(Color.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [.cyan.opacity(0.8), Color(red: 1.0, green: 0.18, blue: 0.62).opacity(0.8)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 2
                )
        )
    }

    private var importBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "link.badge.plus")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.cyan)

                TextField("Paste a YouTube dance URL (or drag & drop any .mp4/.mov video anywhere)...", text: $controller.youtubeURLInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(.white)
                    .onSubmit { controller.importYouTubeURL() }

                Button("Import YouTube") {
                    controller.importYouTubeURL()
                }
                .disabled(controller.isImporting || controller.youtubeURLInput.trimmingCharacters(in: .whitespaces).isEmpty)
                .buttonStyle(NeonPillButtonStyle(color: .cyan))

                Button("Open Video...") {
                    pickLocalVideo()
                }
                .disabled(controller.isImporting)
                .buttonStyle(NeonPillButtonStyle(color: .purple))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.black.opacity(0.40), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.16), lineWidth: 1))

            if controller.isImporting {
                HStack(spacing: 12) {
                    ProgressView(value: controller.importProgress)
                        .tint(.cyan)
                    Text(controller.importStatus)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(.cyan)
                }
                .padding(.horizontal, 6)
            } else if let err = controller.errorMessage {
                Text(err)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color(red: 1.0, green: 0.4, blue: 0.45))
                    .padding(.horizontal, 6)
            }
        }
    }

    private var songGridSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("YOUR DANCE LIBRARY (\(controller.songs.count))")
                .font(.system(size: 12, weight: .black, design: .rounded))
                .tracking(1.6)
                .foregroundStyle(.white.opacity(0.65))

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 14)], spacing: 14) {
                    ForEach(controller.songs) { entry in
                        let isSelected = controller.selectedSong?.id == entry.id
                        Button(action: { controller.selectedSong = entry }) {
                            HStack(spacing: 12) {
                                ZStack {
                                    if let coverURL = entry.coverURL, let img = NSImage(contentsOf: coverURL) {
                                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                                    } else {
                                        LinearGradient(colors: [.cyan, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
                                        Image(systemName: "music.note").foregroundStyle(.white)
                                    }
                                }
                                .frame(width: 64, height: 64)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(entry.song.title)
                                        .font(.system(size: 14, weight: .bold, design: .rounded))
                                        .foregroundStyle(.white)
                                        .lineLimit(2)
                                    Text(entry.song.artist)
                                        .font(.system(size: 11, weight: .medium, design: .rounded))
                                        .foregroundStyle(.white.opacity(0.68))
                                        .lineLimit(1)
                                    Text("\(Int(entry.song.duration))s · \(entry.song.frames.count) 3D frames")
                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(.cyan.opacity(0.85))
                                }
                                Spacer()
                            }
                            .padding(10)
                            .background(
                                Color.black.opacity(isSelected ? 0.58 : 0.34),
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(isSelected ? Color.cyan : Color.white.opacity(0.14), lineWidth: isSelected ? 2 : 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func pickLocalVideo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie, .movie]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            controller.importVideoFile(url)
        }
    }
}
