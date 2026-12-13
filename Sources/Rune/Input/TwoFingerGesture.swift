import Foundation
import RuneMotion

/// Pan, scale and rotation cross their thresholds independently. The first
/// visible delta starts at the threshold so recognition does not jump.
internal struct TwoFingerGesture: Equatable {
    private enum Pan: Equatable {
        case disabled, armed, active(Vec2)
    }
    private enum Pinch: Equatable {
        case disabled, armed(Float), active(Float)
    }
    private enum Rotate: Equatable {
        case disabled, armed(previous: Float?, cumulative: Float), active(Float)
    }
    enum Delta: Equatable {
        case pan(Vec2)
        case pinch(Float)
        case rotate(Float)
    }
    struct Sample: Equatable {
        var delta: Delta
        var phase: GesturePhase
        var point: Vec2
        var hit: Vec2
        var cancelled = false
    }

    let first: UInt64
    let second: UInt64
    private let origin: Vec2
    private var midpoint: Vec2
    private var pan: Pan
    private var pinch: Pinch
    private var rotate: Rotate

    private static func angle(_ delta: Vec2) -> Float {
        atan2f(-delta.y, delta.x) * (180 / .pi)
    }

    private static func wrap(_ degrees: Float) -> Float {
        guard degrees.isFinite else { return 0 }
        var result = degrees.truncatingRemainder(dividingBy: 360)
        if result > 180 { result -= 360 }
        if result <= -180 { result += 360 }
        return result
    }

    init(_ a: TouchPoint, _ b: TouchPoint, wheel: Bool, magnify: Bool, twist: Bool) {
        first = a.id
        second = b.id
        let delta = Vec2(b.pos.x - a.pos.x, b.pos.y - a.pos.y)
        let span = hypotf(delta.x, delta.y)
        origin = Vec2((a.pos.x + b.pos.x) * 0.5, (a.pos.y + b.pos.y) * 0.5)
        midpoint = origin
        pan = wheel ? .armed : .disabled
        pinch = magnify ? .armed(span) : .disabled
        let angle = span.isFinite && span >= ArenaDefaults.minSpan ? Self.angle(delta) : nil
        rotate = twist ? .armed(previous: angle, cumulative: 0) : .disabled
    }

    mutating func move(_ a: Vec2, _ b: Vec2) -> [Sample] {
        let next = Vec2((a.x + b.x) * 0.5, (a.y + b.y) * 0.5)
        if next.x.isFinite, next.y.isFinite { midpoint = next }
        let delta = Vec2(b.x - a.x, b.y - a.y)
        let span = hypotf(delta.x, delta.y)
        var events: [Sample] = []
        func begin(_ value: Delta) {
            events.append(Sample(delta: value, phase: .began, point: midpoint, hit: origin))
        }
        func moved(_ value: Delta) {
            events.append(Sample(delta: value, phase: .changed, point: midpoint, hit: midpoint))
        }
        switch pan {
        case .disabled: break
        case .armed:
            let distance = Vec2(midpoint.x - origin.x, midpoint.y - origin.y)
            let length = hypotf(distance.x, distance.y)
            if length.isFinite, length > ArenaDefaults.panSlop {
                pan = .active(midpoint)
                begin(.pan(.zero))
                let scale = (length - ArenaDefaults.panSlop) / length
                moved(.pan(Vec2(distance.x * scale, distance.y * scale)))
            }
        case .active(let previous):
            let movement = Vec2(midpoint.x - previous.x, midpoint.y - previous.y)
            pan = .active(midpoint)
            if movement != .zero, movement.x.isFinite, movement.y.isFinite { moved(.pan(movement)) }
        }
        guard span.isFinite else { return events }
        let current = max(ArenaDefaults.minSpan, span)
        switch pinch {
        case .disabled: break
        case .armed(let initial):
            let distance = span - initial
            if !initial.isFinite {
                pinch = .armed(span)
            } else if abs(distance) > ArenaDefaults.spanSlop {
                let threshold = initial + (distance > 0 ? ArenaDefaults.spanSlop : -ArenaDefaults.spanSlop)
                let scale = current / max(ArenaDefaults.minSpan, threshold) - 1
                pinch = .active(current)
                // Once pinch wins, even sub-slop pan is required to preserve
                // both world anchors under a mixed pan and scale.
                if case .armed = pan {
                    pan = .active(midpoint)
                    begin(.pan(.zero))
                }
                begin(.pinch(0))
                moved(.pinch(scale.isFinite ? scale : 0))
            }
        case .active(let previous):
            let scale = current / previous - 1
            pinch = .active(current)
            moved(.pinch(scale.isFinite ? scale : 0))
        }
        guard span >= ArenaDefaults.minSpan else { return events }
        let angle = Self.angle(delta)
        guard angle.isFinite else { return events }
        switch rotate {
        case .disabled: break
        case .armed(let previous, let cumulative):
            let travel = cumulative + Self.wrap(angle - (previous ?? angle))
            if abs(travel) <= ArenaDefaults.rotateSlopDeg {
                rotate = .armed(previous: angle, cumulative: travel)
            } else {
                rotate = .active(angle)
                begin(.rotate(0))
                let slop = travel > 0 ? ArenaDefaults.rotateSlopDeg : -ArenaDefaults.rotateSlopDeg
                moved(.rotate(travel - slop))
            }
        case .active(let previous):
            rotate = .active(angle)
            let degrees = Self.wrap(angle - previous)
            if degrees != 0 { moved(.rotate(degrees)) }
        }
        return events
    }

    func end(lifted: Vec2 = .zero, remaining: Vec2 = .zero, cancelled: Bool) -> [Sample] {
        let final = Vec2((lifted.x + remaining.x) * 0.5, (lifted.y + remaining.y) * 0.5)
        let point = cancelled || !final.x.isFinite || !final.y.isFinite ? midpoint : final
        var events: [Sample] = []
        func ended(_ value: Delta) {
            events.append(Sample(delta: value, phase: .ended, point: point, hit: point, cancelled: cancelled))
        }
        if case .active = pan { ended(.pan(.zero)) }
        if case .active = pinch { ended(.pinch(0)) }
        if case .active = rotate { ended(.rotate(0)) }
        return events
    }
}
