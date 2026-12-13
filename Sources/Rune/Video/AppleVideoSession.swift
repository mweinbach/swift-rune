import Foundation

/// Control state of one native AVPlayer. Every mutation runs under Player's
/// state lock. AVFoundation work follows after the lock has been released.
struct AppleVideoSession {
    private(set) var desiredRate: Float = 0
    private(set) var pendingSeek: AppleVideoPlayback.PendingSeek?
    private(set) var floor: AppleVideoPlayback.PlaybackFloor?
    private(set) var lastResume: Double?
    private(set) var lastRaw: Double?
    private(set) var shownSinceSeek: Double?
    private(set) var lastSeekFromPlay = false
    private var sequence: UInt64 = 0
    var didPlayToEnd = false
    var stalls = AppleVideoPlayback.StallTracker()
    var createdAt: Double?

    enum Command: Equatable {
        case none, pause, start(Float)
        case seek(seq: UInt64, at: Double, exact: Bool)
        case recreate(at: Double), ended
    }

    mutating func setRate(_ rate: Float, current: Double, now: Double, force: Bool = false) -> Command {
        let next = rate.isFinite ? max(rate, 0) : 0
        if !force && next == desiredRate { return .none }
        desiredRate = next
        lastRaw = nil
        if next == 0 {
            lastResume = nil
            pendingSeek?.playAfter = nil
            stalls.notePaused()
            return .pause
        }
        didPlayToEnd = false
        if pendingSeek != nil {
            pendingSeek?.playAfter = next
            lastSeekFromPlay = true
            return .none
        }
        let position = max(current.isFinite ? current : 0, floor?.target ?? 0)
        if floor == nil || position > (floor?.target ?? 0) {
            floor = .init(target: position, allowEarlyUnlock: false)
        }
        lastResume = now
        stalls.noteStart(current: position, now: now)
        return .start(next)
    }

    mutating func beginStep() {
        sequence &+= 1
        pendingSeek = nil
        floor = nil
        lastRaw = nil
        lastResume = nil
        shownSinceSeek = nil
        lastSeekFromPlay = false
        didPlayToEnd = false
        desiredRate = 0
        stalls.notePaused()
    }

    mutating func seek(to target: Double, exact: Bool, playAfter: Float?, now: Double) -> Command {
        sequence &+= 1
        let at = target.isFinite ? max(0, target) : 0
        desiredRate = playAfter.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0
        didPlayToEnd = false
        floor = nil
        lastRaw = nil
        lastResume = nil
        shownSinceSeek = nil
        lastSeekFromPlay = desiredRate > 0
        pendingSeek = .init(seq: sequence, target: at, exact: exact, started: now,
                            playAfter: lastSeekFromPlay ? desiredRate : nil)
        stalls.noteSeekStarted()
        return .seek(seq: sequence, at: at, exact: exact)
    }

    mutating func seekDone(seq: UInt64, finished: Bool, current: Double, duration: Double,
                           frameDuration: Double?, stillPlaying: Bool, now: Double) -> Command {
        let decision = AppleVideoPlayback.resolveSeek(&pendingSeek, seq: seq, finished: finished,
                                                      current: current, duration: duration,
                                                      frameDuration: frameDuration, now: now)
        switch decision {
        case .ignore: return .none
        case .retry(let seq, let at, let exact): return .seek(seq: seq, at: at, exact: exact)
        case .done(let playAfter, let target, let drifted):
            floor = .init(target: target, allowEarlyUnlock: drifted)
            lastRaw = nil
            guard playAfter != nil && stillPlaying && desiredRate > 0 else { return .none }
            lastResume = now
            stalls.noteStart(current: target, now: now)
            return .start(desiredRate)
        }
    }

    mutating func expireSeek(current: Double, now: Double) -> Command {
        guard let expired = AppleVideoPlayback.expireSeek(&pendingSeek, now: now) else { return .none }
        let at = current.isFinite ? max(current, 0) : 0
        let target = expired.exact ? expired.floor : at
        floor = .init(target: target, allowEarlyUnlock: true)
        lastRaw = nil
        guard expired.playAfter != nil && desiredRate > 0 else { return .none }
        lastResume = now
        stalls.noteStart(current: max(target, at), now: now)
        return .start(desiredRate)
    }

    mutating func noteFrame(_ pts: Double, now: Double) {
        shownSinceSeek = pts
        lastSeekFromPlay = false
        if desiredRate > 0 && floor?.noteFrame(pts) == true { floor = nil }
        stalls.noteFrame(pts, now: now)
    }

    mutating func frameTime(raw: Double?, current: Double?) -> Double {
        if let pendingSeek { return pendingSeek.target }
        lastRaw = raw
        let playing = desiredRate > 0
        if playing && floor?.caughtUp(raw: raw, current: current) == true { floor = nil }
        return AppleVideoPlayback.frameTime(raw: raw, current: current, playing: playing, floor: floor?.target)
    }

    mutating func inspect(waiting: Bool, paused: Bool, rate: Float, current: Double, duration: Double,
                          localVideo: Bool, pip: ApplePiP.Phase, now: Double) -> Command {
        guard pendingSeek == nil, desiredRate > 0 else { return .none }
        let check = AppleVideoPlayback.classify(waiting: waiting, paused: paused, rate: rate,
                                                didPlayToEnd: didPlayToEnd, current: current, duration: duration)
        if check == .ended { return .ended }
        if check == .resume || (!waiting && !paused && rate > 0) { didPlayToEnd = false }
        let action = stalls.observe(.init(isLocalVideo: localVideo, desiredRate: desiredRate,
                                          current: current, rawItemTime: lastRaw, duration: duration,
                                          didPlayToEnd: didPlayToEnd && (waiting || paused || rate == 0),
                                          pipActive: pip.suppressesStallRecovery, now: now))
        if action == .recreate && !pip.pinsPlayer {
            return .recreate(at: AppleVideoPlayback.recreateResumeTime(
                control: 0, current: current, floor: floor?.target, shown: shownSinceSeek))
        }
        let retry = check == .resume && !pip.suppressesStallRecovery &&
            AppleVideoPlayback.resumeDue(last: lastResume, now: now)
        if retry || (action == .nudge && check == .running) {
            lastResume = now
            return .start(desiredRate)
        }
        return .none
    }

    mutating func adoptedPiPTransport(_ sync: ApplePiP.PlaybackSync, current: Double, now: Double) {
        switch sync {
        case .none: return
        case .pause:
            desiredRate = 0
            lastResume = nil
            stalls.notePaused()
        case .play(let rate):
            desiredRate = rate
            lastResume = now
            stalls.noteStart(current: current, now: now)
            didPlayToEnd = false
        }
        lastRaw = nil
        floor = nil
    }
}

extension AppleVideoSession {
    /// A seek started while paused owns the player until a frame arrives.
    /// A scrub interrupted by pausing playback can give up its decoder at once.
    func evictable(playing: Bool, hasPlayer: Bool, isAudio: Bool, loading: Bool,
                   pendingControl: Bool, settle: VideoPhases.Settle,
                   pip: ApplePiP.Phase, now: Double) -> Bool {
        guard !playing, hasPlayer, !pip.pinsPlayer else { return false }
        if isAudio { return !pendingControl && !loading && !settle.isWaiting }
        if loading { return true }
        guard !pendingControl else { return false }
        if !settle.isWaiting { return true }
        return (!settle.snapping && lastSeekFromPlay) || now - settle.since > VideoPhases.seekPatienceSeconds
    }

    enum ParkingAction { case keep, unpark, release }

    /// A paused visible clip keeps its own decoder warm when the next frame
    /// is pulled. Active audio, pending seeks and floating windows survive.
    func parkedAction(active: Bool, keepActive: Bool, playing: Bool, hasPlayer: Bool, isAudio: Bool,
                      loading: Bool, pendingControl: Bool, settle: VideoPhases.Settle,
                      pip: ApplePiP.Phase, now: Double) -> ParkingAction {
        if active { return keepActive ? .keep : .unpark }
        if playing { return .unpark }
        if isAudio { return .keep }
        if pip.pinsPlayer || !hasPlayer { return .unpark }
        return evictable(playing: playing, hasPlayer: hasPlayer, isAudio: isAudio, loading: loading,
                         pendingControl: pendingControl, settle: settle, pip: pip, now: now) ? .release : .keep
    }
}
