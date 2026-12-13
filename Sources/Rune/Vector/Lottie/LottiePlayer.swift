// rune-core/src/vector/lottie/player.rs
import RuneMotion

public struct LottieStep: Equatable, Sendable {
    public let sampleT: Double
    public let frame: Double
    public let progress: Float
    public let holdEnd: Bool
    public let advancing: Bool
    public let changed: Bool
    /// True only on the transition to completed.
    public let completed: Bool
    public let velocity: Double
    public let nextWakeAt: Double?
}

/// A deterministic, explicitly stepped player. The playback clock runs in local
/// segment time, while scene samples and marker frames stay in composition time.
public struct LottiePlayer: Sendable {
    public let animation: LottieAnimation
    public private(set) var isPlaying = true
    public private(set) var isCompleted = false
    public private(set) var speed: Float = 1
    public private(set) var rev: UInt64 = 0
    private var loopMode = AnimLoop.once
    private var rate = AnimRate.displayRate
    private var restartToken: UInt64 = 0
    private var segment: ClosedRange<Double>?
    private var reducedMotionFrame: Double
    private var pendingSeek: Double?
    private var explicitSeekActive = false
    private var clock = PlaybackClock()
    private var lastPlayback: AnimPlayback = .auto
    private var lastSample: (time: Double, hold: Bool)?
    private var sampledAt: Double?
    private var lastWall = 0.0
    private var wasAdvancing = false
    private static let epsilon = 1e-9

    public init(_ animation: LottieAnimation) {
        self.animation = animation
        reducedMotionFrame = animation.inFrame
    }

    public consuming func withAutoplay(_ value: Bool) -> Self { isPlaying = value; return self }
    public consuming func withLooping(_ value: Bool) -> Self { loopMode = value ? .loop : .once; return self }
    public consuming func withLoopMode(_ value: AnimLoop) -> Self { loopMode = value; return self }
    public consuming func withSpeed(_ value: Float) -> Self { speed = value.isFinite ? value : 1; return self }
    public consuming func withRate(_ value: AnimRate) -> Self { rate = value; return self }
    public consuming func withFps(_ fps: Float) -> Self { withRate(.fromFps(fps)) }
    public consuming func withReducedMotionFrame(_ frame: Double) -> Self { setReducedMotionFrame(frame); return self }
    public consuming func withSegmentFrames(_ from: Double, _ to: Double) -> Self { setSegmentFrames(from, to); return self }

    public var scene: VectorScene { animation.scene }
    public var isLooping: Bool { loopMode != .once }
    public var positionSecs: Double { lastSample?.time ?? window.lowerBound }
    public var currentFrame: Double { animation.secsToFrame(positionSecs) }
    public var progress: Float { progress(at: positionSecs) }
    private var window: ClosedRange<Double> { segment ?? 0...animation.durationSecs }
    private var duration: Double { window.upperBound - window.lowerBound }
    private var holdsEnd: Bool { lastSample?.hold ?? false }
    private var playback: AnimPlayback {
        guard isPlaying else { return .paused() }
        let play = AnimPlayback.play().loopMode(loopMode).speed(speed)
        return restartToken == 0 ? play : play.restart(restartToken)
    }
    private func progress(at time: Double) -> Float {
        duration <= Self.epsilon ? 0 : Float(min(1, max(0, (time - window.lowerBound) / duration)))
    }

    public func toVectorPlayer() -> VectorPlayer { VectorPlayer(scene).withPlayback(playback).withRate(rate) }

    public mutating func play() {
        if isCompleted, !isLooping {
            isCompleted = false
            wasAdvancing = false
            restartToken &+= 1
        }
        explicitSeekActive = false
        isPlaying = true
    }
    public mutating func pause() { isPlaying = false; wasAdvancing = false }
    public mutating func stop() {
        isPlaying = false
        explicitSeekActive = false
        resetPosition()
    }
    private mutating func resetPosition() {
        isCompleted = false
        wasAdvancing = false
        pendingSeek = 0
        lastSample = (window.lowerBound, false)
        sampledAt = nil
        rev &+= 1
    }

    public mutating func setLooping(_ value: Bool) { setLoopMode(value ? .loop : .once) }
    public mutating func setLoopMode(_ value: AnimLoop) {
        loopMode = value
        if isLooping { isCompleted = false }
    }
    public mutating func setSpeed(_ value: Float) { if value.isFinite { speed = value } }
    public mutating func setRate(_ value: AnimRate) { rate = value }
    public mutating func setFps(_ fps: Float) { rate = .fromFps(fps) }
    public mutating func setReducedMotionFrame(_ frame: Double) {
        if frame.isFinite { reducedMotionFrame = min(animation.outFrame, max(animation.inFrame, frame)) }
    }
    public mutating func seekSecs(_ secs: Double) {
        let target = secs.isFinite ? min(window.upperBound, max(window.lowerBound, secs)) : window.lowerBound
        let local = min(duration, max(0, target - window.lowerBound))
        pendingSeek = local
        explicitSeekActive = !isPlaying
        isCompleted = false
        lastSample = (target, local >= duration - Self.epsilon && duration > 0)
        sampledAt = nil
        rev &+= 1
    }
    public mutating func seekFrame(_ frame: Double) { seekSecs(animation.frameToSecs(frame)) }
    public mutating func seekProgress(_ value: Float) { seekSecs(window.lowerBound + duration * Double(vectorAlpha(value))) }
    public mutating func setSegmentFrames(_ from: Double, _ to: Double) {
        let a = animation.frameToSecs(from), b = animation.frameToSecs(to)
        segment = min(a, b)...max(a, b)
        resetPosition()
    }
    @discardableResult
    public mutating func playMarker(_ name: String) -> Bool {
        guard let marker = animation.marker(name) else { return false }
        setSegmentFrames(marker.frame, marker.durationFrames > 0 ? marker.endFrame : animation.outFrame)
        play()
        return true
    }
    public mutating func clearSegment() {
        if segment != nil { segment = nil; resetPosition() }
    }

    @discardableResult
    public mutating func step(_ now: Double, reducedMotion: Bool = false, visible: Bool = true) -> LottieStep {
        advance(nil, now, reducedMotion, visible)
    }
    @discardableResult
    public mutating func stepWithProgress(_ progress: Live<Float>, _ now: Double,
                                           reducedMotion: Bool = false, visible: Bool = true) -> LottieStep {
        advance(progress.get(), now, reducedMotion, visible)
    }

    private mutating func advance(_ scrub: Float?, _ wall: Double, _ reduced: Bool, _ visible: Bool) -> LottieStep {
        let now = wall.isFinite ? wall : lastWall
        lastWall = now
        let start = window.lowerBound, end = window.upperBound, span = duration
        guard visible else { return makeStep(positionSecs, holdsEnd) }
        if let scrub {
            let p = Double(vectorAlpha(scrub))
            return stationary(start + span * p, hold: p >= 1 && span > 0, now: now)
        }
        if reduced, !explicitSeekActive, pendingSeek == nil {
            wasAdvancing = false
            let hold = reducedMotionFrame >= animation.outFrame && animation.durationSecs > 0
            return stationary(animation.frameToSecs(reducedMotionFrame), hold: hold, now: now)
        }
        if let local = pendingSeek {
            pendingSeek = nil
            let seek = AnimPlayback.seconds(Float(local))
            _ = clock.advance(seek, duration: span, isIndefinite: false, now: now, reducedMotion: false)
            if !isPlaying || reduced {
                lastPlayback = seek
                return stationary(start + local, hold: local >= span - Self.epsilon && span > 0, now: now)
            }
        }
        if scene.isStatic || span <= Self.epsilon {
            let completed = isPlaying && !isLooping && !isCompleted
            if completed { isCompleted = true }
            return stationary(start, hold: false, now: now, completed: completed)
        }
        let active = playback
        let raw = clock.advance(active, duration: span, isIndefinite: false, now: now, reducedMotion: reduced)
        if let interval = rate.stepSecs, raw.advancing, active == lastPlayback,
           let prev = lastSample, let last = sampledAt, now >= last, now - last + Self.epsilon < interval {
            let wake = holdWake(prev.time, raw.velocity, now).map { max($0, last + interval) }
            return makeStep(prev.time, prev.hold, velocity: raw.velocity, next: wake)
        }
        let t = min(end, max(start, start + raw.sampleT))
        let changed = record(t, raw.holdEnd, now)
        lastPlayback = active
        var completed = false
        if isPlaying, !isLooping, speed != 0, !reduced {
            let atEnd = speed > 0 ? raw.holdEnd || raw.sampleT >= span - Self.epsilon : raw.sampleT <= Self.epsilon
            if raw.advancing {
                wasAdvancing = true
                isCompleted = false
            } else if atEnd && (wasAdvancing || !isCompleted) {
                wasAdvancing = false
                completed = !isCompleted
                isCompleted = true
            }
        } else {
            wasAdvancing = raw.advancing
        }
        var next: Double?
        if raw.advancing, raw.velocity != 0 {
            next = holdWake(t, raw.velocity, now)
            if let interval = rate.stepSecs { next = next.map { max($0, now + interval) } }
        }
        return makeStep(t, raw.holdEnd, changed: changed, completed: completed, velocity: raw.velocity, next: next)
    }

    private mutating func stationary(_ time: Double, hold: Bool, now: Double, completed: Bool = false) -> LottieStep {
        let changed = record(time, hold, now)
        return makeStep(time, hold, changed: changed, completed: completed)
    }
    private mutating func record(_ t: Double, _ hold: Bool, _ now: Double) -> Bool {
        if let prev = lastSample, abs(prev.time - t) <= Self.epsilon, prev.hold == hold { return false }
        lastSample = (t, hold)
        rev &+= 1
        sampledAt = now
        return true
    }
    private func makeStep(_ t: Double, _ hold: Bool, changed: Bool = false, completed: Bool = false,
                          velocity: Double = 0, next: Double? = nil) -> LottieStep {
        LottieStep(sampleT: t, frame: animation.secsToFrame(t), progress: progress(at: t), holdEnd: hold,
                    advancing: next != nil, changed: changed, completed: completed,
                    velocity: next == nil ? 0 : velocity, nextWakeAt: next)
    }
    private func holdWake(_ t: Double, _ velocity: Double, _ now: Double) -> Double? {
        let speed = abs(velocity), forward = velocity > 0
        guard speed.isFinite, speed > Self.epsilon else { return nil }
        switch scene.activityAt(t, forward: forward) {
        case .changing: return now
        case .holdUntil(let target):
            let clamped = min(window.upperBound, max(window.lowerBound, target))
            return now + max(0, forward ? clamped - t : t - clamped) / speed
        case .static:
            let delta = max(0, forward ? window.upperBound - t : t - window.lowerBound)
            if (isLooping ? duration : delta) <= Self.epsilon { return nil }
            return now + delta / speed
        }
    }

    public func sampleShape() -> Shape {
        var result = Shape.withCapacity(scene.nodes.count)
        sampleInto(&result)
        return result
    }
    public func sampleInto(_ out: inout Shape) {
        scene.sampleIntoAt(positionSecs, holdEnd: holdsEnd, &out)
    }
    public func sampleShapeIn(_ viewport: Vec2, fit: VectorFit) -> Shape {
        var result = Shape.withCapacity(scene.nodes.count)
        sampleIntoIn(viewport, fit: fit, &result)
        return result
    }
    public func sampleIntoIn(_ viewport: Vec2, fit: VectorFit, _ out: inout Shape) {
        scene.sampleIntoIn(viewport, positionSecs, holdEnd: holdsEnd, fit: fit, &out)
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
                                     live: LiveShape) -> LottieStep {
        let result = step(now, reducedMotion: reducedMotion, visible: visible)
        if result.changed { syncLiveShape(live) }
        return result
    }
}
