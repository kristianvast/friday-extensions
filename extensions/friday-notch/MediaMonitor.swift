import Accelerate
import AppKit
import CoreAudio
import Foundation

struct NotchWidgetMediaSnapshot: Equatable {
    var active: Bool = false
    var isPlaying: Bool = false
    var title: String = ""
    var artist: String = ""
    var album: String = ""
    var appName: String = ""
    var bundleID: String = ""
    var duration: Double = 0
    var elapsed: Double = 0
    var elapsedTimestamp: Double = 0
    var playbackRate: Double = 1.0
    var isShuffling: Bool = false
    var repeatMode: String = "off"
    var artworkBase64: String = ""
    var artworkColorHex: String = "#34D399"
    var artworkSecondaryHex: String = "#60A5FA"
    var waveform: [Double] = [0.18, 0.35, 0.52, 0.30, 0.20]

    func toJSON() -> [String: Any] {
        [
            "active": active,
            "is_playing": isPlaying,
            "title": title,
            "artist": artist,
            "album": album,
            "app_name": appName,
            "bundle_id": bundleID,
            "duration": duration,
            "elapsed": elapsed,
            "elapsed_timestamp": elapsedTimestamp,
            "playback_rate": playbackRate,
            "is_shuffling": isShuffling,
            "repeat_mode": repeatMode,
            "artwork_base64": artworkBase64,
            "artwork_color_hex": artworkColorHex,
            "artwork_secondary_hex": artworkSecondaryHex,
            "waveform": waveform,
        ]
    }
}

final class MediaMonitor {
    private let lock = NSLock()
    private var snapshot = NotchWidgetMediaSnapshot()
    private var pollTimer: DispatchSourceTimer?
    private var waveTimer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "friday.notch.media", qos: .utility)
    private var onChange: ((NotchWidgetMediaSnapshot, Bool) -> Void)?
    private var lastTrackKey: String = ""
    private var artworkCache: [String: (base64: String, primary: String, secondary: String)] = [:]
    private var mrHandle: UnsafeMutableRawPointer?
    private var mrRegistered = false
    private var mrObserver: NSObjectProtocol?
    private var wavePhase: Double = 0
    private var liveBands: [Double] = [0.15, 0.25, 0.35, 0.25, 0.15]
    private var liveBandAge: Double = 0

    private enum MRCommand: UInt32 {
        case play = 0
        case pause = 1
        case togglePlayPause = 2
        case nextTrack = 4
        case previousTrack = 5
    }

    private typealias MRRegisterFn = @convention(c) (DispatchQueue) -> Void
    private typealias MRUnregisterFn = @convention(c) () -> Void
    private typealias MRGetInfoFn = @convention(c) (DispatchQueue, @escaping @convention(block) (CFDictionary?) -> Void) -> Void
    private typealias MRGetPlayingFn = @convention(c) (DispatchQueue, @escaping @convention(block) (Bool) -> Void) -> Void
    private typealias MRSendCommandFn = @convention(c) (UInt32, CFDictionary?) -> Bool
    private typealias MRSetElapsedFn = @convention(c) (Double) -> Void

    private var fnRegister: MRRegisterFn?
    private var fnUnregister: MRUnregisterFn?
    private var fnGetInfo: MRGetInfoFn?
    private var fnGetPlaying: MRGetPlayingFn?
    private var fnSendCommand: MRSendCommandFn?
    private var fnSetElapsed: MRSetElapsedFn?

    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?

    func start(onChange: @escaping (NotchWidgetMediaSnapshot, Bool) -> Void) {
        lock.lock()
        self.onChange = onChange
        lock.unlock()

        loadMediaRemote()
        if let fnRegister {
            fnRegister(queue)
            mrRegistered = true
            let name = Notification.Name("kMRMediaRemoteNowPlayingInfoDidChangeNotification")
            mrObserver = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.refresh()
            }
        }

        let poll = DispatchSource.makeTimerSource(queue: queue)
        poll.schedule(deadline: .now() + 0.3, repeating: 1.8, leeway: .milliseconds(200))
        poll.setEventHandler { [weak self] in
            self?.refresh()
        }
        pollTimer = poll
        poll.resume()

        let wave = DispatchSource.makeTimerSource(queue: queue)
        wave.schedule(deadline: .now() + 0.25, repeating: .milliseconds(160), leeway: .milliseconds(30))
        wave.setEventHandler { [weak self] in
            self?.tickWaveform()
        }
        waveTimer = wave
        wave.resume()

        if #available(macOS 14.2, *) {
            startAudioTapIfAvailable()
        }
    }

    func stop() {
        pollTimer?.cancel()
        pollTimer = nil
        waveTimer?.cancel()
        waveTimer = nil
        if let obs = mrObserver {
            NotificationCenter.default.removeObserver(obs)
            mrObserver = nil
        }
        if mrRegistered {
            fnUnregister?()
            mrRegistered = false
        }
        stopAudioTap()
        lock.lock()
        onChange = nil
        lock.unlock()
    }

    func current() -> NotchWidgetMediaSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return snapshot
    }

    func control(_ action: String, position: Double? = nil) -> [String: Any] {
        let snap = current()
        let app = snap.bundleID

        switch action {
        case "play":
            if app == "com.spotify.client" { runAppleScript("tell application \"Spotify\" to play") }
            else if app == "com.apple.Music" { runAppleScript("tell application \"Music\" to play") }
            else { _ = fnSendCommand?(MRCommand.play.rawValue, nil) }
        case "pause":
            if app == "com.spotify.client" { runAppleScript("tell application \"Spotify\" to pause") }
            else if app == "com.apple.Music" { runAppleScript("tell application \"Music\" to pause") }
            else { _ = fnSendCommand?(MRCommand.pause.rawValue, nil) }
        case "toggle", "playpause":
            if app == "com.spotify.client" { runAppleScript("tell application \"Spotify\" to playpause") }
            else if app == "com.apple.Music" { runAppleScript("tell application \"Music\" to playpause") }
            else { _ = fnSendCommand?(MRCommand.togglePlayPause.rawValue, nil) }
        case "next":
            if app == "com.spotify.client" { runAppleScript("tell application \"Spotify\" to next track") }
            else if app == "com.apple.Music" { runAppleScript("tell application \"Music\" to next track") }
            else { _ = fnSendCommand?(MRCommand.nextTrack.rawValue, nil) }
        case "previous", "prev":
            if app == "com.spotify.client" { runAppleScript("tell application \"Spotify\" to previous track") }
            else if app == "com.apple.Music" { runAppleScript("tell application \"Music\" to previous track") }
            else { _ = fnSendCommand?(MRCommand.previousTrack.rawValue, nil) }
        case "seek":
            if let pos = position {
                let clamped = max(0, snap.duration > 0 ? min(snap.duration, pos) : pos)
                if app == "com.spotify.client" {
                    runAppleScript("tell application \"Spotify\" to set player position to \(clamped)")
                } else if app == "com.apple.Music" {
                    runAppleScript("tell application \"Music\" to set player position to \(clamped)")
                } else {
                    fnSetElapsed?(clamped)
                }
                lock.lock()
                snapshot.elapsed = clamped
                snapshot.elapsedTimestamp = Date().timeIntervalSince1970
                let updated = snapshot
                let cb = onChange
                lock.unlock()
                cb?(updated, false)
            }
        case "shuffle":
            if app == "com.spotify.client" {
                runAppleScript("tell application \"Spotify\" to set shuffling to (not shuffling)")
            } else if app == "com.apple.Music" {
                runAppleScript("tell application \"Music\" to set shuffle enabled to (not shuffle enabled)")
            }
        case "repeat":
            if app == "com.spotify.client" {
                runAppleScript("tell application \"Spotify\" to set repeating to (not repeating)")
            } else if app == "com.apple.Music" {
                runAppleScript("""
                tell application "Music"
                    if song repeat is off then
                        set song repeat to all
                    else if song repeat is all then
                        set song repeat to one
                    else
                        set song repeat to off
                    end if
                end tell
                """)
            }
        case "open_app":
            if !app.isEmpty, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
        default:
            return ["error": "Unknown media action '\(action)'."]
        }

        queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.refresh() }
        return ["ok": true, "action": action, "media": current().toJSON()]
    }

    func refresh() {
        if let fnGetInfo {
            let group = DispatchGroup()
            var mrDict: [String: Any]?
            var mrPlaying: Bool?
            group.enter()
            fnGetInfo(queue) { cfDict in
                mrDict = cfDict as? [String: Any]
                group.leave()
            }
            if let fnGetPlaying {
                group.enter()
                fnGetPlaying(queue) { playing in
                    mrPlaying = playing
                    group.leave()
                }
            }
            _ = group.wait(timeout: .now() + 0.4)
            if let info = mrDict,
               let title = info["kMRMediaRemoteNowPlayingInfoTitle"] as? String,
               !title.isEmpty {
                var next = current()
                next.active = true
                next.title = title
                next.artist = (info["kMRMediaRemoteNowPlayingInfoArtist"] as? String) ?? ""
                next.album = (info["kMRMediaRemoteNowPlayingInfoAlbum"] as? String) ?? ""
                next.duration = (info["kMRMediaRemoteNowPlayingInfoDuration"] as? NSNumber)?.doubleValue ?? 0
                next.elapsed = (info["kMRMediaRemoteNowPlayingInfoElapsedTime"] as? NSNumber)?.doubleValue ?? 0
                let rate = (info["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? NSNumber)?.doubleValue ?? 0
                next.playbackRate = rate
                next.isPlaying = mrPlaying ?? (rate > 0.01)
                next.elapsedTimestamp = Date().timeIntervalSince1970
                if next.appName.isEmpty {
                    next.appName = "Now Playing"
                }
                let trackKey = "\(next.title)|\(next.artist)|\(next.album)"
                if let artData = info["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data, !artData.isEmpty {
                    let art = processArtwork(data: artData, key: trackKey)
                    next.artworkBase64 = art.base64
                    next.artworkColorHex = art.primary
                    next.artworkSecondaryHex = art.secondary
                }
                commit(next)
                return
            }
        }

        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        if running.contains("com.spotify.client"), let spotify = querySpotify() {
            commit(spotify)
            return
        }
        if running.contains("com.apple.Music"), let music = queryAppleMusic() {
            commit(music)
            return
        }

        lock.lock()
        let wasActive = snapshot.active
        if wasActive {
            snapshot.active = false
            snapshot.isPlaying = false
            let updated = snapshot
            let cb = onChange
            lock.unlock()
            cb?(updated, false)
        } else {
            lock.unlock()
        }
    }

    private func commit(_ incoming: NotchWidgetMediaSnapshot) {
        lock.lock()
        let prev = snapshot
        var next = incoming
        next.waveform = prev.waveform
        let trackKey = "\(next.title)|\(next.artist)"
        let trackChanged = next.active && !next.title.isEmpty && trackKey != lastTrackKey
        if trackChanged { lastTrackKey = trackKey }
        let changed = next != prev
        snapshot = next
        let cb = onChange
        lock.unlock()
        if changed || trackChanged {
            cb?(next, trackChanged)
        }
    }

    private func tickWaveform() {
        lock.lock()
        guard snapshot.active && snapshot.isPlaying else {
            lock.unlock()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        wavePhase += 0.34
        let useLive = (now - liveBandAge) < 0.6 && liveBands.contains(where: { $0 > 0.04 })
        let bands: [Double]
        if useLive {
            bands = liveBands
        } else {
            bands = [
                0.24 + 0.56 * abs(sin(wavePhase * 1.15 + 0.1)),
                0.30 + 0.64 * abs(sin(wavePhase * 1.55 + 1.1)),
                0.34 + 0.62 * abs(sin(wavePhase * 1.30 + 2.3)),
                0.28 + 0.60 * abs(sin(wavePhase * 1.75 + 0.7)),
                0.20 + 0.52 * abs(sin(wavePhase * 1.25 + 1.9)),
            ].map { min(1.0, max(0.12, $0)) }
        }
        snapshot.waveform = bands
        if snapshot.duration > 0 {
            let dt = Date().timeIntervalSince1970 - snapshot.elapsedTimestamp
            if dt > 0 && dt < 3 {
                snapshot.elapsed = min(snapshot.duration, snapshot.elapsed + 0.16 * max(0.5, snapshot.playbackRate))
                snapshot.elapsedTimestamp = Date().timeIntervalSince1970
            }
        }
        let updated = snapshot
        let cb = onChange
        lock.unlock()
        cb?(updated, false)
    }

    private func querySpotify() -> NotchWidgetMediaSnapshot? {
        let script = """
        tell application "Spotify"
            set st to player state as string
            if st is "stopped" then return ""
            set t to name of current track
            set a to artist of current track
            set alb to album of current track
            set dur to (duration of current track) / 1000.0
            set pos to player position
            set art to artwork url of current track
            set shuf to shuffling
            set rep to repeating
            return st & "||" & t & "||" & a & "||" & alb & "||" & (dur as string) & "||" & (pos as string) & "||" & art & "||" & (shuf as string) & "||" & (rep as string)
        end tell
        """
        guard let out = runAppleScript(script), !out.isEmpty else { return nil }
        let parts = out.components(separatedBy: "||")
        guard parts.count >= 9, !parts[1].isEmpty else { return nil }
        var snap = NotchWidgetMediaSnapshot()
        snap.active = true
        snap.isPlaying = parts[0].lowercased() == "playing"
        snap.title = parts[1]
        snap.artist = parts[2]
        snap.album = parts[3]
        snap.duration = Double(parts[4].replacingOccurrences(of: ",", with: ".")) ?? 0
        snap.elapsed = Double(parts[5].replacingOccurrences(of: ",", with: ".")) ?? 0
        snap.elapsedTimestamp = Date().timeIntervalSince1970
        snap.playbackRate = snap.isPlaying ? 1.0 : 0.0
        snap.isShuffling = parts[7].lowercased() == "true"
        snap.repeatMode = parts[8].lowercased() == "true" ? "all" : "off"
        snap.appName = "Spotify"
        snap.bundleID = "com.spotify.client"

        let artURL = parts[6]
        let key = "\(snap.title)|\(snap.artist)|\(artURL)"
        if let cached = artworkCache[key] {
            snap.artworkBase64 = cached.base64
            snap.artworkColorHex = cached.primary
            snap.artworkSecondaryHex = cached.secondary
        } else if let url = URL(string: artURL), artURL.hasPrefix("http") {
            if let data = try? Data(contentsOf: url) {
                let art = processArtwork(data: data, key: key)
                snap.artworkBase64 = art.base64
                snap.artworkColorHex = art.primary
                snap.artworkSecondaryHex = art.secondary
            }
        } else {
            snap.artworkColorHex = "#1DB954"
            snap.artworkSecondaryHex = "#15803D"
        }
        return snap
    }

    private func queryAppleMusic() -> NotchWidgetMediaSnapshot? {
        let script = """
        tell application "Music"
            set st to player state as string
            if st is "stopped" then return ""
            set t to name of current track
            set a to artist of current track
            set alb to album of current track
            set dur to duration of current track
            set pos to player position
            set shuf to shuffle enabled
            set rep to song repeat as string
            return st & "||" & t & "||" & a & "||" & alb & "||" & (dur as string) & "||" & (pos as string) & "||" & (shuf as string) & "||" & rep
        end tell
        """
        guard let out = runAppleScript(script), !out.isEmpty else { return nil }
        let parts = out.components(separatedBy: "||")
        guard parts.count >= 8, !parts[1].isEmpty else { return nil }
        var snap = NotchWidgetMediaSnapshot()
        snap.active = true
        snap.isPlaying = parts[0].lowercased() == "playing"
        snap.title = parts[1]
        snap.artist = parts[2]
        snap.album = parts[3]
        snap.duration = Double(parts[4].replacingOccurrences(of: ",", with: ".")) ?? 0
        snap.elapsed = Double(parts[5].replacingOccurrences(of: ",", with: ".")) ?? 0
        snap.elapsedTimestamp = Date().timeIntervalSince1970
        snap.playbackRate = snap.isPlaying ? 1.0 : 0.0
        snap.isShuffling = parts[6].lowercased() == "true"
        let repRaw = parts[7].lowercased()
        snap.repeatMode = repRaw.contains("one") ? "one" : repRaw.contains("all") ? "all" : "off"
        snap.appName = "Music"
        snap.bundleID = "com.apple.Music"
        snap.artworkColorHex = "#FA2D48"
        snap.artworkSecondaryHex = "#FB7185"
        return snap
    }

    @discardableResult
    private func runAppleScript(_ source: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", source]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }

    private func loadMediaRemote() {
        let path = "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"
        guard let handle = dlopen(path, RTLD_LAZY) else { return }
        mrHandle = handle
        if let sym = dlsym(handle, "MRMediaRemoteRegisterForNowPlayingNotifications") {
            fnRegister = unsafeBitCast(sym, to: MRRegisterFn.self)
        }
        if let sym = dlsym(handle, "MRMediaRemoteUnregisterForNowPlayingNotifications") {
            fnUnregister = unsafeBitCast(sym, to: MRUnregisterFn.self)
        }
        if let sym = dlsym(handle, "MRMediaRemoteGetNowPlayingInfo") {
            fnGetInfo = unsafeBitCast(sym, to: MRGetInfoFn.self)
        }
        if let sym = dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying") {
            fnGetPlaying = unsafeBitCast(sym, to: MRGetPlayingFn.self)
        }
        if let sym = dlsym(handle, "MRMediaRemoteSendCommand") {
            fnSendCommand = unsafeBitCast(sym, to: MRSendCommandFn.self)
        }
        if let sym = dlsym(handle, "MRMediaRemoteSetElapsedTime") {
            fnSetElapsed = unsafeBitCast(sym, to: MRSetElapsedFn.self)
        }
    }

    private func processArtwork(data: Data, key: String) -> (base64: String, primary: String, secondary: String) {
        if let cached = artworkCache[key] { return cached }
        guard let image = NSImage(data: data) else {
            return ("", "#34D399", "#60A5FA")
        }
        let targetSize = NSSize(width: 96, height: 96)
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 96,
            pixelsHigh: 96,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep else { return ("", "#34D399", "#60A5FA") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(origin: .zero, size: targetSize), from: .zero, operation: .copy, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72]) ?? Data()
        let base64 = jpeg.base64EncodedString()
        let (primary, secondary) = dominantColors(from: rep)
        let entry = (base64, primary, secondary)
        if artworkCache.count > 24 { artworkCache.removeAll() }
        artworkCache[key] = entry
        return entry
    }

    private func dominantColors(from rep: NSBitmapImageRep) -> (String, String) {
        var rSum: Double = 0, gSum: Double = 0, bSum: Double = 0, wSum: Double = 0
        var r2Sum: Double = 0, g2Sum: Double = 0, b2Sum: Double = 0, w2Sum: Double = 0
        let step = 6
        for y in stride(from: 4, to: rep.pixelsHigh - 4, by: step) {
            for x in stride(from: 4, to: rep.pixelsWide - 4, by: step) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let r = Double(c.redComponent), g = Double(c.greenComponent), b = Double(c.blueComponent)
                let maxC = max(r, max(g, b)), minC = min(r, min(g, b))
                let sat = maxC > 0.001 ? (maxC - minC) / maxC : 0
                let lum = 0.299 * r + 0.587 * g + 0.114 * b
                let weight = 0.15 + sat * 2.2 * (1.0 - abs(lum - 0.55))
                if x < rep.pixelsWide / 2 {
                    rSum += r * weight; gSum += g * weight; bSum += b * weight; wSum += weight
                } else {
                    r2Sum += r * weight; g2Sum += g * weight; b2Sum += b * weight; w2Sum += weight
                }
            }
        }
        func toHex(_ r: Double, _ g: Double, _ b: Double, _ w: Double, fallback: String) -> String {
            guard w > 0.01 else { return fallback }
            var rr = r / w, gg = g / w, bb = b / w
            let peak = max(rr, max(gg, bb))
            if peak < 0.55 && peak > 0.05 {
                let lift = 0.65 / peak
                rr = min(1, rr * lift); gg = min(1, gg * lift); bb = min(1, bb * lift)
            }
            return String(format: "#%02X%02X%02X", Int((rr * 255).rounded()), Int((gg * 255).rounded()), Int((bb * 255).rounded()))
        }
        let p = toHex(rSum, gSum, bSum, wSum, fallback: "#34D399")
        let s = toHex(r2Sum, g2Sum, b2Sum, w2Sum, fallback: "#60A5FA")
        return (p, s)
    }

    @available(macOS 14.2, *)
    private func startAudioTapIfAvailable() {
        let tapDesc = CATapDescription(stereoGlobalTapButExcludeProcesses: [AudioObjectID(getpid())])
        tapDesc.name = "Friday Notch Waveform"
        tapDesc.isPrivate = true
        var createdTap: AudioObjectID = kAudioObjectUnknown
        guard AudioHardwareCreateProcessTap(tapDesc, &createdTap) == noErr, createdTap != kAudioObjectUnknown else {
            return
        }
        var tapUUID: CFString = "" as CFString
        var uuidSize = UInt32(MemoryLayout<CFString>.size)
        var uuidAddr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(createdTap, &uuidAddr, 0, nil, &uuidSize, &tapUUID) == noErr else {
            AudioHardwareDestroyProcessTap(createdTap)
            return
        }
        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "FridayNotchWidgetTapAgg",
            kAudioAggregateDeviceUIDKey: "friday.notch.tap.\(UUID().uuidString)",
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUUID as String]],
            kAudioAggregateDeviceIsPrivateKey: true,
        ]
        var createdAgg: AudioObjectID = kAudioObjectUnknown
        guard AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &createdAgg) == noErr else {
            AudioHardwareDestroyProcessTap(createdTap)
            return
        }
        var procID: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, createdAgg, queue) { [weak self] _, inInputData, _, _, _ in
            self?.ingestAudioBuffer(inInputData)
        }
        guard status == noErr, let procID else {
            AudioHardwareDestroyAggregateDevice(createdAgg)
            AudioHardwareDestroyProcessTap(createdTap)
            return
        }
        guard AudioDeviceStart(createdAgg, procID) == noErr else {
            AudioDeviceDestroyIOProcID(createdAgg, procID)
            AudioHardwareDestroyAggregateDevice(createdAgg)
            AudioHardwareDestroyProcessTap(createdTap)
            return
        }
        tapID = createdTap
        aggregateID = createdAgg
        ioProcID = procID
    }

    private func ingestAudioBuffer(_ listPtr: UnsafePointer<AudioBufferList>) {
        let buf = listPtr.pointee.mBuffers
        guard let raw = buf.mData, buf.mDataByteSize >= 128 else { return }
        let count = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
        let samples = raw.assumingMemoryBound(to: Float.self)
        let strideLen = max(1, count / 5)
        var nextBands = [Double](repeating: 0.14, count: 5)
        for b in 0..<5 {
            let start = b * strideLen
            let end = min(count, start + strideLen)
            var sumSq: Float = 0
            if end > start {
                vDSP_svesq(samples + start, 1, &sumSq, vDSP_Length(end - start))
            }
            let rms = sqrt(Double(sumSq) / Double(max(1, end - start)))
            let scaled = min(1.0, max(0.14, pow(rms * 5.2, 0.72)))
            nextBands[b] = scaled
        }
        lock.lock()
        for i in 0..<5 {
            liveBands[i] = liveBands[i] * 0.45 + nextBands[i] * 0.55
        }
        liveBandAge = ProcessInfo.processInfo.systemUptime
        lock.unlock()
    }

    private func stopAudioTap() {
        if let procID = ioProcID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        ioProcID = nil
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = kAudioObjectUnknown
        }
        if #available(macOS 14.2, *), tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
    }
}
