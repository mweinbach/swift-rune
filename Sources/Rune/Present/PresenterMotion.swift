import Foundation
import RuneMotion

/// Sampling is analytic in display time. Retargeting preserves both position
/// and velocity at the update timestamp, independent of missed display ticks.
enum PresenterScalarTrack: Sendable {
    case rest(Float)
    case spring(Spring, start: Double, end: Double, position: Float, velocity: Float, target: Float)

    static func atRest(_ x: Float) -> Self { .rest(x.isFinite ? x : 0) }
    var target: Float {
        switch self {
        case let .rest(x), let .spring(_, _, _, _, _, x): x
        }
    }

    func sample(_ time: Double) -> (position: Float, velocity: Float, moving: Bool) {
        guard case let .spring(spring, start, end, x, v, goal) = self,
              time.isFinite, time < end else { return (target, 0, false) }
        let (position, velocity) = spring.sample(from: x, velocity: v, target: goal, at: Float(max(0, time - start)))
        guard position.isFinite, velocity.isFinite else { return (goal, 0, false) }
        return (position, velocity, true)
    }

    mutating func sampleAndSettle(_ time: Double) -> (position: Float, velocity: Float, moving: Bool) {
        let result = sample(time)
        if !result.moving { self = .rest(result.position) }
        return result
    }

    func isMoving(_ time: Double) -> Bool {
        guard case let .spring(_, _, end, _, _, _) = self else { return false }
        return time.isFinite && time < end
    }

    mutating func retarget(_ time: Double, target: Float, spring: Spring?, epsilon: Float) {
        let goal = target.isFinite ? target : 0
        guard let spring, spring != .none, time.isFinite else { self = .rest(goal); return }
        let (x, v, _) = sample(time)
        guard abs(x - goal) > epsilon || abs(v) > epsilon * 10 else { self = .rest(goal); return }
        let duration = Double(spring.settlingDuration(from: x, velocity: v, target: goal, epsilon: epsilon))
        guard duration.isFinite, duration > 0 else { self = .rest(goal); return }
        self = .spring(spring, start: time, end: time + duration, position: x, velocity: v, target: goal)
    }
}

struct PresenterVectorTrack: Sendable {
    private var x: PresenterScalarTrack
    private var y: PresenterScalarTrack

    init(_ value: Vec2) {
        x = .atRest(value.x)
        y = .atRest(value.y)
    }

    var target: Vec2 { Vec2(x.target, y.target) }

    func sample(_ time: Double) -> (position: Vec2, velocity: Vec2, moving: Bool) {
        let a = x.sample(time), b = y.sample(time)
        return (Vec2(a.position, b.position), Vec2(a.velocity, b.velocity), a.moving || b.moving)
    }

    mutating func sampleAndSettle(_ time: Double) -> (position: Vec2, velocity: Vec2, moving: Bool) {
        let a = x.sampleAndSettle(time), b = y.sampleAndSettle(time)
        return (Vec2(a.position, b.position), Vec2(a.velocity, b.velocity), a.moving || b.moving)
    }

    func isMoving(_ time: Double) -> Bool { x.isMoving(time) || y.isMoving(time) }

    mutating func retarget(_ time: Double, target: Vec2, spring: Spring?) {
        x.retarget(time, target: target.x, spring: spring, epsilon: 0.05)
        y.retarget(time, target: target.y, spring: spring, epsilon: 0.05)
    }
}

struct PresenterOpacityTrack: Sendable {
    private var inner: PresenterScalarTrack

    init(_ opacity: Float) { inner = .atRest(presentClamp(opacity, 0, 1)) }
    var target: Float { presentClamp(inner.target, 0, 1) }
    func peek(_ time: Double) -> Float { presentClamp(inner.sample(time).position, 0, 1) }
    func isMoving(_ time: Double) -> Bool { inner.isMoving(time) }

    mutating func sampleAndSettle(_ time: Double) -> (opacity: Float, moving: Bool) {
        let sample = inner.sampleAndSettle(time)
        return (presentClamp(sample.position, 0, 1), sample.moving)
    }

    mutating func retarget(_ time: Double, target: Float, spring: Spring?) {
        inner.retarget(time, target: presentClamp(target, 0, 1), spring: spring, epsilon: 0.001)
    }
}

private struct PresenterAxisMomentum: Sendable {
    let start: Double
    let end: Double
    var origin: Double
    let velocity: Double
    let rate: Double

    init?(origin: Float, velocity: Float, decay: Decay, now: Double) {
        guard now.isFinite, velocity.isFinite, abs(velocity) > 1 else { return nil }
        let k = Double(decay.rate.isFinite ? max(1e-3, decay.rate) : Decay.IOS_NORMAL.rate)
        let duration = min(120, log(abs(Double(velocity))) / k)
        guard duration.isFinite && duration > 0 else { return nil }
        start = now
        end = now + duration
        self.origin = Double(origin)
        self.velocity = Double(velocity)
        rate = k
    }

    func sample(_ time: Double) -> (position: Float, velocity: Float, moving: Bool)? {
        guard time.isFinite else { return nil }
        if time <= start { return (Float(origin), Float(velocity), true) }
        let dt = min(time, end) - start
        let factor = exp(-rate * dt)
        let position = origin + (velocity / rate) * (1 - factor)
        let speed = time >= end ? 0 : velocity * factor
        guard position.isFinite, speed.isFinite else { return nil }
        return (Float(position), Float(speed), time < end)
    }
}

struct PresenterScrollSample: Sendable {
    var offset: Vec2 = .zero
    var velocity: Vec2 = .zero
    var clampedEdges: ClampedEdges = []
    var stillMoving = false
    var moved = false
}

struct PresenterCorrectionOutcome: Sendable {
    var accepted = false
    var clampedEdges: ClampedEdges = []
    var emitReport = false
    var velocity: Vec2 = .zero
}

private extension ClampedEdges {
    var pinX: Bool { !isDisjoint(with: [.left, .right]) }
    var pinY: Bool { !isDisjoint(with: [.top, .bottom]) }
}

struct PresenterScrollTrack: Sendable {
    private(set) var offset: Vec2
    private(set) var populated: PopulatedRange
    var decay: Decay
    private var x: PresenterAxisMomentum?
    private var y: PresenterAxisMomentum?
    private var deltaTotal = SIMD2<Double>.zero
    private var epoch: UInt64
    private var lastAck: UInt64 = 0
    private var reportSeq: UInt64 = 0
    private var lastClamped: ClampedEdges

    init(_ config: ScrollConfig, viewport: Vec2, epoch: UInt64) {
        (offset, lastClamped) = config.populated.clampOffset(config.initialOffset, viewport: viewport)
        populated = config.populated
        decay = config.decay
        self.epoch = epoch
    }

    func peekOffset(_ time: Double, viewport: Vec2) -> Vec2 {
        let raw = Vec2(x?.sample(time)?.position ?? offset.x, y?.sample(time)?.position ?? offset.y)
        return populated.clampOffset(raw, viewport: viewport).offset
    }

    func isMoving(_ time: Double) -> Bool {
        time.isFinite && (time < (x?.end ?? -.infinity) || time < (y?.end ?? -.infinity))
    }

    mutating func setPopulated(_ range: PopulatedRange, viewport: Vec2) -> (moved: Bool, edges: ClampedEdges) {
        populated = range
        let (clamped, edges) = range.clampOffset(offset, viewport: viewport)
        let moved = commitOffset(clamped, edges)
        if edges.pinX { x = nil }
        if edges.pinY { y = nil }
        return (moved, edges)
    }

    private mutating func commitOffset(_ goal: Vec2, _ edges: ClampedEdges) -> Bool {
        let delta = SIMD2(Double(goal.x) - Double(offset.x), Double(goal.y) - Double(offset.y))
        offset = goal
        deltaTotal += delta
        lastClamped = edges
        return delta != .zero
    }

    mutating func applyDelta(_ delta: Vec2, now: Double, viewport: Vec2) -> (moved: Bool, edges: ClampedEdges) {
        let before = sample(now, viewport: viewport)
        let d = presentVector(delta)
        if d.x != 0 { x = nil }
        if d.y != 0 { y = nil }
        let raw = Vec2(offset.x + d.x, offset.y + d.y)
        let (goal, edges) = populated.clampOffset(raw, viewport: viewport)
        let moved = commitOffset(goal, edges)
        return (before.moved || moved, before.clampedEdges.union(edges))
    }

    mutating func startMomentum(_ velocity: Vec2, decay: Decay?, now: Double, viewport: Vec2)
        -> (moved: Bool, edges: ClampedEdges, velocity: Vec2) {
        let before = sample(now, viewport: viewport)
        if let decay { self.decay = decay }
        var v = presentVector(velocity)
        let (lo, hi) = populated.offsetBounds(viewport: viewport)
        var edges: ClampedEdges = []
        if v.x < 0 && offset.x <= lo.x { edges.insert(.left) }
        if v.x > 0 && offset.x >= hi.x { edges.insert(.right) }
        if v.y < 0 && offset.y <= lo.y { edges.insert(.top) }
        if v.y > 0 && offset.y >= hi.y { edges.insert(.bottom) }
        if edges.pinX { v.x = 0 }
        if edges.pinY { v.y = 0 }
        x = PresenterAxisMomentum(origin: offset.x, velocity: v.x, decay: self.decay, now: now)
        y = PresenterAxisMomentum(origin: offset.y, velocity: v.y, decay: self.decay, now: now)
        lastClamped = edges
        return (before.moved, before.clampedEdges.union(edges), v)
    }

    mutating func stopMomentum(_ now: Double, viewport: Vec2) -> PresenterScrollSample {
        var result = sample(now, viewport: viewport)
        x = nil
        y = nil
        result.velocity = .zero
        result.stillMoving = false
        return result
    }

    mutating func sample(_ time: Double, viewport: Vec2) -> PresenterScrollSample {
        let sx = x?.sample(time), sy = y?.sample(time)
        let raw = Vec2(sx?.position ?? offset.x, sy?.position ?? offset.y)
        let (goal, edges) = populated.clampOffset(raw, viewport: viewport)
        if edges.pinX || sx?.moving != true { x = nil }
        if edges.pinY || sy?.moving != true { y = nil }
        let v = Vec2(x == nil ? 0 : sx?.velocity ?? 0, y == nil ? 0 : sy?.velocity ?? 0)
        let moved = commitOffset(goal, edges)
        return PresenterScrollSample(offset: goal, velocity: v, clampedEdges: edges,
                                     stillMoving: x != nil || y != nil, moved: moved)
    }

    /// A commit acknowledges a cumulative delta. Keep any movement sampled
    /// since that report, including coasting along an axis that did not clamp.
    mutating func applyCorrection(_ correction: ScrollCommitCorrection, now: Double,
                                  viewport: Vec2, nextEpoch: () -> UInt64) -> PresenterCorrectionOutcome {
        let committed = presentVector(correction.committedOffset)
        switch correction.mode {
        case .reconcile:
            guard correction.scrollEpoch == epoch, correction.ackedSeq >= lastAck else { return .init() }
            let before = sample(now, viewport: viewport)
            lastAck = correction.ackedSeq
            var ack = correction.ackedPresenterDelta
            if !ack.x.isFinite { ack.x = 0 }
            if !ack.y.isFinite { ack.y = 0 }
            let target = SIMD2(Double(committed.x), Double(committed.y)) + (deltaTotal - ack)
            let (goal, edges) = populated.clampOffset(Vec2(Float(target.x), Float(target.y)), viewport: viewport)
            let actual = SIMD2(Double(goal.x), Double(goal.y))
            deltaTotal += actual - target
            if edges.pinX { x = nil } else { x?.origin += actual.x - Double(offset.x) }
            if edges.pinY { y = nil } else { y?.origin += actual.y - Double(offset.y) }
            offset = goal
            lastClamped = edges
            let reported = before.clampedEdges.union(edges)
            let v = Vec2(edges.pinX ? 0 : before.velocity.x, edges.pinY ? 0 : before.velocity.y)
            return PresenterCorrectionOutcome(accepted: true, clampedEdges: reported,
                                              emitReport: before.moved || reported.isAny, velocity: v)

        case .authoritativeJump:
            guard correction.scrollEpoch == 0 || correction.scrollEpoch >= epoch else { return .init() }
            x = nil
            y = nil
            (offset, lastClamped) = populated.clampOffset(committed, viewport: viewport)
            deltaTotal = .zero
            epoch = nextEpoch()
            lastAck = reportSeq
            return PresenterCorrectionOutcome(accepted: true, clampedEdges: lastClamped, emitReport: true)
        }
    }

    mutating func makeReport(_ id: RetainedLayerId, velocity: Vec2) -> ScrollReport {
        reportSeq &+= 1
        return ScrollReport(layer: id, scrollEpoch: epoch, seq: reportSeq, presentedOffset: offset,
                            cumulativePresenterDelta: deltaTotal, velocity: velocity, clampedEdges: lastClamped)
    }
}
