import RuneMotion

/// A rounded square in a shared design grid. The static opacity is also the reduced-motion pose.
public struct DotCycleDot: Equatable, Sendable {
    public var x: Float
    public var y: Float
    public var size: Float
    public var radius: Float
    public var still: Float
    public var cycle: Cycle?

    public init(x: Float, y: Float, size: Float, radius: Float, still: Float, cycle: Cycle? = nil) {
        self.x = x
        self.y = y
        self.size = size
        self.radius = radius
        self.still = still
        self.cycle = cycle
    }
}

/// A group of animated marks painted as one leaf with a single sampling cadence.
public struct DotCycle: Equatable, Sendable {
    public var view: Float
    public var color: Color
    public var fps: Float
    public var dots: [DotCycleDot]
    public var essential: Bool

    public init(view: Float, color: Color, fps: Float = AnimRate.defaultIconFps, dots: [DotCycleDot], essential: Bool = false) {
        self.view = view
        self.color = color
        self.fps = fps
        self.dots = dots
        self.essential = essential
    }

    /// Opt an essential activity indicator into motion under Reduce Motion.
    public func essential(_ on: Bool = true) -> Self {
        var copy = self
        copy.essential = on
        return copy
    }

    internal func held(_ reducedMotion: Bool) -> Bool { reducedMotion && !essential }

    public var hasAnimatedDots: Bool { dots.contains { $0.cycle != nil } }
    public var effectiveFps: Float { AnimRate.fromFps(fps).fps }
    public func frameInterval() -> Double? { AnimRate.fromFps(fps).stepSecs }

    /// Time of the most recent GPU sample. Display-rate cycles use the exact clock.
    public func sampleClock(_ clock: Double) -> Double {
        let rate = AnimRate.fromFps(fps)
        guard clock.isFinite, !rate.isDisplayRate else { return clock }
        let hz = Double(rate.fps)
        let sample = (clock * hz).rounded(.down) / hz
        guard sample.isFinite else { return clock }
        return sample == 0 ? 0 : sample
    }
}

/// Keep a single optional reference in cold storage. Element copies can share an immutable spec.
internal final class DotCycleStorage {
    let spec: DotCycle
    init(_ spec: DotCycle) { self.spec = spec }
}

extension El {
    public internal(set) var dotCycleSpec: DotCycle? {
        get { _cold?.dotCycleSpec }
        set {
            if newValue != nil || _cold?.dotCycleSpec != nil { ensureCold().dotCycleSpec = newValue }
        }
    }

    public consuming func dotCycle(_ spec: DotCycle) -> Self {
        dotCycleSpec = spec
        return self
    }
}
