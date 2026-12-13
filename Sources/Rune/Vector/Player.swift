import RuneMotion

public struct VectorStep: Sendable, Equatable {
    public var sampleT: Double
    public var holdEnd: Bool
    public var advancing: Bool
    public var changed: Bool
    public var velocity: Double
    /// Absolute wall time. Nil lets the host sleep until the next input.
    public var nextWakeAt: Double?
}

/// Drives an immutable vector scene with the same timeline as animated icons.
/// Holds skip display ticks until the next visible change, even in reverse.
public struct VectorPlayer: Sendable {
    public private(set) var scene: VectorScene
    public private(set) var playback: AnimPlayback = .auto
    public private(set) var rate: AnimRate = .displayRate
    public private(set) var rev: UInt64 = 0
    private var clock = PlaybackClock()
    private var lastPlayback: AnimPlayback = .auto
    private var lastSample: (time: Double, hold: Bool)?
    private var sampledAt: Double?
    private var lastWall = 0.0
    private static let epsilon = 1e-9

    public init(_ scene: VectorScene) { self.scene = scene }
    public consuming func withPlayback(_ value: AnimPlayback) -> Self { playback = value; return self }
    public consuming func withRate(_ value: AnimRate) -> Self { rate = value; return self }
    public consuming func withFps(_ fps: Float) -> Self { withRate(.fromFps(fps)) }
    public mutating func setScene(_ value: VectorScene) { scene = value; invalidate() }
    public mutating func setPlayback(_ value: AnimPlayback) { playback = value }
    public mutating func setRate(_ value: AnimRate) { rate = value }
    public mutating func setFps(_ fps: Float) { rate = .fromFps(fps) }
    public var position: Double { lastSample?.time ?? 0 }
    public var holdEnd: Bool { lastSample?.hold ?? false }
    public mutating func invalidate() { lastSample = nil; sampledAt = nil }

    @discardableResult
    public mutating func step(_ now: Double, reducedMotion: Bool = false, visible: Bool = true) -> VectorStep {
        advance(playback, now, reducedMotion, visible)
    }

    @discardableResult
    public mutating func stepWithProgress(_ progress: Live<Float>, _ now: Double,
                                          reducedMotion: Bool = false, visible: Bool = true) -> VectorStep {
        advance(.progress(progress.get()), now, reducedMotion, visible)
    }

    private mutating func advance(_ playback: AnimPlayback, _ wall: Double,
                                  _ reducedMotion: Bool, _ visible: Bool) -> VectorStep {
        let now = wall.isFinite ? wall : lastWall
        lastWall = now
        guard visible else {
            return VectorStep(sampleT: position, holdEnd: holdEnd, advancing: false,
                              changed: false, velocity: 0, nextWakeAt: nil)
        }
        if scene.isStatic {
            let changed = lastSample == nil || position != 0 || holdEnd
            if changed {
                rev &+= 1
                lastSample = (0, false)
                sampledAt = now
            }
            lastPlayback = playback
            return VectorStep(sampleT: 0, holdEnd: false, advancing: false, changed: changed, velocity: 0, nextWakeAt: nil)
        }

        let duration = Double(scene.duration)
        let raw = clock.advance(playback, duration: duration, isIndefinite: scene.isIndefinite,
                                now: now, reducedMotion: reducedMotion)
        if let interval = rate.stepSecs, raw.advancing, playback == lastPlayback,
           let previous = lastSample, let last = sampledAt, now >= last, now - last + Self.epsilon < interval {
            let next = wake(playback, previous.time, raw.velocity, duration, now).map { max($0, last + interval) }
            return VectorStep(sampleT: previous.time, holdEnd: previous.hold, advancing: next != nil,
                              changed: false, velocity: next == nil ? 0 : raw.velocity, nextWakeAt: next)
        }

        let t = scene.normalizeTime(raw.sampleT, holdEnd: raw.holdEnd)
        let changed = lastSample == nil || abs(t - position) > Self.epsilon || holdEnd != raw.holdEnd
        if changed { rev &+= 1 }
        lastSample = (t, raw.holdEnd)
        sampledAt = now
        lastPlayback = playback
        var next: Double?
        if raw.advancing && raw.velocity != 0 {
            next = wake(playback, t, raw.velocity, duration, now)
            if let interval = rate.stepSecs { next = next.map { max($0, now + interval) } }
        }
        return VectorStep(sampleT: t, holdEnd: raw.holdEnd, advancing: next != nil, changed: changed,
                          velocity: next == nil ? 0 : raw.velocity, nextWakeAt: next)
    }

    private func wake(_ playback: AnimPlayback, _ t: Double, _ velocity: Double,
                      _ duration: Double, _ now: Double) -> Double? {
        let speed = abs(velocity), forward = velocity > 0
        guard speed.isFinite, speed > Self.epsilon else { return nil }
        switch scene.activityAt(t, forward: forward) {
        case .changing: return now
        case .holdUntil(let target): return now + max(0, forward ? target - t : t - target) / speed
        case .static:
            guard duration > 0, playback.resolveLoop(isIndefinite: scene.isIndefinite) != .once else { return nil }
            return now + max(0, forward ? duration - t : t) / speed
        }
    }

    public func sampleShape() -> Shape {
        var result = Shape.withCapacity(scene.nodes.count)
        sampleInto(&result)
        return result
    }
    public func sampleInto(_ out: inout Shape) {
        scene.sampleIntoAt(position, holdEnd: holdEnd, &out)
    }
    public func sampleIntoIn(_ viewport: Vec2, fit: VectorFit, _ out: inout Shape) {
        scene.sampleIntoIn(viewport, position, holdEnd: holdEnd, fit: fit, &out)
    }
    @discardableResult
    public func syncLiveShape(_ live: LiveShape) -> Bool {
        live.update { buffer in
            var result = buffer
            sampleInto(&result)
            return result
        }
    }
    @discardableResult
    public func syncLiveShapeIn(_ live: LiveShape, viewport: Vec2, fit: VectorFit) -> Bool {
        live.update { buffer in
            var result = buffer
            sampleIntoIn(viewport, fit: fit, &result)
            return result
        }
    }
    @discardableResult
    public mutating func stepAndSync(_ now: Double, reducedMotion: Bool = false, visible: Bool = true,
                                     live: LiveShape) -> VectorStep {
        let state = step(now, reducedMotion: reducedMotion, visible: visible)
        if state.changed { syncLiveShape(live) }
        return state
    }
}
