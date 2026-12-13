import Foundation

/// CSS / WebKit cubic Bézier timing function `P0=(0,0), P1=(x1,y1), P2=(x2,y2), P3=(1,1)`.
public struct CubicBezier: Sendable, Hashable, Codable {
    public var x1: Float
    public var y1: Float
    public var x2: Float
    public var y2: Float

    public init(_ x1: Float, _ y1: Float, _ x2: Float, _ y2: Float) {
        self.x1 = x1.clamped(to: 0...1)
        self.y1 = y1
        self.x2 = x2.clamped(to: 0...1)
        self.y2 = y2
    }

    public static let EASE = CubicBezier(0.25, 0.1, 0.25, 1.0)
    public static let EASE_IN = CubicBezier(0.42, 0.0, 1.0, 1.0)
    public static let EASE_OUT = CubicBezier(0.0, 0.0, 0.58, 1.0)
    public static let EASE_IN_OUT = CubicBezier(0.42, 0.0, 0.58, 1.0)
    public static let ENTER = CubicBezier(0.2, 0.8, 0.2, 1.0)
    public static let EXIT = CubicBezier(0.4, 0.0, 1.0, 1.0)
    public static let OVERSHOOT = CubicBezier(0.34, 1.45, 0.64, 1.0)
    public static let DRAW_ON = CubicBezier(0.45, 0.0, 0.2, 1.0)

    @inlinable
    func sampleCurveX(_ t: Float) -> Float {
        let cx = 3.0 * x1
        let bx = 3.0 * (x2 - x1) - cx
        let ax = 1.0 - cx - bx
        return ((ax * t + bx) * t + cx) * t
    }

    @inlinable
    func sampleCurveY(_ t: Float) -> Float {
        let cy = 3.0 * y1
        let by = 3.0 * (y2 - y1) - cy
        let ay = 1.0 - cy - by
        return ((ay * t + by) * t + cy) * t
    }

    @inlinable
    func sampleCurveDerivativeX(_ t: Float) -> Float {
        let cx = 3.0 * x1
        let bx = 3.0 * (x2 - x1) - cx
        let ax = 1.0 - cx - bx
        return (3.0 * ax * t + 2.0 * bx) * t + cx
    }

    @inlinable
    func sampleCurveDerivativeY(_ t: Float) -> Float {
        let cy = 3.0 * y1
        let by = 3.0 * (y2 - y1) - cy
        let ay = 1.0 - cy - by
        return (3.0 * ay * t + 2.0 * by) * t + cy
    }

    /// Solve `x(t) = u` using Newton-Raphson (up to 8 iterations) with bisection fallback.
    public func solveCurveX(_ u: Float) -> Float {
        if u <= 0 { return 0 }
        if u >= 1 { return 1 }

        var t = u
        for _ in 0..<8 {
            let x = sampleCurveX(t) - u
            if abs(x) < 1e-7 {
                return t
            }
            let d = sampleCurveDerivativeX(t)
            if abs(d) < 1e-6 {
                break
            }
            t = (t - x / d).clamped(to: 0...1)
        }

        var t0: Float = 0
        var t1: Float = 1
        t = u
        for _ in 0..<40 {
            let x = sampleCurveX(t)
            if abs(x - u) < 1e-7 {
                return t
            }
            if u > x {
                t0 = t
            } else {
                t1 = t
            }
            t = (t0 + t1) * 0.5
        }
        return t
    }

    /// Eased progress without the velocity used to retarget a tween.
    public func eval(_ u: Float) -> Float { sample(u) }

    /// Solve the time coordinate once for both the value and the velocity.
    public func evalWithSlope(_ u: Float) -> (Float, Float) {
        if x1 == y1 && x2 == y2 { return (sample(u), 1) }
        if u <= 0 { return (0, slope(at: 0)) }
        if u >= 1 { return (1, slope(at: 1)) }
        let t = solveCurveX(u)
        return (sampleCurveY(t), slope(at: t))
    }

    /// Evaluates `y` at normalized time `u in [0, 1]`.
    public func sample(_ u: Float) -> Float {
        if u <= 0 { return 0 }
        if u >= 1 { return 1 }
        if x1 == y1 && x2 == y2 { return u }
        let t = solveCurveX(u)
        return sampleCurveY(t)
    }

    /// Evaluates `dy/du` at normalized time `u in [0, 1]`.
    public func derivative(_ u: Float) -> Float {
        if x1 == y1 && x2 == y2 { return 1 }
        return slope(at: solveCurveX(u))
    }

    private func slope(at t: Float) -> Float {
        let dx = sampleCurveDerivativeX(t)
        let dy = sampleCurveDerivativeY(t)
        if abs(dx) < 1e-6 {
            return dy == 0 ? 0 : (dy > 0 ? 1e3 : -1e3)
        }
        return dy / dx
    }
}

public enum StepPosition: Sendable, Hashable, Codable {
    case jumpStart
    case jumpEnd
    case jumpNone
    case jumpBoth
}

/// Parametric easing function over normalized progress `u in [0, 1]`.
public enum Easing: Sendable, Hashable {
    case linear
    case cubicBezier(CubicBezier)
    case steps(UInt16, StepPosition)
    /// Piecewise-linear lookup table `(u, value)` with `u` monotonically increasing in `[0, 1]`.
    case piecewise([Vec2])

    public static let ease = Easing.cubicBezier(.EASE)
    public static let easeIn = Easing.cubicBezier(.EASE_IN)
    public static let easeOut = Easing.cubicBezier(.EASE_OUT)
    public static let easeInOut = Easing.cubicBezier(.EASE_IN_OUT)
    public static let enter = Easing.cubicBezier(.ENTER)
    public static let exit = Easing.cubicBezier(.EXIT)
    public static let overshoot = Easing.cubicBezier(.OVERSHOOT)
    public static let drawOn = Easing.cubicBezier(.DRAW_ON)

    public func sample(_ u: Float) -> Float {
        switch self {
        case .linear:
            if u <= 0 { return 0 }
            if u >= 1 { return 1 }
            return u
        case .cubicBezier(let cb):
            if u <= 0 { return 0 }
            if u >= 1 { return 1 }
            return cb.sample(u)
        case .steps(let rawCount, let pos):
            if u >= 1 { return 1 }
            if u <= 0 && pos != .jumpStart && pos != .jumpBoth { return 0 }
            let n = Float(max(1, rawCount))
            let bucket = floorf(max(0, u) * n)
            switch pos {
            case .jumpEnd:
                return (bucket / n).clamped(to: 0...1)
            case .jumpStart:
                return ((bucket + 1) / n).clamped(to: 0...1)
            case .jumpNone:
                let denom = max(1, n - 1)
                return (bucket / denom).clamped(to: 0...1)
            case .jumpBoth:
                return ((bucket + 1) / (n + 1)).clamped(to: 0...1)
            }
        case .piecewise(let pts):
            return piecewiseSample(u, pts).0
        }
    }

    /// Eased progress at normalized time `u`.
    public func eval(_ u: Float) -> Float { sample(u) }

    public func evalWithSlope(_ u: Float) -> (Float, Float) {
        switch self {
        case .linear: return (sample(u), derivative(u))
        case .cubicBezier(let curve): return curve.evalWithSlope(u)
        case .steps: return (sample(u), 0)
        case .piecewise(let stops): return piecewiseSample(u, stops)
        }
    }

    public func derivative(_ u: Float) -> Float {
        switch self {
        case .linear:
            return (u >= 0 && u <= 1) ? 1.0 : 0.0
        case .cubicBezier(let cb):
            return cb.derivative(u)
        case .steps:
            return 0.0
        case .piecewise(let pts):
            return piecewiseSample(u, pts).1
        }
    }

    /// Find the first stop strictly to the right. A vertical jump belongs
    /// to the following segment, including when scheduling a dwell timer.
    private func rightStop(_ x: Float, _ stops: [Vec2]) -> Int {
        var lo = 1, hi = stops.count - 1
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if stops[mid].x <= x { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func piecewiseSample(_ u: Float, _ stops: [Vec2]) -> (Float, Float) {
        guard let first = stops.first, let last = stops.last else { return (u.clamped(to: 0...1), 1) }
        guard stops.count > 1 else { return (first.y, 0) }
        let x = min(max(u, first.x), last.x)
        let index = rightStop(x, stops)
        let a = stops[index - 1], b = stops[index]
        let span = b.x - a.x
        guard span > 0 else { return (b.y, 0) }
        let slope = (b.y - a.y) / span
        return (a.y + (x - a.x) * slope, slope)
    }
}

extension Easing {
    /// End phase of the current constant segment, including clamped leading/trailing
    /// holds. A malformed table cannot safely suppress a frame.
    public func flatSegmentEnd(_ x: Double) -> Double? {
        guard case .piecewise(let stops) = self, (0..<1).contains(x),
              let first = stops.first, let last = stops.last,
              stops.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
              zip(stops, stops.dropFirst()).allSatisfy({ $0.x <= $1.x }) else { return nil }
        if stops.count == 1 { return 1 }
        let phase = Float(x)
        let value = piecewiseSample(phase, stops).0
        guard value.isFinite else { return nil }
        if phase >= last.x { return last.x < 1 ? 1 : nil }
        var end = phase < first.x ? min(1, Double(first.x)) : x
        var index = rightStop(max(phase, first.x), stops)
        while index < stops.count && stops[index - 1].y == value && stops[index].y == value {
            end = max(end, min(1, Double(stops[index].x)))
            index += 1
        }
        if index == stops.count { end = 1 }
        return end > x ? end : nil
    }

    /// True for continuous non-decreasing curves mapping the unit interval onto itself.
    public var isMonotonicUnit: Bool {
        switch self {
        case .linear: return true
        case .steps: return false
        case .cubicBezier(let curve): return curve.isMonotonicUnit
        case .piecewise(let points):
            guard let first = points.first, let last = points.last else { return true }
            guard first.x >= 0, last.x <= 1, first.y == 0, last.y == 1 else { return false }
            return zip(points, points.dropFirst()).allSatisfy { a, b in
                a.x <= b.x && a.y <= b.y && (a.x != b.x || a.y == b.y)
            }
        }
    }
}

extension CubicBezier {
    public var isMonotonicUnit: Bool {
        guard (0...1).contains(x1), (0...1).contains(x2),
              y1.isFinite, y2.isFinite, y1 >= 0, y2 <= 1 else { return false }
        // The endpoint slopes are nonnegative. Only an interior minimum of
        // y'(t) = a*t² + b*t + c can reverse direction.
        let c = 3 * Double(y1)
        let b = 2 * (3 * (Double(y2) - Double(y1)) - c)
        let a = 3 * (1 - c - b / 2)
        if a > 0 && b < 0 && -b < 2 * a { return 4 * a * c >= b * b }
        return true
    }
}
