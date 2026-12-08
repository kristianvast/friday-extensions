import AppKit
import AVFoundation
import FridayDanceCore
import Metal
import SceneKit
import SwiftUI

struct RootDanceView: View {
    @ObservedObject var controller: DanceGameController

    var body: some View {
        Group {
            switch controller.screen {
            case .songSelect:
                SongSelectView(controller: controller)
            case .countdown, .playing:
                JustDanceStageView(controller: controller)
            case .results:
                ResultsPodiumView(controller: controller)
            }
        }
        .frame(minWidth: 1120, minHeight: 700)
        .preferredColorScheme(.dark)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow?
    let controller = DanceGameController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--qa-shot"), idx + 1 < args.count {
            let outDir = URL(fileURLWithPath: args[idx + 1])
            runQAShots(outDir: outDir)
            NSApp.terminate(nil)
            return
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1360, height: 840),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Friday Dance"
        win.titlebarAppearsTransparent = true
        win.backgroundColor = NSColor(red: 0.04, green: 0.02, blue: 0.12, alpha: 1)
        win.contentView = NSHostingView(rootView: RootDanceView(controller: controller))
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = win

        for arg in args.dropFirst() {
            if let url = URL(string: arg), url.scheme == "friday-dance" {
                controller.handleIncomingURL(url)
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            controller.handleIncomingURL(url)
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    private func runQAShots(outDir: URL) {
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let size = NSSize(width: 1440, height: 900)
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.backgroundColor = NSColor(red: 0.04, green: 0.02, blue: 0.12, alpha: 1)
        let hosting = NSHostingView(rootView: RootDanceView(controller: controller))
        hosting.frame = NSRect(origin: .zero, size: size)
        win.contentView = hosting
        win.orderBack(nil)

        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.scene = controller.stageScene.scene
        renderer.pointOfView = controller.stageScene.cameraNode

        func snapshot(_ filename: String, compositeStage: Bool) {
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))

            if compositeStage {
                let stageImg = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
                let hudView = JustDanceStageHUDOverlayOnly(controller: controller)
                    .frame(width: size.width, height: size.height)
                    .preferredColorScheme(.dark)
                let imgRenderer = ImageRenderer(content: hudView)
                imgRenderer.scale = 2.0

                let composed = NSImage(size: size)
                composed.lockFocus()
                if controller.hasVideoBackdrop, let vURL = controller.selectedSong?.videoURL {
                    let asset = AVURLAsset(url: vURL)
                    let gen = AVAssetImageGenerator(asset: asset)
                    gen.appliesPreferredTrackTransform = true
                    gen.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
                    gen.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)
                    if let vCG = try? gen.copyCGImage(at: CMTime(seconds: controller.songTime, preferredTimescale: 600), actualTime: nil) {
                        let vNS = NSImage(cgImage: vCG, size: size)
                        vNS.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1.0)
                    }
                    stageImg.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1.0)
                } else {
                    stageImg.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1.0)
                }
                if let hudCG = imgRenderer.cgImage {
                    let hudNS = NSImage(cgImage: hudCG, size: size)
                    hudNS.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1.0)
                }
                composed.unlockFocus()
                if let tiff = composed.tiffRepresentation,
                   let bmp = NSBitmapImageRep(data: tiff),
                   let png = bmp.representation(using: .png, properties: [:]) {
                    try? png.write(to: outDir.appendingPathComponent(filename))
                    print("QA_SHOT:", outDir.appendingPathComponent(filename).path)
                }
                return
            }

            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: outDir.appendingPathComponent(filename))
                print("QA_SHOT:", outDir.appendingPathComponent(filename).path)
            }
        }

        controller.configureQASnapshot(screen: .songSelect, players: 4, time: 0, goldActive: false)
        snapshot("01-song-select.png", compositeStage: false)

        controller.configureQASnapshot(screen: .playing, players: 4, time: 25.0, goldActive: false)
        snapshot("02-stage-4players.png", compositeStage: true)

        let goldTime = controller.selectedSong?.song.goldMoveTimes.first ?? 31.5
        controller.configureQASnapshot(screen: .playing, players: 4, time: goldTime, goldActive: true)
        snapshot("03-gold-move.png", compositeStage: true)

        controller.configureQASnapshot(screen: .results, players: 4, time: 170.0, goldActive: false)
        snapshot("04-results-podium.png", compositeStage: false)
    }
}

@main
enum FridayDanceMain {
    static func main() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--import-video"), idx + 1 < args.count {
            runCLIImport(args: args, videoPath: args[idx + 1])
            return
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }

    private static func runCLIImport(args: [String], videoPath: String) {
        func flag(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        let title = flag("--title") ?? URL(fileURLWithPath: videoPath).deletingPathExtension().lastPathComponent
        let artist = flag("--artist") ?? "Imported Routine"
        let bpm = flag("--bpm").flatMap(Double.init) ?? 122.0
        let sourceURL = flag("--source-url")
        let songsRoot = flag("--out").map { URL(fileURLWithPath: $0) } ?? SongLibrary.defaultSongsFolder

        let sema = DispatchSemaphore(value: 0)
        var exitCode: Int32 = 0
        Task {
            do {
                let yolo = YoloPoseDetector.locateDefaultModel().flatMap { try? YoloPoseDetector(modelURL: $0) }
                let pipeline = MultiPerson3DPosePipeline(yolo: yolo)
                let importer = SongImporter(pipeline: pipeline)
                let (song, folder) = try await importer.importLocalVideo(
                    videoURL: URL(fileURLWithPath: videoPath),
                    title: title,
                    artist: artist,
                    bpm: bpm,
                    sourceURL: sourceURL,
                    sampleFPS: 12.0,
                    songsRoot: songsRoot,
                    progress: { frac, msg in
                        print(String(format: "IMPORT %.0f%% %@", frac * 100, msg))
                    }
                )
                print("IMPORTED_OK: id=\(song.id) frames=\(song.frames.count) goldMoves=\(song.goldMoveTimes.count) pictograms=\(song.pictograms.count) folder=\(folder.path)")
            } catch {
                fputs("IMPORT_ERROR: \(error.localizedDescription)\n", stderr)
                exitCode = 1
            }
            sema.signal()
        }
        sema.wait()
        exit(exitCode)
    }
}
