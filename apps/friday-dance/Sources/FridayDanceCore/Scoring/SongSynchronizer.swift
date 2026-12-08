import Foundation

public struct SongSynchronizer: Sendable {
    public let song: DanceSong

    public init(song: DanceSong) {
        self.song = song
    }

    public func frame(at time: Double) -> DanceFrame? {
        let frames = song.frames
        guard !frames.isEmpty else { return nil }
        if time <= frames[0].time { return frames[0] }
        if time >= frames[frames.count - 1].time { return frames[frames.count - 1] }

        var lo = 0
        var hi = frames.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if frames[mid].time < time {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        if lo == 0 { return frames[0] }
        let prev = frames[lo - 1]
        let curr = frames[lo]
        return abs(prev.time - time) <= abs(curr.time - time) ? prev : curr
    }

    public func coachPose3D(at time: Double) -> Pose3D {
        let frames = song.frames
        guard !frames.isEmpty else { return Pose3D() }
        if time <= frames[0].time {
            return frames[0].pose3D ?? Pose3D.from2DFallback(frames[0].raw2D, aspect: song.referenceAspect)
        }
        if time >= frames[frames.count - 1].time {
            let last = frames[frames.count - 1]
            return last.pose3D ?? Pose3D.from2DFallback(last.raw2D, aspect: song.referenceAspect)
        }

        var lo = 0
        var hi = frames.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if frames[mid].time < time {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        let f0 = frames[max(0, lo - 1)]
        let f1 = frames[lo]
        let p0 = f0.pose3D ?? Pose3D.from2DFallback(f0.raw2D, aspect: song.referenceAspect)
        let p1 = f1.pose3D ?? Pose3D.from2DFallback(f1.raw2D, aspect: song.referenceAspect)
        let span = f1.time - f0.time
        guard span > 1e-5 else { return p1 }
        let alpha = Float((time - f0.time) / span)
        return Pose3D.interpolate(p0, p1, t: alpha)
    }

    public func activeLyric(at time: Double) -> (current: LyricLine?, next: LyricLine?, progress: Double) {
        for (i, line) in song.lyrics.enumerated() {
            if time >= line.start && time <= line.end {
                let nextLine = i + 1 < song.lyrics.count ? song.lyrics[i + 1] : nil
                let progress = max(0, min(1, (time - line.start) / max(0.01, line.end - line.start)))
                return (line, nextLine, progress)
            }
            if time < line.start {
                return (nil, line, 0)
            }
        }
        return (nil, nil, 0)
    }

    public func upcomingPictograms(at time: Double, window: Double = 6.0) -> [PictogramCue] {
        song.pictograms.filter { $0.time >= time - 0.35 && $0.time <= time + window }
    }

    public func activeGoldMoveIndex(at time: Double, tolerance: Double = 0.75) -> Int? {
        for (idx, gmTime) in song.goldMoveTimes.enumerated() {
            if abs(gmTime - time) <= tolerance {
                return idx
            }
        }
        return nil
    }
}
