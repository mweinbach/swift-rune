import Foundation

/// AVKit can announce a start after a cancellation, and accepts asynchronous
/// stop requests that have no completion handler. The delegate decides when a
/// picture is actually floating. All platform effects run outside these locks.
enum ApplePiP {
    enum Phase: Equatable, Sendable {
        case detached
        case preparing(startWhenPossible: Bool)
        case ready
        case starting(cancel: Bool)
        case active(possible: Bool)
        case stopping(possible: Bool, acknowledged: Bool)

        var isActive: Bool {
            switch self {
            case .active, .stopping: true
            default: false
            }
        }

        var canEnter: Bool {
            switch self {
            case .ready, .starting, .active(true), .stopping(true, _): true
            default: false
            }
        }

        var pinsPlayer: Bool {
            if case .preparing(let start) = self { return start }
            return suppressesStallRecovery
        }

        var suppressesStallRecovery: Bool {
            switch self {
            case .starting, .active, .stopping: true
            default: false
            }
        }

        var isStopping: Bool {
            if case .stopping = self { return true }
            return false
        }

        func canEnter(kind: MediaKind, playbackEnabled: Bool, failed: Bool, supported: Bool) -> Bool {
            kind == .video && playbackEnabled && !failed && supported && canEnter
        }

        static func idle(_ possible: Bool) -> Self {
            possible ? .ready : .preparing(startWhenPossible: false)
        }
    }

    enum Event: Equatable, Sendable {
        case attached(possible: Bool), possibleChanged(Bool)
        case requestStart, requestStop, didStart, willStop
        case didStop(possible: Bool), failedToStart(possible: Bool)
        case restoreUI, stopTimedOut, detached
    }

    enum Effect: Equatable, Sendable {
        case startController, stopController, recycleController
        case syncPlayback, unpark, maybePark, resetStall, wakeViews
    }

    static func step(_ phase: inout Phase, _ event: Event) -> Effects<Effect> {
        let before = phase
        var out = Effects<Effect>()
        switch event {
        case .detached:
            phase = .detached
            if before.isActive || before.canEnter { out.push(.wakeViews) }
        case .attached(let possible):
            if phase != .detached { return step(&phase, .possibleChanged(possible)) }
            phase = .idle(possible)
            if possible { out.push(.wakeViews) }
        case .possibleChanged(let possible):
            switch phase {
            case .preparing(let start) where possible:
                if start {
                    phase = .starting(cancel: false)
                    out.push(.resetStall)
                    out.push(.startController)
                } else {
                    phase = .ready
                }
            case .ready where !possible:
                phase = .preparing(startWhenPossible: false)
            case .active:
                phase = .active(possible: possible)
            case .stopping(_, let acknowledged):
                phase = .stopping(possible: possible, acknowledged: acknowledged)
            default: break
            }
            if before != phase { out.push(.wakeViews) }
        case .requestStart:
            switch phase {
            case .preparing(false):
                phase = .preparing(startWhenPossible: true)
                out.push(.unpark)
            case .ready:
                phase = .starting(cancel: false)
                out.push(.unpark)
                out.push(.resetStall)
                out.push(.startController)
            case .starting:
                phase = .starting(cancel: false)
            default: break
            }
        case .requestStop:
            switch phase {
            case .preparing(true):
                phase = .preparing(startWhenPossible: false)
                out.push(.maybePark)
            case .starting:
                phase = .starting(cancel: true)
            case .active(let possible):
                phase = .stopping(possible: possible, acknowledged: false)
                out.push(.stopController)
            case .stopping(_, false):
                out.push(.stopController)
            default: break
            }
        case .didStart:
            if before.isActive { return .none }
            out.push(.unpark)
            out.push(.resetStall)
            if before == .starting(cancel: true) {
                phase = .stopping(possible: true, acknowledged: false)
                out.push(.stopController)
            } else {
                phase = .active(possible: true)
            }
            out.push(.wakeViews)
        case .willStop, .restoreUI:
            if case .stopping(let possible, _) = phase {
                phase = .stopping(possible: possible, acknowledged: true)
            } else if event == .willStop, case .active(let possible) = phase {
                phase = .stopping(possible: possible, acknowledged: true)
            }
            if event == .restoreUI { out.push(.wakeViews) }
        case .didStop(let possible), .failedToStart(let possible):
            if before == .detached { return .none }
            phase = .idle(possible)
            if case .didStop = event {
                if before.isActive { out.push(.syncPlayback) }
                out.push(.resetStall)
            }
            out.push(.maybePark)
            if before.isActive || before.canEnter != phase.canEnter { out.push(.wakeViews) }
        case .stopTimedOut:
            if case .stopping(_, false) = phase { out.push(.recycleController) }
        }
        return out
    }

    static func layerBounds(_ size: (UInt32, UInt32)?) -> SIMD2<Double> {
        guard let (w, h) = size, w > 0, h > 0 else { return SIMD2(320, 180) }
        return SIMD2(Double(w), Double(h))
    }

    struct PlaybackSnapshot {
        var controlPlaying: Bool
        var controlPaused: Bool
        var hasPendingControl: Bool
        var appliedRate: Float?
        var desiredRate: Float
        var hasPendingSeek: Bool
        var avWaiting: Bool
        var avPaused: Bool
        var avPlaying: Bool
        var avRate: Float
        var didPlayToEnd: Bool
        var current: Double
        var duration: Double
    }

    enum PlaybackSync: Equatable {
        case none, pause, play(rate: Float)
    }

    /// An AVKit transport edit is authoritative once Rune's last request has
    /// been applied. Buffering, EOS and in-flight seeks can all look paused.
    static func classify(_ snapshot: PlaybackSnapshot) -> PlaybackSync {
        let s = snapshot
        guard !s.hasPendingControl, !s.hasPendingSeek, !s.avWaiting, let applied = s.appliedRate else { return .none }
        if s.controlPlaying && applied > 0 && s.desiredRate > 0 {
            let check = AppleVideoPlayback.classify(waiting: s.avWaiting, paused: s.avPaused, rate: s.avRate,
                                                     didPlayToEnd: s.didPlayToEnd,
                                                     current: s.current, duration: s.duration)
            return check == .resume ? .pause : .none
        }
        if s.controlPaused && applied == 0 && s.desiredRate == 0 &&
            s.avPlaying && s.avRate.isFinite && s.avRate > 0 {
            return .play(rate: s.avRate)
        }
        return .none
    }

    @discardableResult
    static func apply(_ sync: PlaybackSync, to control: inout VideoPhases.PhaseControl, current: Double) -> Bool {
        let rate: Float
        let event: VideoPhases.PhaseEvent
        switch sync {
        case .pause where control.isPlaying:
            rate = 0
            event = .pause
        case .play(let speed) where control.run == .paused:
            rate = speed
            event = .play
        default: return false
        }
        if current.isFinite && current >= 0 { control.time = control.clampTime(current) }
        _ = VideoPhases.phaseStep(&control, event)
        if case .ready(let created, let muted, let volume, _, let settle, let shown) = control.stage {
            control.stage = .ready(created: created, muted: muted, volume: volume, rate: rate, settle: settle, shown: shown)
        }
        control.generation &+= 1
        return true
    }

    /// This lock is always a leaf. Hold it only for the phase transition and
    /// the matching fallback epoch, never across an AVKit or application call.
    final class Slot: @unchecked Sendable {
        private let lock = NSLock()
        private var state = Phase.detached
        private var interested = false
        private var epoch: UInt64 = 0
        private var armed: UInt64 = 0
        var phase: Phase { lock.withLock { state } }
        var isInterested: Bool { lock.withLock { interested } }
        var stopEpoch: UInt64 { lock.withLock { epoch } }
        func markInterested() { lock.withLock { interested = true } }

        func armStopFallback(epoch requested: UInt64) -> Bool {
            lock.withLock {
                guard requested != 0, requested == epoch, requested != armed, state.isStopping else { return false }
                armed = requested
                return true
            }
        }

        func step(_ event: Event) -> Effects<Effect> {
            lock.withLock {
                let stopping = state.isStopping
                let effects = ApplePiP.step(&state, event)
                if stopping != state.isStopping { epoch &+= 1 }
                return effects
            }
        }
    }
}
