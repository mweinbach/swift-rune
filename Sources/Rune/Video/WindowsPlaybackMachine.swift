import Foundation

extension WindowsVideoState {
    public enum SeekMode: Sendable, Equatable {
        case exact, keyframe
    }

    /// Positions stay unwrapped across a loop. Conversion back into clip
    /// coordinates happens at the player boundary.
    public enum Phase: Sendable, Equatable {
        case idle(at: Double, seek: SeekMode?)
        case opening(at: Double, play: Bool, seeking: Bool)
        case buffering(at: Double, play: Bool, seeking: Bool)
        case playing(clock: Anchor)
        case paused(at: Double)
        case ended(at: Double)
        case failed

        public init() { self = .idle(at: 0, seek: nil) }

        public var isSeeking: Bool {
            switch self {
            case .idle(_, .some), .opening(_, _, true), .buffering(_, _, true): return true
            default: return false
            }
        }

        var clock: Anchor? {
            guard case .playing(let value) = self else { return nil }
            return value
        }

        var pictureTarget: Double? {
            guard case .buffering(let at, _, _) = self else { return nil }
            return at
        }
    }

    public enum Event: Sendable, Equatable {
        case open(play: Bool)
        case opened
        case failed
        case shown(pts: Double, target: Double, lead: Double, rate: Double)
        case play(target: Double, lead: Double, rate: Double)
        case pause(at: Double)
        case seek(to: Double, exact: Bool)
        case step(to: Double)
        case rate(target: Double, rate: Double)
        case stalled(at: Double)
        case ended(at: Double)
        case resumed(target: Double, at: Double, lead: Double)
        case released(at: Double)
        case synced(clock: Anchor)
    }

    public enum Effect: Sendable, Equatable {
        case open(at: Double, exact: Bool)
        case seek(to: Double, exact: Bool)
        case clock(Anchor?)
    }

    /// Reduce a control or decoder event under the player's lock. Native
    /// output, seeks, and endpoint work consume the resulting effects later.
    @discardableResult
    public static func step(_ phase: inout Phase, _ event: Event) -> [Effect] {
        func playing(_ at: Double, _ pts: Double, _ lead: Double, _ rate: Double) -> [Effect] {
            let clock = Anchor(at: at, pos: pts + lead, rate: rate)
            phase = .playing(clock: clock)
            return [.clock(clock)]
        }
        switch (phase, event) {
        case (.failed, _): return []
        case (_, .failed):
            phase = .failed
            return [.clock(nil)]
        case let (.idle(at, seek), .open(play)):
            phase = .opening(at: at, play: play, seeking: seek != nil)
            return [.open(at: at, exact: seek != .keyframe)]
        case let (.opening(at, play, seeking), .opened):
            phase = .buffering(at: at, play: play, seeking: seeking)
        case let (.buffering(_, play, _), .shown(pts, target, lead, rate)):
            if play { return playing(target, pts, lead, rate) }
            phase = .paused(at: pts)
        case let (.opening(at, _, seeking), .play):
            phase = .opening(at: at, play: true, seeking: seeking)
        case let (.buffering(at, _, seeking), .play):
            phase = .buffering(at: at, play: true, seeking: seeking)
        case let (.paused(at), .play(target, lead, rate)):
            return playing(target, at, lead, rate)
        case let (.opening(at, _, seeking), .pause):
            phase = .opening(at: at, play: false, seeking: seeking)
        case let (.buffering(at, _, seeking), .pause):
            phase = .buffering(at: at, play: false, seeking: seeking)
        case let (.playing, .pause(at)):
            phase = .paused(at: at)
            return [.clock(nil)]
        case (_, .seek), (_, .step):
            let to: Double, exact: Bool, pause: Bool
            switch event {
            case .seek(let point, let mode): (to, exact, pause) = (point, mode, false)
            case .step(let point): (to, exact, pause) = (point, true, true)
            default: return []
            }
            let seek = Effect.seek(to: to, exact: exact)
            switch phase {
            case .idle:
                phase = .idle(at: to, seek: exact ? .exact : .keyframe)
            case .opening(_, let play, _):
                phase = .opening(at: to, play: play && !pause, seeking: true)
            case .buffering(_, let play, _):
                phase = .buffering(at: to, play: play && !pause, seeking: true)
            case .playing:
                phase = .buffering(at: to, play: !pause, seeking: true)
                return [.clock(nil), seek]
            case .paused, .ended:
                phase = .buffering(at: to, play: false, seeking: true)
            case .failed: return []
            }
            return [seek]
        case let (.playing(clock), .rate(target, rate)):
            return playing(target, clock.position(at: target), 0, rate)
        case let (.playing, .stalled(at)):
            phase = .buffering(at: at, play: true, seeking: false)
            return [.clock(nil)]
        case let (.playing, .ended(at)):
            phase = .ended(at: at)
            return [.clock(nil)]
        case let (.buffering(_, play, _), .ended(at)):
            phase = play ? .ended(at: at) : .paused(at: at)
        case let (.playing(clock), .synced(heard)) where clock.rate == heard.rate:
            phase = .playing(clock: heard)
        case let (.playing(clock), .resumed(target, at, lead)):
            return playing(target, at, lead, clock.rate)
        case (.idle, .released): break
        case (_, .released(let at)):
            phase = .idle(at: at, seek: nil)
            return [.clock(nil)]
        default: break
        }
        return []
    }

    public enum LayerColorSpace: Sendable, Equatable {
        case studioG22Bt601, fullG22Bt601, studioG22Bt709, fullG22Bt709
        var fullRange: Bool { self == .fullG22Bt601 || self == .fullG22Bt709 }
        var uses709: Bool { self == .studioG22Bt709 || self == .fullG22Bt709 }
    }

    public static func layerInputSpace(matrix: SurfaceMatrix, format: SurfacePixelFormat) -> LayerColorSpace {
        let full = format == .nv12Full || format == .p010Full
        if matrix == .bt601 { return full ? .fullG22Bt601 : .studioG22Bt601 }
        return full ? .fullG22Bt709 : .studioG22Bt709
    }

    public static func mfPictureColor(
        nominalRange: UInt32?, yuvMatrix: Int32?, cropHeight: UInt32
    ) -> (SurfacePixelFormat, SurfaceColorInfo) {
        let matrix: SurfaceMatrix
        switch yuvMatrix {
        case 1: matrix = .bt709
        case 2: matrix = .bt601
        default: matrix = cropHeight < 720 ? .bt601 : .bt709
        }
        return (nominalRange == 1 ? .nv12Full : .nv12Video, mfPictureColor(matrix: matrix))
    }
}

/// One transport per live decoder. The caller serializes controls, status
/// observations and delivered samples under DesktopMediaDecoder's lock.
internal struct WindowsPlaybackClock {
    private(set) var phase = WindowsVideoState.Phase()
    private(set) var rate = 1.0
    private(set) var volume: Float = 1
    private(set) var muted = true
    private(set) var exact = true

    mutating func open() {
        WindowsVideoState.step(&phase, .open(play: false))
        WindowsVideoState.step(&phase, .opened)
    }

    mutating func transport(_ request: MediaRequest, seek: Double?, position: Double, video: Bool, now: Double) {
        muted = request.muted
        volume = request.volume
        rate = Double(request.rate)
        if let seek {
            exact = request.seekExact
            WindowsVideoState.step(&phase, .seek(to: seek, exact: exact))
        }
        if request.playing {
            WindowsVideoState.step(&phase, .play(target: now, lead: 0, rate: rate))
        } else {
            WindowsVideoState.step(&phase, .pause(at: position))
        }
        if let clock = phase.clock, clock.rate != rate {
            WindowsVideoState.step(&phase, .rate(target: now, rate: rate))
        }
        if !video { _ = shown(pts: position, target: now, lead: 0) }
        synchronize(position: position, now: now)
    }

    mutating func synchronize(position: Double, now: Double) {
        if phase.clock != nil {
            WindowsVideoState.step(&phase, .synced(clock: .init(at: now, pos: position, rate: rate)))
        }
    }

    mutating func shown(pts: Double, target: Double, lead: Double) -> WindowsVideoState.Anchor? {
        guard phase.pictureTarget != nil else { return nil }
        WindowsVideoState.step(&phase, .shown(pts: pts, target: target, lead: lead, rate: rate))
        exact = true
        return phase.clock
    }

    func liveTime(at now: Double, duration: Double?) -> Double? {
        guard let clock = phase.clock, let duration, duration.isFinite, duration > 0 else { return nil }
        let position = clock.position(at: now)
        guard position.isFinite else { return nil }
        let seconds = position.truncatingRemainder(dividingBy: duration)
        return seconds < 0 ? seconds + duration : seconds
    }

    mutating func ended(at position: Double) {
        WindowsVideoState.step(&phase, .ended(at: position))
    }
}
