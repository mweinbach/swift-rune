import Rune

/// The pointer may land this many points outside the knob and still grab it.
public let knobGrabSlop: Float = 2

public func normalizeRange(_ minimum: Float, _ maximum: Float) -> ClosedRange<Float> {
    guard minimum.isFinite, maximum.isFinite else { return 0...1 }
    return minimum...max(minimum, maximum)
}

private func positiveStep(_ value: Float) -> Double? { value > 0 && value.isFinite ? Double(value) : nil }

/// Use Double for the span and snapping arithmetic so the entire finite Float
/// range remains usable, including opposite endpoints near greatestFiniteMagnitude.
public struct SliderSpec: Sendable, Equatable {
    public let value: Float
    public let min: Float
    public let max: Float
    public let explicitStep: Double?
    public let explicitKbdStep: Double?
    public let kbdStep: Double
    public let knob: Float
    public let knobless: Bool
    public let mixed: Bool

    public init(
        value: Float, range: ClosedRange<Float> = 0...1, step: Float = 0,
        keyboardStep: Float = 0, knob: Float = 0, knobless: Bool = false, mixed: Bool = false
    ) {
        let bounds = normalizeRange(range.lowerBound, range.upperBound)
        min = bounds.lowerBound
        max = bounds.upperBound
        self.value = value.isNaN ? min : value.clamped(to: bounds)
        explicitStep = positiveStep(step)
        explicitKbdStep = positiveStep(keyboardStep)
        kbdStep = explicitKbdStep ?? explicitStep ?? (Double(max) - Double(min)) / 20
        self.knob = knobless ? 0 : kitNonNeg(knob)
        self.knobless = knobless
        self.mixed = mixed
    }

    public var min64: Double { Double(min) }
    public var max64: Double { Double(max) }
    public var span64: Double { max64 - min64 }
    public var a11yValue: Double { mixed ? .nan : Double(value) }

    public func frac(_ value: Float) -> Float {
        guard span64 > 0, !value.isNaN else { return 0 }
        return Float(((Double(value) - min64) / span64).clamped(to: 0...1))
    }

    public func snap(_ target: Double) -> Float {
        let clamped = target.clamped(to: min64...max64)
        guard let step = explicitStep else { return Float(clamped) }
        let n = ((clamped - min64) / step).rounded()
        return Float((min64 + n * step).clamped(to: min64...max64))
    }

    public func valueFromFrac(_ fraction: Float) -> Float {
        snap(min64 + Double(fraction.clamped(to: 0...1)) * span64)
    }

    public func stepBy(_ current: Float, delta: Int) -> Float {
        guard span64 > 0, kbdStep > 0 else { return min }
        let target = Double(current) + Double(delta) * kbdStep
        return explicitKbdStep != nil ? Float(target.clamped(to: min64...max64)) : snap(target)
    }

    public func limit(_ toMax: Bool) -> Float { toMax ? max : min }

    public func valueFromA11y(_ current: Float, target: Double) -> Float {
        target.isFinite ? snap(target) : current
    }
}

internal typealias SliderBinding = SliderSpec

public enum RangeHandle: Sendable, Hashable {
    case low, high
    internal func pick(_ low: Float, _ high: Float) -> Float { self == .low ? low : high }
}

/// The two handles use one global step lattice and respect each other's live
/// position. A minimum gap can fall between two steps.
public struct RangeSliderSpec: Sendable, Equatable {
    public let low: Float
    public let high: Float
    public let min: Float
    public let max: Float
    public let gap: Double
    public let explicitStep: Double?
    public let kbdStep: Double
    public let knob: Float
    public let fallbackWidth: Float

    public init(
        low: Float, high: Float, range: ClosedRange<Float> = 0...1, step: Float = 0,
        minGap: Float = 0, knob: Float = 0, fallbackWidth: Float = 0
    ) {
        let limits = normalizeRange(range.lowerBound, range.upperBound)
        min = limits.lowerBound
        max = limits.upperBound
        let span = Double(max) - Double(min)
        gap = Swift.min(Double(kitNonNeg(minGap)), span)
        explicitStep = positiveStep(step)
        kbdStep = explicitStep ?? span / 20
        var lo = low.isNaN ? min : low.clamped(to: limits)
        var hi = high.isNaN ? max : high.clamped(to: limits)
        if Double(hi) - Double(lo) < gap {
            hi = Float(Swift.min(Double(lo) + gap, Double(max)))
            lo = Float(Swift.max(Double(hi) - gap, Double(min)))
        }
        self.low = lo.clamped(to: limits)
        self.high = hi.clamped(to: self.low...max)
        self.knob = kitNonNeg(knob)
        self.fallbackWidth = kitNonNeg(fallbackWidth)
    }

    public var min64: Double { Double(min) }
    public var max64: Double { Double(max) }
    public var span64: Double { max64 - min64 }

    public func frac(_ value: Float) -> Float {
        guard span64 > 0, !value.isNaN else { return 0 }
        return Float(((Double(value) - min64) / span64).clamped(to: 0...1))
    }

    public func bounds(_ handle: RangeHandle, low: Float, high: Float) -> (min: Double, max: Double) {
        switch handle {
        case .low: return (min64, (Double(high) - gap).clamped(to: min64...max64))
        case .high: return ((Double(low) + gap).clamped(to: min64...max64), max64)
        }
    }

    public func snapIn(_ target: Double, boundMin: Double, boundMax: Double) -> Float {
        let lo = Swift.min(boundMin, boundMax), hi = Swift.max(boundMin, boundMax)
        let lower = Float(lo).clamped(to: min...max)
        let upper = Float(hi).clamped(to: lower...max)
        let clamped = target.clamped(to: lo...hi)
        guard let step = explicitStep else { return Float(clamped).clamped(to: lower...upper) }
        let n = ((clamped - min64) / step).rounded()
        guard n.isFinite else { return Float(clamped).clamped(to: lower...upper) }
        func onLattice(_ index: Double) -> Float {
            Float((min64 + index * step).clamped(to: min64...max64))
        }
        let candidate = onLattice(n)
        if candidate > upper {
            let below = onLattice(n - 1)
            return (lower...upper).contains(below) ? below : upper
        }
        if candidate < lower {
            let above = onLattice(n + 1)
            return (lower...upper).contains(above) ? above : lower
        }
        return candidate
    }

    public func valueFromFrac(_ fraction: Float, boundMin: Double, boundMax: Double) -> Float {
        let target = min64 + Double(fraction.clamped(to: 0...1)) * span64
        return snapIn(target, boundMin: boundMin, boundMax: boundMax)
    }

    public func stepBy(_ handle: RangeHandle, low: Float, high: Float, delta: Int) -> Float {
        let current = handle.pick(low, high)
        guard span64 > 0, kbdStep > 0 else { return current }
        let (lo, hi) = bounds(handle, low: low, high: high)
        return snapIn(Double(current) + Double(delta) * kbdStep, boundMin: lo, boundMax: hi)
    }

    public func limitFor(_ handle: RangeHandle, low: Float, high: Float, toMax: Bool) -> Float {
        if handle == .low && !toMax { return min }
        if handle == .high && toMax { return max }
        let (lo, hi) = bounds(handle, low: low, high: high)
        return snapIn(toMax ? hi : lo, boundMin: lo, boundMax: hi)
    }

    public func valueFromA11y(_ handle: RangeHandle, low: Float, high: Float, target: Double) -> Float {
        guard target.isFinite else { return handle.pick(low, high) }
        let (lo, hi) = bounds(handle, low: low, high: high)
        return snapIn(target, boundMin: lo, boundMax: hi)
    }
}

public typealias SliderChangeHandler = PairEventHandler<Float, Bool, Void>

public final class RangeSliderChangeHandler {
    public typealias Erased = (inout StateAccess, RangeHandle, Float, Bool, inout Tx) -> Void
    private let body: Erased
    private init(erased: @escaping Erased) { body = erased }

    public convenience init<S>(_ f: @escaping (inout S, RangeHandle, Float, Bool, inout Tx) -> Void) {
        self.init(erased: { state, which, value, done, tx in
            state.downcast(S.self) { f(&$0, which, value, done, &tx) }
        })
    }

    public static func fromErased(_ f: @escaping Erased) -> RangeSliderChangeHandler {
        RangeSliderChangeHandler(erased: f)
    }

    public static func any(_ f: @escaping (RangeHandle, Float, Bool, inout Tx) -> Void) -> RangeSliderChangeHandler {
        .fromErased { _, which, value, done, tx in f(which, value, done, &tx) }
    }

    public func call(_ state: inout StateAccess, _ which: RangeHandle, _ value: Float, _ done: Bool, _ tx: inout Tx) {
        body(&state, which, value, done, &tx)
    }

    public func call<S>(_ state: inout S, _ which: RangeHandle, _ value: Float, _ done: Bool, _ tx: inout Tx) {
        StateAccess.one(&state) { body(&$0, which, value, done, &tx) }
    }
}
