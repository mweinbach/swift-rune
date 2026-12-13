import Foundation

/// Shared by AVPlayer callbacks and deterministic playback tests. All wall
/// times are monotonic seconds. Media timestamps are seconds in the clip.
enum AppleVideoPlayback {
    static let resumeRetryInterval = 0.1
    static let stallNudgeDelay = 0.2
    static let stallRecreateDelay = 0.65
    static let maxPrerollGrace = 4.0
    static let maxStallRecreates = 2
    static let seekSettleTimeout = 2.0
    static let maxSeekRetries = 3
    private static let progressEpsilon = 1e-4
    private static let shortClipEnd = 0.1

    enum PlaybackCheck { case running, ended, resume }

    static func classify(waiting: Bool, paused: Bool, rate: Float, didPlayToEnd: Bool,
                         current: Double, duration: Double) -> PlaybackCheck {
        guard !waiting && paused && rate == 0 else { return .running }
        let end = didPlayToEnd && (current > 0 || (0...shortClipEnd).contains(duration))
        return end || nearClipEnd(current, duration: duration) ? .ended : .resume
    }

    static func nearClipEnd(_ current: Double, duration: Double) -> Bool {
        current.isFinite && duration.isFinite && duration > 0 && current > 0 &&
            current >= max(duration - 0.1, duration * 0.9)
    }

    static func resumeDue(last: Double?, now: Double) -> Bool {
        last.map { now - $0 >= resumeRetryInterval } ?? true
    }

    struct PendingSeek: Equatable {
        let seq: UInt64
        let target: Double
        let exact: Bool
        var started: Double
        var playAfter: Float?
        var retries = 0
    }

    enum SeekDecision: Equatable {
        case ignore
        case retry(seq: UInt64, target: Double, exact: Bool)
        case done(playAfter: Float?, floor: Double, drifted: Bool)
    }

    struct ExpiredSeek: Equatable {
        let playAfter: Float?
        let floor: Double
        let exact: Bool
    }

    /// A seek may initially expose frames at an earlier keyframe. Keep the
    /// advertised clock at the requested target during that preroll.
    struct PlaybackFloor {
        let target: Double
        let allowEarlyUnlock: Bool
        private var lastPTS: Double?
        private var forwardFrames = 0

        init?(target: Double, allowEarlyUnlock: Bool) {
            guard target.isFinite, target > 0 else { return nil }
            self.target = target
            self.allowEarlyUnlock = allowEarlyUnlock
        }

        mutating func noteFrame(_ pts: Double) -> Bool {
            guard pts.isFinite else { return false }
            guard let lastPTS else { self.lastPTS = pts; return false }
            guard pts - lastPTS >= progressEpsilon else { return false }
            self.lastPTS = pts
            if pts >= target { return true }
            if allowEarlyUnlock {
                forwardFrames += 1
                return forwardFrames >= 2
            }
            return false
        }

        func caughtUp(raw: Double?, current: Double?) -> Bool {
            guard let raw, raw.isFinite, let current, current.isFinite else { return false }
            return raw >= target && current >= target
        }
    }

    static func resolveSeek(_ pending: inout PendingSeek?, seq: UInt64, finished: Bool,
                            current: Double, duration: Double, frameDuration: Double?, now: Double) -> SeekDecision {
        guard var active = pending, active.seq == seq else { return .ignore }
        let clamped = max(0, duration.isFinite && duration > 0 ? min(active.target, duration) : active.target)
        let tolerance = max(0.05, frameDuration.flatMap { $0.isFinite ? $0 : nil } ?? 0)
        let drifted = active.exact && finished && (current.isFinite ? abs(clamped - current) : clamped) > tolerance
        if (!finished || drifted) && active.retries < maxSeekRetries {
            active.retries += 1
            active.started = now
            pending = active
            return .retry(seq: seq, target: clamped, exact: active.exact)
        }
        pending = nil
        return .done(playAfter: active.playAfter, floor: active.exact || !current.isFinite ? clamped : max(0, current),
                     drifted: active.exact && (!finished || drifted))
    }

    static func expireSeek(_ pending: inout PendingSeek?, now: Double) -> ExpiredSeek? {
        guard let active = pending, now - active.started >= seekSettleTimeout else { return nil }
        pending = nil
        return ExpiredSeek(playAfter: active.playAfter, floor: active.target.isFinite ? max(0, active.target) : 0,
                           exact: active.exact)
    }

    static func useCurrentForQuery(raw: Double?, current: Double?, playing: Bool) -> Bool {
        guard let current, current.isFinite else { return false }
        guard let raw, raw.isFinite else { return true }
        return (raw <= 0 && current > 0) || (playing && raw < current)
    }

    private static func positive(_ time: Double?) -> Double {
        guard let time, time.isFinite, time > 0 else { return 0 }
        return time
    }

    static func frameTime(raw: Double?, current: Double?, playing: Bool, floor: Double?) -> Double {
        if playing { return max(positive(raw), positive(current), positive(floor)) }
        let time = positive(raw)
        return time > 0 ? time : positive(current)
    }

    static func recreateResumeTime(control: Double, current: Double, floor: Double?, shown: Double?) -> Double {
        max(positive(control), positive(current), positive(floor), positive(shown))
    }

    enum StallAction { case none, nudge, recreate }

    struct StallSample {
        var isLocalVideo: Bool
        var desiredRate: Float
        var current: Double
        var rawItemTime: Double?
        var duration: Double
        var didPlayToEnd: Bool
        var pipActive: Bool
        var now: Double
    }

    struct StallTracker {
        private var anchor: (position: Double, time: Double)?
        private var runStart: Double?
        private var prerollPosition: Double?
        private var prerollSince: Double?
        private var nudged = false
        private(set) var recreates = 0

        mutating func setRecreates(_ count: Int) {
            recreates = min(max(0, count), maxStallRecreates)
        }

        private mutating func resetProgress() {
            prerollPosition = nil
            prerollSince = nil
            nudged = false
        }

        mutating func noteStart(current: Double, now: Double) {
            let position = positive(current)
            anchor = (position, now)
            runStart = position
            resetProgress()
        }

        mutating func notePaused() {
            noteSeekStarted()
            recreates = 0
        }

        mutating func noteSeekStarted() {
            anchor = nil
            runStart = nil
            resetProgress()
        }

        @discardableResult
        mutating func noteFrame(_ pts: Double, now: Double) -> Bool {
            guard pts.isFinite, let anchor, pts - anchor.position >= progressEpsilon else { return false }
            self.anchor = (pts, now)
            resetProgress()
            if let runStart, pts - runStart >= 0.25 { recreates = 0 }
            return true
        }

        mutating func observe(_ sample: StallSample) -> StallAction {
            if sample.pipActive {
                noteSeekStarted()
                return .none
            }
            guard sample.isLocalVideo, sample.desiredRate > 0, sample.desiredRate.isFinite, sample.current.isFinite,
                  !sample.didPlayToEnd, !nearClipEnd(sample.current, duration: sample.duration),
                  !(sample.duration > 0 && sample.duration <= shortClipEnd) else { return .none }
            guard let anchor else {
                noteStart(current: sample.current, now: sample.now)
                return .none
            }
            if noteFrame(sample.current, now: sample.now) { return .none }
            let scale = 1 / Double(min(1, max(0.01, sample.desiredRate)))
            let recreateDelay = stallRecreateDelay * scale
            let ramp = sample.rawItemTime.flatMap { $0.isFinite && $0 < anchor.position ? $0 : nil }
                ?? (sample.current < anchor.position ? sample.current : nil)
            if let position = ramp {
                let since = prerollSince ?? sample.now
                prerollSince = since
                if sample.now - since < max(maxPrerollGrace, recreateDelay) {
                    if let previous = prerollPosition, position - previous >= progressEpsilon {
                        prerollPosition = position
                        self.anchor = (anchor.position, sample.now)
                        nudged = false
                        return .none
                    }
                    if prerollPosition == nil || position < (prerollPosition ?? position) {
                        prerollPosition = position
                    }
                }
            } else {
                prerollPosition = nil
                prerollSince = nil
            }
            let elapsed = sample.now - anchor.time
            if elapsed >= recreateDelay && recreates < maxStallRecreates {
                recreates += 1
                self.anchor = nil
                resetProgress()
                return .recreate
            }
            if !nudged && elapsed >= stallNudgeDelay * scale {
                nudged = true
                return .nudge
            }
            return .none
        }
    }
}
