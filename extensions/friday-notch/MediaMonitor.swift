import Accelerate
import AppKit
import CoreAudio
import Foundation

struct NotchWidgetMediaSnapshot: Equatable {
    var active: Bool = false
    var isPlaying: Bool = false
    var trackID: String = ""
    var title: String = ""
    var cleanTitle: String = ""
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
    var isFavorited: Bool = false
    var isExplicit: Bool = false
    var trackURL: String = ""
    var copiedAt: Double = 0
    var artworkFlipCount: Int = 0
    var isSourceAppFrontmost: Bool = false
    var artworkBase64: String = ""
    var artworkColorHex: String = "#2DD4BF"
    var artworkSecondaryHex: String = "#38BDF8"
    var waveform: [Double] = [0.18, 0.35, 0.52, 0.30, 0.20]

    func toJSON() -> [String: Any] {
        [
            "active": active,
            "is_playing": isPlaying,
            "track_id": trackID,
            "title": title,
            "clean_title": cleanTitle.isEmpty ? title : cleanTitle,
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
            "is_favorited": isFavorited,
            "is_explicit": isExplicit,
            "track_url": trackURL,
            "copied_at": copiedAt,
            "artwork_flip_count": artworkFlipCount,
            "is_source_app_frontmost": isSourceAppFrontmost,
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
    private var emptyPolls = 0
    private let queue = DispatchQueue(label: "friday.notch.media", qos: .utility)
    private let waveQueue = DispatchQueue(label: "friday.notch.wave", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "friday.notch.audio", qos: .userInteractive)
    private var onChange: ((NotchWidgetMediaSnapshot, Bool) -> Void)?
    private var lastTrackKey: String = ""
    private var artworkCache: [String: (base64: String, primary: String, secondary: String)] = [:]
    private var liveBands: [Double] = [0, 0, 0, 0, 0]
    private var liveBandAge: Double = 0
    private var helperDylibPath: String = ""
    private var helperCompiledAttempted = false
    private var optimisticUntil: Double = 0

    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?

    private static let helperCSource = """
    #include <CoreFoundation/CoreFoundation.h>
    #include <Foundation/Foundation.h>
    #include <dlfcn.h>
    #include <dispatch/dispatch.h>
    #include <stdio.h>
    #include <stdlib.h>

    typedef void (*MRGetInfoFn)(dispatch_queue_t, void (^)(CFDictionaryRef));
    typedef void (*MRGetPlayingFn)(dispatch_queue_t, void (^)(Boolean));
    typedef void (*MRGetClientFn)(dispatch_queue_t, void (^)(id));
    typedef Boolean (*MRSendCmdFn)(uint32_t, CFDictionaryRef);
    typedef void (*MRSetElapsedFn)(double);

    static void *mr_open(void) {
        return dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
    }

    int notch_mr_query(void) {
        @autoreleasepool {
            void *h = mr_open();
            if (!h) { printf("{}"); return 1; }
            MRGetInfoFn getInfo = (MRGetInfoFn)dlsym(h, "MRMediaRemoteGetNowPlayingInfo");
            MRGetPlayingFn getPlaying = (MRGetPlayingFn)dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
            MRGetClientFn getClient = (MRGetClientFn)dlsym(h, "MRMediaRemoteGetNowPlayingClient");
            if (!getInfo) { printf("{}"); return 2; }

            dispatch_semaphore_t sem = dispatch_semaphore_create(0);
            __block NSMutableDictionary *out = [NSMutableDictionary dictionary];

            getInfo(dispatch_get_global_queue(0, 0), ^(CFDictionaryRef cfInfo) {
                NSDictionary *info = (__bridge NSDictionary *)cfInfo;
                if (info) {
                    id title = info[@"kMRMediaRemoteNowPlayingInfoTitle"];
                    id artist = info[@"kMRMediaRemoteNowPlayingInfoArtist"];
                    id album = info[@"kMRMediaRemoteNowPlayingInfoAlbum"];
                    id dur = info[@"kMRMediaRemoteNowPlayingInfoDuration"];
                    id elapsed = info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"];
                    id rate = info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"];
                    id shuffle = info[@"kMRMediaRemoteNowPlayingInfoShuffleMode"];
                    id repeat = info[@"kMRMediaRemoteNowPlayingInfoRepeatMode"];
                    id isExplicit = info[@"kMRMediaRemoteNowPlayingInfoIsExplicitTrack"];
                    id art = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
                    if (title) out[@"title"] = title;
                    if (artist) out[@"artist"] = artist;
                    if (album) out[@"album"] = album;
                    if (dur) out[@"duration"] = dur;
                    if (elapsed) out[@"elapsed"] = elapsed;
                    if (rate) out[@"playbackRate"] = rate;
                    if (shuffle) out[@"shuffleMode"] = shuffle;
                    if (repeat) out[@"repeatMode"] = repeat;
                    if (isExplicit) out[@"isExplicit"] = isExplicit;
                    const char *have = getenv("NOTCH_MR_HAVE");
                    NSString *key = [NSString stringWithFormat:@"%@|%@|%@", title ?: @"", artist ?: @"", album ?: @""];
                    BOOL known = have && [key isEqualToString:[NSString stringWithUTF8String:have]];
                    if (!known && [art isKindOfClass:[NSData class]] && [(NSData *)art length] > 0) {
                        out[@"artworkBase64"] = [(NSData *)art base64EncodedStringWithOptions:0];
                    }
                }
                dispatch_semaphore_signal(sem);
            });
            dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 1200000000LL));

            if (getPlaying) {
                getPlaying(dispatch_get_global_queue(0, 0), ^(Boolean p) {
                    out[@"isPlaying"] = @(p ? YES : NO);
                    dispatch_semaphore_signal(sem);
                });
                dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 800000000LL));
            }

            if (getClient) {
                getClient(dispatch_get_global_queue(0, 0), ^(id client) {
                    if (client) {
                        SEL bidSel = NSSelectorFromString(@"bundleIdentifier");
                        SEL nameSel = NSSelectorFromString(@"displayName");
                        if ([client respondsToSelector:bidSel]) {
                            id bid = ((id (*)(id, SEL))[client methodForSelector:bidSel])(client, bidSel);
                            if (bid) out[@"bundleID"] = bid;
                        }
                        if ([client respondsToSelector:nameSel]) {
                            id name = ((id (*)(id, SEL))[client methodForSelector:nameSel])(client, nameSel);
                            if (name) out[@"appName"] = name;
                        }
                    }
                    dispatch_semaphore_signal(sem);
                });
                dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 800000000LL));
            }

            NSData *json = [NSJSONSerialization dataWithJSONObject:out options:0 error:nil];
            if (json) {
                fwrite(json.bytes, 1, json.length, stdout);
                fflush(stdout);
            } else {
                printf("{}");
            }
            return 0;
        }
    }

    int notch_mr_cmd(void) {
        @autoreleasepool {
            void *h = mr_open();
            if (!h) return 1;
            const char *cmdEnv = getenv("NOTCH_MR_CMD");
            const char *valEnv = getenv("NOTCH_MR_VAL");
            if (!cmdEnv) return 2;
            int cmd = atoi(cmdEnv);
            if (cmd == 999 && valEnv) {
                MRSetElapsedFn setEl = (MRSetElapsedFn)dlsym(h, "MRMediaRemoteSetElapsedTime");
                if (setEl) setEl(atof(valEnv));
                return 0;
            }
            MRSendCmdFn sendCmd = (MRSendCmdFn)dlsym(h, "MRMediaRemoteSendCommand");
            if (!sendCmd) return 3;
            NSDictionary *opts = nil;
            if (cmd == 19 && valEnv) {
                opts = @{ @"kMRMediaRemoteOptionPlaybackRate": @(atof(valEnv)) };
            }
            sendCmd((uint32_t)cmd, (__bridge CFDictionaryRef)opts);
            usleep(60000);
            return 0;
        }
    }
    """

    func start(onChange: @escaping (NotchWidgetMediaSnapshot, Bool) -> Void) {
        lock.lock()
        self.onChange = onChange
        lock.unlock()

        queue.async { [weak self] in
            self?.ensureHelperCompiled()
            self?.refresh()
        }

        let poll = DispatchSource.makeTimerSource(queue: queue)
        poll.schedule(deadline: .now() + 0.6, repeating: 1.0, leeway: .milliseconds(100))
        poll.setEventHandler { [weak self] in
            self?.refresh()
        }
        pollTimer = poll
        poll.resume()

        let wave = DispatchSource.makeTimerSource(queue: waveQueue)
        wave.schedule(deadline: .now() + 0.25, repeating: .milliseconds(150), leeway: .milliseconds(30))
        wave.setEventHandler { [weak self] in
            self?.tickWaveform()
        }
        waveTimer = wave
        wave.resume()

        var outputAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &outputAddr, queue) { [weak self] _, _ in
            self?.stopAudioTap()
            self?.syncAudioTap()
        }
    }

    private func syncAudioTap() {
        guard #available(macOS 14.2, *) else { return }
        let wanted = pollTimer != nil && current().isPlaying
        if wanted, tapID == kAudioObjectUnknown {
            startAudioTapIfAvailable()
        } else if !wanted, tapID != kAudioObjectUnknown {
            stopAudioTap()
        }
    }

    private func applyOptimistic(_ action: String) {
        lock.lock()
        guard snapshot.active else { lock.unlock(); return }
        switch action {
        case "toggle": snapshot.isPlaying.toggle()
        case "play": snapshot.isPlaying = true
        case "pause": snapshot.isPlaying = false
        case "next", "previous", "prev": snapshot.elapsed = 0
        default: lock.unlock(); return
        }
        snapshot.elapsedTimestamp = Date().timeIntervalSince1970
        optimisticUntil = ProcessInfo.processInfo.systemUptime + 0.6
        let updated = snapshot
        let cb = onChange
        lock.unlock()
        cb?(updated, false)
        queue.async { [weak self] in self?.syncAudioTap() }
    }

    func stop() {
        pollTimer?.cancel()
        pollTimer = nil
        waveTimer?.cancel()
        waveTimer = nil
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

    func control(_ action: String, position: Double? = nil, speed: Double? = nil) -> [String: Any] {
        let snap = current()
        let app = snap.bundleID
        applyOptimistic(action)

        switch action {
        case "play":
            if app == "com.spotify.client" { runAppleScript("tell application \"Spotify\" to play") }
            else if app == "com.apple.Music" { runAppleScript("tell application \"Music\" to play") }
            else { sendMediaRemoteCommand(0) }
        case "pause":
            if app == "com.spotify.client" { runAppleScript("tell application \"Spotify\" to pause") }
            else if app == "com.apple.Music" { runAppleScript("tell application \"Music\" to pause") }
            else { sendMediaRemoteCommand(1) }
        case "toggle", "playpause":
            if app == "com.spotify.client" { runAppleScript("tell application \"Spotify\" to playpause") }
            else if app == "com.apple.Music" { runAppleScript("tell application \"Music\" to playpause") }
            else { sendMediaRemoteCommand(2) }
        case "next":
            if app == "com.spotify.client" { runAppleScript("tell application \"Spotify\" to next track") }
            else if app == "com.apple.Music" { runAppleScript("tell application \"Music\" to next track") }
            else { sendMediaRemoteCommand(4) }
        case "previous", "prev":
            if app == "com.spotify.client" { runAppleScript("tell application \"Spotify\" to previous track") }
            else if app == "com.apple.Music" { runAppleScript("tell application \"Music\" to previous track") }
            else { sendMediaRemoteCommand(5) }
        case "seek":
            if let pos = position {
                let clamped = max(0, snap.duration > 0 ? min(snap.duration, pos) : pos)
                if app == "com.spotify.client" {
                    runAppleScript("tell application \"Spotify\" to set player position to \(clamped)")
                } else if app == "com.apple.Music" {
                    runAppleScript("tell application \"Music\" to set player position to \(clamped)")
                } else {
                    sendMediaRemoteCommand(999, value: String(clamped))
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
            } else {
                sendMediaRemoteCommand(26)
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
            } else {
                sendMediaRemoteCommand(25)
            }
        case "favorite", "like":
            if app == "com.apple.Music" {
                runAppleScript("tell application \"Music\" to set favorited of current track to (not favorited of current track)")
            }
            lock.lock()
            snapshot.isFavorited.toggle()
            let updated = snapshot
            let cb = onChange
            lock.unlock()
            cb?(updated, false)
        case "copy_link":
            let link = resolveTrackLink(snap)
            if !link.isEmpty {
                DispatchQueue.main.async {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(link, forType: .string)
                }
            }
            lock.lock()
            snapshot.trackURL = link
            snapshot.copiedAt = Date().timeIntervalSince1970
            let updated = snapshot
            let cb = onChange
            lock.unlock()
            cb?(updated, false)
            return ["ok": true, "copied": link]
        case "speed":
            let nextRate: Double
            if let speed {
                nextRate = min(2.0, max(0.5, speed))
            } else {
                let steps: [Double] = [1.0, 1.25, 1.5, 2.0, 0.75]
                let idx = steps.firstIndex(where: { abs($0 - snap.playbackRate) < 0.08 }) ?? 0
                nextRate = steps[(idx + 1) % steps.count]
            }
            sendMediaRemoteCommand(19, value: String(nextRate))
            lock.lock()
            snapshot.playbackRate = nextRate
            let updated = snapshot
            let cb = onChange
            lock.unlock()
            cb?(updated, false)
        case "open_app":
            focusSourceAppOrTab(snap)
        default:
            return ["error": "Unknown media action '\(action)'."]
        }

        let skipped = ["next", "previous", "prev"].contains(action)
        for delay in skipped ? [0.12, 0.35, 0.7, 1.2] : [0.7] {
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.refresh() }
        }
        return ["ok": true, "action": action, "media": current().toJSON()]
    }

    private func focusSourceAppOrTab(_ snap: NotchWidgetMediaSnapshot) {
        let escapedTitle = snap.title
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let bid = snap.bundleID
        if bid == "company.thebrowser.dia", !escapedTitle.isEmpty {
            let script = """
            if application "Dia" is running then
                tell application "Dia"
                    activate
                    repeat with w in windows
                        repeat with t in tabs of w
                            if (title of t as text) contains "\(escapedTitle)" then
                                focus t
                                return true
                            end if
                        end repeat
                    end repeat
                end tell
            end if
            """
            runAppleScript(script)
            return
        }
        if bid == "com.google.Chrome", !escapedTitle.isEmpty {
            let script = """
            if application "Google Chrome" is running then
                tell application "Google Chrome"
                    activate
                    repeat with w in windows
                        set tabIndex to 0
                        repeat with t in tabs of w
                            set tabIndex to tabIndex + 1
                            if (title of t as text) contains "\(escapedTitle)" then
                                set active tab index of w to tabIndex
                                set index of w to 1
                                return true
                            end if
                        end repeat
                    end repeat
                end tell
            end if
            """
            runAppleScript(script)
            return
        }
        if bid == "com.apple.Safari" || bid == "com.apple.WebKit.GPU", !escapedTitle.isEmpty {
            let script = """
            if application "Safari" is running then
                tell application "Safari"
                    activate
                    repeat with w in windows
                        repeat with t in tabs of w
                            if (name of t as text) contains "\(escapedTitle)" then
                                set current tab of w to t
                                set index of w to 1
                                return true
                            end if
                        end repeat
                    end repeat
                end tell
            end if
            """
            runAppleScript(script)
            return
        }
        if !bid.isEmpty, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func resolveTrackLink(_ snap: NotchWidgetMediaSnapshot) -> String {
        if !snap.trackURL.isEmpty { return snap.trackURL }
        if snap.bundleID == "com.spotify.client",
           let url = runAppleScript("tell application \"Spotify\" to return spotify url of current track"),
           !url.isEmpty {
            if url.hasPrefix("spotify:track:") {
                return "https://open.spotify.com/track/" + url.replacingOccurrences(of: "spotify:track:", with: "")
            }
            return url
        }
        let query = "\(snap.title) \(snap.artist)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        return query.isEmpty ? "" : "https://music.apple.com/search?term=\(query)"
    }

    func refresh() {
        poll()
        syncAudioTap()
    }

    private func poll() {
        let frontBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""

        if let mrSnap = queryViaPerlMediaRemote(frontBundleID: frontBundleID) {
            emptyPolls = 0
            commit(mrSnap)
            return
        }

        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        if running.contains("com.spotify.client"), let spotify = querySpotify(frontBundleID: frontBundleID) {
            emptyPolls = 0
            commit(spotify)
            return
        }
        if running.contains("com.apple.Music"), let music = queryAppleMusic(frontBundleID: frontBundleID) {
            emptyPolls = 0
            commit(music)
            return
        }

        emptyPolls += 1
        guard emptyPolls >= 2 else { return }
        lock.lock()
        let wasActive = snapshot.active
        if wasActive {
            snapshot.active = false
            snapshot.isPlaying = false
            snapshot.isSourceAppFrontmost = false
            let updated = snapshot
            let cb = onChange
            lock.unlock()
            cb?(updated, false)
        } else {
            lock.unlock()
        }
    }

    private func ensureHelperCompiled() {
        guard !helperCompiledAttempted else { return }
        helperCompiledAttempted = true
        let dir = NotchWidgetSettingsStore.assetsDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("notch-mr-helper.dylib"))
        let dylib = dir.appendingPathComponent("notch-mr-helper-2.dylib")
        if FileManager.default.fileExists(atPath: dylib.path) {
            helperDylibPath = dylib.path
            return
        }
        let src = dir.appendingPathComponent("notch-mr-helper.m")
        do {
            try Self.helperCSource.write(to: src, atomically: true, encoding: .utf8)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/clang")
            proc.arguments = ["-shared", "-fobjc-arc", "-framework", "CoreFoundation", "-framework", "Foundation", src.path, "-o", dylib.path]
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            try proc.run()
            proc.waitUntilExit()
            try? FileManager.default.removeItem(at: src)
            if proc.terminationStatus == 0 {
                helperDylibPath = dylib.path
            }
        } catch {}
    }

    private func queryViaPerlMediaRemote(frontBundleID: String) -> NotchWidgetMediaSnapshot? {
        guard !helperDylibPath.isEmpty else { return nil }
        let pl = "use DynaLoader; my $h = DynaLoader::dl_load_file('\(helperDylibPath)', 0); my $s = DynaLoader::dl_find_symbol($h, 'notch_mr_query'); my $x = DynaLoader::dl_install_xsub('main::q', $s); main::q();"
        let proc = Process()
        let have = current().trackID
        if !have.isEmpty, artworkCache[have] != nil {
            var env = ProcessInfo.processInfo.environment
            env["NOTCH_MR_HAVE"] = have
            proc.environment = env
        }
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        proc.arguments = ["-e", pl]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let title = json["title"] as? String, !title.isEmpty
            else { return nil }

            var snap = current()
            let previousTrackID = snap.trackID
            snap.active = true
            snap.title = title
            snap.cleanTitle = Self.stripTitleExtras(title)
            snap.artist = (json["artist"] as? String) ?? ""
            snap.album = (json["album"] as? String) ?? ""
            snap.duration = (json["duration"] as? NSNumber)?.doubleValue ?? 0
            snap.elapsed = (json["elapsed"] as? NSNumber)?.doubleValue ?? 0
            snap.elapsedTimestamp = Date().timeIntervalSince1970
            let rate = (json["playbackRate"] as? NSNumber)?.doubleValue ?? 0
            let isPlayingFlag = (json["isPlaying"] as? Bool) ?? (rate > 0.01)
            snap.isPlaying = isPlayingFlag
            snap.playbackRate = rate > 0.01 ? rate : (snap.playbackRate > 0 ? snap.playbackRate : 1.0)
            snap.isExplicit = (json["isExplicit"] as? Bool) ?? false
            let shufInt = (json["shuffleMode"] as? NSNumber)?.intValue ?? 0
            snap.isShuffling = shufInt > 1
            let repInt = (json["repeatMode"] as? NSNumber)?.intValue ?? 0
            snap.repeatMode = repInt == 2 ? "one" : (repInt >= 3 ? "all" : "off")
            let bid = (json["bundleID"] as? String) ?? ""
            snap.bundleID = bid == "com.apple.WebKit.GPU" ? "com.apple.Safari" : bid
            snap.appName = Self.friendlyAppName(bundleID: snap.bundleID, fallback: (json["appName"] as? String) ?? "Now Playing")
            snap.isSourceAppFrontmost = !snap.bundleID.isEmpty && snap.bundleID == frontBundleID
            snap.trackID = "\(snap.title)|\(snap.artist)|\(snap.album)"
            if snap.trackID != previousTrackID {
                snap.artworkBase64 = ""
            }

            if let rawArtB64 = json["artworkBase64"] as? String,
               !rawArtB64.isEmpty,
               let artData = Data(base64Encoded: rawArtB64) {
                let art = processArtwork(data: artData, key: snap.trackID)
                snap.artworkBase64 = art.base64
                snap.artworkColorHex = art.primary
                snap.artworkSecondaryHex = art.secondary
            } else if let cached = artworkCache[snap.trackID] {
                snap.artworkBase64 = cached.base64
                snap.artworkColorHex = cached.primary
                snap.artworkSecondaryHex = cached.secondary
            } else if snap.bundleID == "com.spotify.client",
                      let raw = runAppleScript("tell application \"Spotify\" to return artwork url of current track"),
                      let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                      url.scheme == "https",
                      let data = try? Data(contentsOf: url) {
                let art = processArtwork(data: data, key: snap.trackID)
                snap.artworkBase64 = art.base64
                snap.artworkColorHex = art.primary
                snap.artworkSecondaryHex = art.secondary
            } else if snap.bundleID == "com.spotify.client" {
                snap.artworkColorHex = "#1DB954"
                snap.artworkSecondaryHex = "#15803D"
            } else if snap.bundleID == "com.apple.Music" {
                snap.artworkColorHex = "#FA2D48"
                snap.artworkSecondaryHex = "#FB7185"
            }
            return snap
        } catch {
            return nil
        }
    }

    private func sendMediaRemoteCommand(_ command: Int, value: String? = nil) {
        guard !helperDylibPath.isEmpty else { return }
        let pl = "use DynaLoader; my $h = DynaLoader::dl_load_file('\(helperDylibPath)', 0); my $s = DynaLoader::dl_find_symbol($h, 'notch_mr_cmd'); my $x = DynaLoader::dl_install_xsub('main::c', $s); main::c();"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        proc.arguments = ["-e", pl]
        var env = ProcessInfo.processInfo.environment
        env["NOTCH_MR_CMD"] = String(command)
        if let value { env["NOTCH_MR_VAL"] = value }
        proc.environment = env
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try? proc.run()
        proc.waitUntilExit()
    }

    private func commit(_ incoming: NotchWidgetMediaSnapshot) {
        lock.lock()
        let prev = snapshot
        var next = incoming
        next.waveform = prev.waveform
        next.copiedAt = prev.copiedAt
        next.artworkFlipCount = prev.artworkFlipCount
        if ProcessInfo.processInfo.systemUptime < optimisticUntil { next.isPlaying = prev.isPlaying }
        let trackKey = "\(next.title)|\(next.artist)"
        let trackChanged = next.active && !next.title.isEmpty && trackKey != lastTrackKey
        if trackChanged {
            lastTrackKey = trackKey
            next.artworkFlipCount = prev.artworkFlipCount + 1
            next.isFavorited = false
            next.trackURL = ""
        } else {
            next.isFavorited = prev.isFavorited
        }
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
        snapshot.waveform = (now - liveBandAge) < 0.6 ? liveBands : [0, 0, 0, 0, 0]
        if snapshot.duration > 0 {
            let dt = Date().timeIntervalSince1970 - snapshot.elapsedTimestamp
            if dt > 0 && dt < 3 {
                snapshot.elapsed = min(snapshot.duration, snapshot.elapsed + 0.15 * max(0.5, snapshot.playbackRate))
                snapshot.elapsedTimestamp = Date().timeIntervalSince1970
            }
        }
        let updated = snapshot
        let cb = onChange
        lock.unlock()
        cb?(updated, false)
    }

    private func querySpotify(frontBundleID: String) -> NotchWidgetMediaSnapshot? {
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
            set spUrl to spotify url of current track
            return st & "||" & t & "||" & a & "||" & alb & "||" & (dur as string) & "||" & (pos as string) & "||" & art & "||" & (shuf as string) & "||" & (rep as string) & "||" & spUrl
        end tell
        """
        guard let out = runAppleScript(script), !out.isEmpty else { return nil }
        let parts = out.components(separatedBy: "||")
        guard parts.count >= 10, !parts[1].isEmpty else { return nil }
        var snap = NotchWidgetMediaSnapshot()
        snap.active = true
        snap.isPlaying = parts[0].lowercased() == "playing"
        snap.title = parts[1]
        snap.cleanTitle = Self.stripTitleExtras(parts[1])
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
        snap.isSourceAppFrontmost = frontBundleID == "com.spotify.client"
        let spRaw = parts[9]
        snap.trackURL = spRaw.hasPrefix("spotify:track:")
            ? "https://open.spotify.com/track/" + spRaw.replacingOccurrences(of: "spotify:track:", with: "")
            : spRaw
        snap.trackID = "\(snap.title)|\(snap.artist)|\(snap.album)"

        let artURL = parts[6]
        let key = "\(snap.title)|\(snap.artist)|\(artURL)"
        if let cached = artworkCache[key] {
            snap.artworkBase64 = cached.base64
            snap.artworkColorHex = cached.primary
            snap.artworkSecondaryHex = cached.secondary
        } else if let url = URL(string: artURL), artURL.hasPrefix("http"), let data = try? Data(contentsOf: url) {
            let art = processArtwork(data: data, key: key)
            snap.artworkBase64 = art.base64
            snap.artworkColorHex = art.primary
            snap.artworkSecondaryHex = art.secondary
        } else {
            snap.artworkColorHex = "#1DB954"
            snap.artworkSecondaryHex = "#15803D"
        }
        return snap
    }

    private func queryAppleMusic(frontBundleID: String) -> NotchWidgetMediaSnapshot? {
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
        snap.cleanTitle = Self.stripTitleExtras(parts[1])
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
        snap.isSourceAppFrontmost = frontBundleID == "com.apple.Music"
        snap.artworkColorHex = "#FA2D48"
        snap.artworkSecondaryHex = "#FB7185"
        snap.trackID = "\(snap.title)|\(snap.artist)|\(snap.album)"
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
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }

    private static func stripTitleExtras(_ raw: String) -> String {
        var s = raw
        let patterns = [
            "\\s*\\((?:feat\\.|ft\\.|with |Remaster|Radio Edit|Deluxe|Bonus|Official|Live|Single Version)[^)]*\\)",
            "\\s*\\[(?:feat\\.|ft\\.|Remaster|Radio Edit|Official|Live|Explicit)[^\\]]*\\]",
            "\\s+-\\s+(?:Remaster|Radio Edit|Single Version|Live|Bonus Track|20[0-9]{2} Remaster).*$"
        ]
        for p in patterns {
            s = s.replacingOccurrences(of: p, with: "", options: [.regularExpression, .caseInsensitive])
        }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? raw : trimmed
    }

    private static func friendlyAppName(bundleID: String, fallback: String) -> String {
        switch bundleID {
        case "com.spotify.client": return "Spotify"
        case "com.apple.Music": return "Music"
        case "com.apple.Safari", "com.apple.WebKit.GPU": return "Safari"
        case "com.google.Chrome": return "Chrome"
        case "company.thebrowser.dia": return "Dia"
        case "company.thebrowser.Browser": return "Arc"
        case "com.apple.podcasts": return "Podcasts"
        default: return fallback.isEmpty ? "Now Playing" : fallback
        }
    }

    private func processArtwork(data: Data, key: String) -> (base64: String, primary: String, secondary: String) {
        if let cached = artworkCache[key] { return cached }
        guard let image = NSImage(data: data) else {
            return ("", "#2DD4BF", "#38BDF8")
        }
        let targetSize = NSSize(width: 144, height: 144)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 144,
            pixelsHigh: 144,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return ("", "#2DD4BF", "#38BDF8") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(origin: .zero, size: targetSize), from: .zero, operation: .copy, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.78]) ?? Data()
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
        let step = 8
        for y in stride(from: 6, to: rep.pixelsHigh - 6, by: step) {
            for x in stride(from: 6, to: rep.pixelsWide - 6, by: step) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let r = Double(c.redComponent), g = Double(c.greenComponent), b = Double(c.blueComponent)
                let maxC = max(r, max(g, b)), minC = min(r, min(g, b))
                let sat = maxC > 0.001 ? (maxC - minC) / maxC : 0
                let lum = 0.299 * r + 0.587 * g + 0.114 * b
                let weight = 0.15 + sat * 2.4 * (1.0 - abs(lum - 0.55))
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
            if peak < 0.58 && peak > 0.05 {
                let lift = 0.68 / peak
                rr = min(1, rr * lift); gg = min(1, gg * lift); bb = min(1, bb * lift)
            }
            return String(format: "#%02X%02X%02X", Int((rr * 255).rounded()), Int((gg * 255).rounded()), Int((bb * 255).rounded()))
        }
        return (toHex(rSum, gSum, bSum, wSum, fallback: "#2DD4BF"), toHex(r2Sum, g2Sum, b2Sum, w2Sum, fallback: "#38BDF8"))
    }

    @available(macOS 14.2, *)
    private func startAudioTapIfAvailable() {
        let system = AudioObjectID(kAudioObjectSystemObject)
        func property<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T, qualifier: UnsafeRawPointer? = nil, qualifierSize: UInt32 = 0) -> Bool {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var size = UInt32(MemoryLayout<T>.size)
            return AudioObjectGetPropertyData(object, &address, qualifierSize, qualifier, &size, &value) == noErr
        }
        var pid = getpid()
        var selfObject = AudioObjectID(kAudioObjectUnknown)
        _ = property(system, kAudioHardwarePropertyTranslatePIDToProcessObject, &selfObject, qualifier: &pid, qualifierSize: UInt32(MemoryLayout<pid_t>.size))
        var outputDevice = AudioObjectID(kAudioObjectUnknown)
        var outputUID: Unmanaged<CFString>?
        guard property(system, kAudioHardwarePropertyDefaultSystemOutputDevice, &outputDevice),
              property(outputDevice, kAudioDevicePropertyDeviceUID, &outputUID),
              let output = outputUID?.takeRetainedValue() as String?
        else { return }

        let tapDesc = CATapDescription(stereoGlobalTapButExcludeProcesses: selfObject == kAudioObjectUnknown ? [] : [selfObject])
        tapDesc.uuid = UUID()
        tapDesc.name = "Friday Notch Waveform"
        tapDesc.muteBehavior = .unmuted
        tapDesc.isPrivate = true
        var createdTap: AudioObjectID = kAudioObjectUnknown
        guard AudioHardwareCreateProcessTap(tapDesc, &createdTap) == noErr, createdTap != kAudioObjectUnknown else { return }
        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Friday Notch Waveform",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: output,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: tapDesc.uuid.uuidString]],
        ]
        var createdAgg: AudioObjectID = kAudioObjectUnknown
        guard AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &createdAgg) == noErr else {
            AudioHardwareDestroyProcessTap(createdTap)
            return
        }
        var procID: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, createdAgg, audioQueue) { [weak self] _, inInputData, _, _, _ in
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
        var nextBands = [Double](repeating: 0, count: 5)
        for b in 0..<5 {
            let start = b * strideLen
            let end = min(count, start + strideLen)
            var sumSq: Float = 0
            if end > start {
                vDSP_svesq(samples + start, 1, &sumSq, vDSP_Length(end - start))
            }
            let rms = sqrt(Double(sumSq) / Double(max(1, end - start)))
            nextBands[b] = min(1.0, rms * 5)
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
