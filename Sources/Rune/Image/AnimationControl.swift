import Foundation

/// Per-view animated-image transport. Commands can precede asynchronous decode. A view starts
/// its playback clock on its first timed draw. Transport changes wake the controlled views
/// without changing the source pixels or another view's clock.
public final class AnimationControl: @unchecked Sendable {
    /// A pending image has no frame count yet. Preserve the full signed sum
    /// of steps so crossing an Int boundary cannot change the eventual wrap.
    /// Two words keep this usable on systems predating Swift Int128.
    private struct PendingSteps: Equatable {
        private var high: Int64 = 0
        private var low: UInt64 = 0

        func adding(_ delta: Int) -> Self {
            let (next, carry) = low.addingReportingOverflow(UInt64(truncatingIfNeeded: delta))
            let adjustment: Int64 = (delta < 0 ? -1 : 0) + (carry ? 1 : 0)
            let (upper, overflow) = high.addingReportingOverflow(adjustment)
            guard overflow else { return Self(high: upper, low: next) }
            return delta < 0 ? Self(high: .min, low: 0) : Self(high: .max, low: .max)
        }

        var nonnegative: Int {
            if high < 0 { return 0 }
            return high > 0 ? .max : Int(clamping: low)
        }

        func destination(from frame: Int, count: Int, looping: Bool) -> Int {
            guard count > 1 else { return 0 }
            let position = adding(min(frame, count - 1))
            guard looping else { return min(count - 1, position.nonnegative) }
            // Reducing the signed upper word first makes the quotient fit
            // even when the total spans more than one machine word.
            let upper = position.high % Int64(count)
            let reduced = UInt64(upper < 0 ? upper + Int64(count) : upper)
            return Int(UInt64(count).dividingFullWidth((high: reduced, low: position.low)).remainder)
        }
    }

    private enum Position: Equatable {
        case time(Double)
        case frame(Int)
        case pending(seconds: Double?, frame: Int, delta: PendingSteps)

        func resolved(frame: Int, time: Double) -> Position {
            switch self {
            case .time: .time(time)
            case .frame, .pending: .frame(frame)
            }
        }

        func beforeDecode() -> (Int, Double) {
            switch self {
            case .time(let time): return (0, time.isFinite ? max(0, time) : 0)
            case .frame(let frame): return (frame, 0)
            case .pending(let seconds, let frame, let delta):
                let time = seconds ?? 0
                return (delta.adding(frame).nonnegative, time.isFinite ? max(0, time) : 0)
            }
        }

        func resolve(_ ends: [Double], looping: Bool) -> (frame: Int, time: Double) {
            guard let period = ends.last, period > 0, period.isFinite else { return (0, 0) }
            switch self {
            case .time(let seconds):
                let time = clamp(seconds, period)
                return (frameAt(ends, time), time)
            case .frame(let index):
                let frame = min(index, ends.count - 1)
                return (frame, frameStart(ends, frame))
            case .pending(let seconds, let frame, let delta):
                let start = seconds.map { frameAt(ends, clamp($0, period)) } ?? min(frame, ends.count - 1)
                let target = delta.destination(from: start, count: ends.count, looping: looping)
                return (target, frameStart(ends, target))
            }
        }
    }

    private struct Paint {
        let clock: Double
        let time: Double
        let frame: Int
        let instant: Double
        let budget: Double
        let stamp: ImageAnimationClock.Stamp?

        func elapsed(_ wallNow: Double) -> Double {
            guard budget > 0, stamp?.isRunning != false else { return 0 }
            return min(budget, max(0, wallNow - instant))
        }
    }

    private enum Mode {
        case playing(Position, anchor: Double?, last: Paint?)
        case paused(Position)
        case ended

        static func from(_ position: Position) -> Mode { .playing(position, anchor: nil, last: nil) }
    }

    private struct WeakView {
        weak var pixels: Pixels?
    }

    internal struct Evaluation: Equatable {
        let frame: Int
        let next: Double?
        let prefetch: Int?
        static func still(_ index: Int) -> Self { .init(frame: index, next: nil, prefetch: nil) }
    }

    private let lock = NSLock()
    private weak var bound: Pixels?
    private var views: [WeakView] = []
    private var mode = Mode.from(.time(0))
    private var speed: Float = 1
    private var repeats = true

    public init() {}
    public static func new() -> AnimationControl { AnimationControl() }

    private static let origin = ContinuousClock.now
    internal static func wallTime() -> Double {
        let components = origin.duration(to: .now).components
        return Double(components.seconds) + Double(components.attoseconds) * 1e-18
    }

    internal func attach(_ pixels: Pixels, view: Pixels) {
        lock.withLock {
            bound = pixels
            views.removeAll { $0.pixels == nil || $0.pixels === view }
            views.append(.init(pixels: view))
        }
    }

    private func update(_ apply: () -> Bool) {
        let notify: [Pixels] = lock.withLock {
            guard apply() else { return [] }
            views.removeAll { $0.pixels == nil }
            return views.compactMap(\.pixels)
        }
        for pixels in notify { pixels.notifyTransport() }
    }

    /// A nil timeline is awaiting decode. An empty one is a decoded still image.
    private func timeline() -> [Double]? {
        let pixels = lock.withLock { bound }
        guard let image = pixels?.animationSnapshot else { return nil }
        return image.effectiveFrameEnds ?? []
    }

    public var rate: Float { lock.withLock { speed } }
    public var looping: Bool { lock.withLock { repeats } }
    public var isPlaying: Bool { isPlaying(at: Self.wallTime()) }
    public var currentFrame: Int { currentFrame(at: Self.wallTime()) }
    public var time: Double { time(at: Self.wallTime()) }
    public func play() { play(at: Self.wallTime()) }
    public func pause() { pause(at: Self.wallTime()) }
    public func step(_ delta: Int) { step(delta, at: Self.wallTime()) }
    public func setRate(_ rate: Float) { setRate(rate, at: Self.wallTime()) }
    public func setLooping(_ looping: Bool) { setLooping(looping, at: Self.wallTime()) }

    public func seek(_ seconds: Double) {
        guard !seconds.isNaN else { return }
        let value = timeline().map { Self.clamp(seconds, $0.last ?? 0) } ?? max(0, seconds)
        applySeek(.time(value))
    }

    public func seekFrame(_ index: Int) {
        let value = timeline().map { min(max(0, index), max(0, $0.count - 1)) } ?? max(0, index)
        applySeek(.frame(value))
    }

    private func applySeek(_ position: Position) {
        update {
            if case .playing = mode { mode = .from(position) } else { mode = .paused(position) }
            return true
        }
    }

    internal func play(at wallNow: Double) {
        let ends = timeline()
        update {
            switch mode {
            case .ended:
                mode = .from(.time(0))
            case .paused(let position):
                if !repeats, case .time(let t) = position, let period = ends?.last, period > 0, t >= period {
                    mode = .from(.time(0))
                } else {
                    mode = .from(position)
                }
            case .playing:
                guard sample(ends, wallNow).ended else { return false }
                mode = .from(.time(0))
            }
            return true
        }
    }

    internal func pause(at wallNow: Double) {
        let ends = timeline()
        update {
            guard case .playing(let anchor, _, let last) = mode else { return false }
            guard let last else {
                mode = .paused(anchor)
                return true
            }
            let elapsed = last.elapsed(wallNow)
            let raw = last.time + elapsed * Double(speed)
            if let ends, ends.count >= 2, let period = ends.last {
                let index = min(last.frame, ends.count - 1)
                if elapsed == 0, case .frame = anchor, last.time == Self.frameStart(ends, index) {
                    mode = .paused(.frame(index))
                } else {
                    mode = .paused(.time(repeats ? Self.wrap(raw, period) : Self.clamp(raw, period)))
                }
            } else {
                mode = .paused(.time(ends == nil ? max(0, raw) : 0))
            }
            return true
        }
    }

    internal func step(_ delta: Int, at wallNow: Double) {
        let ends = timeline()
        let steps = PendingSteps().adding(delta)
        update {
            let next: Position
            if let ends {
                let current = sample(ends, wallNow).frame
                next = .frame(steps.destination(from: current, count: ends.count, looping: repeats))
            } else {
                let position: Position
                switch mode {
                case .playing(let p, _, _), .paused(let p): position = p
                case .ended: position = .frame(0)
                }
                switch position {
                case .time(let t): next = .pending(seconds: t, frame: 0, delta: steps)
                case .frame(let f): next = .pending(seconds: nil, frame: f, delta: steps)
                case .pending(let t, let f, let old):
                    next = .pending(seconds: t, frame: f, delta: old.adding(delta))
                }
            }
            if case .paused(.frame(let previous)) = mode, next == .frame(previous) { return false }
            mode = .paused(next)
            return true
        }
    }

    internal func isPlaying(at wallNow: Double) -> Bool {
        let ends = timeline()
        return lock.withLock {
            guard case .playing = mode else { return false }
            return !sample(ends, wallNow).ended
        }
    }

    internal func time(at wallNow: Double) -> Double {
        let ends = timeline()
        return lock.withLock { sample(ends, wallNow).time }
    }

    internal func currentFrame(at wallNow: Double) -> Int {
        let ends = timeline()
        return lock.withLock { sample(ends, wallNow).frame }
    }

    internal func setRate(_ rate: Float, at wallNow: Double) {
        guard rate.isFinite, rate > 0 else { return }
        let value = min(64, max(0.01, rate))
        let ends = timeline()
        update {
            guard value != speed else { return false }
            if case .playing(_, _, let last?) = mode { fold(last, ends: ends, looping: repeats, at: wallNow) }
            speed = value
            return true
        }
    }

    internal func setLooping(_ looping: Bool, at wallNow: Double) {
        let ends = timeline()
        update {
            guard repeats != looping else { return false }
            if case .playing(_, _, let last?) = mode, let ends, ends.count >= 2 {
                fold(last, ends: ends, looping: looping, at: wallNow)
            }
            repeats = looping
            return true
        }
    }

    /// Re-anchor at the wall-time sample before changing transport parameters.
    /// Repeated changes between paints share a single extrapolation allowance.
    private func fold(_ last: Paint, ends: [Double]?, looping: Bool, at wallNow: Double) {
        let elapsed = last.elapsed(wallNow)
        let raw = last.time + elapsed * Double(speed)
        let time: Double
        let frame: Int
        if let ends, ends.count >= 2, let period = ends.last {
            time = repeats ? Self.wrap(raw, period) : Self.clamp(raw, period)
            if !looping && time >= period {
                mode = .ended
                return
            }
            frame = Self.frameAt(ends, time)
        } else {
            time = ends == nil ? max(0, raw) : 0
            frame = ends == nil ? last.frame : 0
        }
        let paint = Paint(
            clock: last.clock + elapsed, time: time, frame: frame, instant: max(last.instant, wallNow),
            budget: max(0, last.budget - elapsed), stamp: last.stamp
        )
        mode = .playing(.time(time), anchor: paint.clock, last: paint)
    }

    private func sample(
        _ ends: [Double]?, _ wallNow: Double, frozen: Bool = false
    ) -> (frame: Int, time: Double, ended: Bool) {
        guard let ends else {
            switch mode {
            case .ended: return (0, 0, true)
            case .playing(let p, _, _), .paused(let p):
                let (index, t) = p.beforeDecode()
                return (index, t, false)
            }
        }
        guard ends.count > 1, let period = ends.last, period.isFinite, period > 0 else {
            if case .ended = mode { return (0, 0, true) }
            return (0, 0, false)
        }
        let lastIndex = ends.count - 1
        switch mode {
        case .ended:
            return (lastIndex, period, true)
        case .paused(let position):
            let (frame, time) = position.resolve(ends, looping: repeats)
            return (frame, time, false)
        case .playing(_, _, let last?):
            let elapsed = frozen ? 0 : last.elapsed(wallNow) * Double(speed)
            if elapsed == 0 {
                return (min(last.frame, lastIndex), min(last.time, period), !repeats && last.time >= period)
            }
            let raw = last.time + elapsed
            if !repeats && raw >= period { return (lastIndex, period, true) }
            let time = repeats ? Self.wrap(raw, period) : raw
            return (Self.frameAt(ends, time), time, false)
        case .playing(let position, _, nil):
            let (frame, time) = position.resolve(ends, looping: repeats)
            if case .time = position, time >= period {
                return repeats ? (0, 0, false) : (lastIndex, period, true)
            }
            return (frame, time, false)
        }
    }

    internal func evaluate(
        at now: Double?, ends: [Double], paused: Bool = false,
        stamp: ImageAnimationClock.Stamp? = nil, wallNow: Double = AnimationControl.wallTime()
    ) -> Evaluation {
        guard ends.count > 1, let period = ends.last, period.isFinite, period > 0 else { return .still(0) }
        let last = ends.count - 1
        return lock.withLock {
            guard let now, now.isFinite else { return .still(sample(ends, wallNow, frozen: paused).frame) }
            switch mode {
            case .ended: return .still(last)
            case .paused(let position):
                let (frame, time) = position.resolve(ends, looping: repeats)
                mode = .paused(position.resolved(frame: frame, time: time))
                return .still(frame)
            case .playing(var position, let anchor, _):
                let clock0 = anchor ?? now
                let base = position.resolve(ends, looping: repeats)
                if anchor == nil { position = position.resolved(frame: base.frame, time: base.time) }
                let elapsed = max(0, now - clock0)
                let raw = base.time + elapsed * Double(speed)
                let frame: Int
                let time: Double
                if elapsed == 0, case .frame(let f) = position {
                    frame = min(f, last)
                    time = Self.frameStart(ends, frame)
                } else {
                    if !repeats && raw >= period {
                        mode = .ended
                        return .still(last)
                    }
                    time = repeats ? Self.wrap(raw, period) : raw
                    frame = Self.frameAt(ends, time)
                }
                let paint = Paint(
                    clock: now, time: time, frame: frame, instant: wallNow,
                    budget: paused ? 0 : ImageAnimationClock.maxGap, stamp: stamp
                )
                mode = .playing(position, anchor: clock0, last: paint)
                guard !paused && (repeats || frame < last) else { return .still(frame) }
                let next = now + max(0, ends[frame] - time) / Double(speed)
                return Evaluation(frame: frame, next: next, prefetch: (frame + 1) % ends.count)
            }
        }
    }

    private static func clamp(_ value: Double, _ period: Double) -> Double {
        if value.isNaN || value <= 0 || period <= 0 || !period.isFinite { return 0 }
        return min(value, period)
    }

    private static func wrap(_ raw: Double, _ period: Double) -> Double {
        guard raw.isFinite, raw > 0, period > 0, period.isFinite else { return 0 }
        let value = raw - (raw / period).rounded(.down) * period
        return value >= 0 && value < period ? value : 0
    }

    private static func frameStart(_ ends: [Double], _ index: Int) -> Double {
        index == 0 ? 0 : ends[index - 1]
    }

    private static func frameAt(_ ends: [Double], _ time: Double) -> Int {
        var low = 0, high = ends.count - 1
        while low < high {
            let mid = low + (high - low) / 2
            if ends[mid] <= time { low = mid + 1 } else { high = mid }
        }
        return low
    }
}

extension CachedImage {
    public func controlled(_ control: AnimationControl) -> Pixels {
        pixels.withAnimationControl(control)
    }
}

extension Tx {
    /// Freeze raster animations in this window without changing per-image controls.
    public mutating func setAnimatedImagesPaused(_ paused: Bool) {
        runtimeActions["animatedImagesPaused"] = paused
    }

    internal var animatedImagesPausedRequest: Bool? {
        runtimeActions["animatedImagesPaused"] as? Bool
    }
}
