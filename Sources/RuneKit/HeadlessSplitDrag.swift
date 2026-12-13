import Rune

// MARK: - Shared splitter math

private func positive(_ value: Float?) -> Float? {
    guard let value, value.isFinite, value > 0 else { return nil }
    return value
}

private func splitBounds(_ low: Float, _ high: Float) -> ClosedRange<Float>? {
    guard low.isFinite, high.isFinite || high == .infinity else { return nil }
    return low...max(low, high)
}

private func clamp(_ value: Float, to range: ClosedRange<Float>) -> Float {
    max(range.lowerBound, min(range.upperBound, value))
}

private func hitBound(_ next: Float, _ prior: Float, _ low: Float, _ high: Float) -> Bool {
    next != prior && (next == low || next == high)
}

private func changed(_ next: Float, _ prior: Float, _ epsilon: Float) -> Bool {
    guard let e = positive(epsilon) else { return next != prior }
    return abs(next - prior) > e
}

public func isPrimaryClick(_ clicks: Int) -> Bool { clicks <= 1 }

public func clampValue(_ value: Float, min: Float, max: Float) -> Float? {
    guard value.isFinite, let range = splitBounds(min, max) else { return nil }
    return clamp(value, to: range)
}

/// If the panes cannot both fit, share the available space in proportion
/// to their minima. The wide fallback avoids overflow for very large inputs.
public func ratioBounds(available: Float, minFirst: Float, minSecond: Float) -> (Float, Float) {
    guard available.isFinite, available > 0 else { return (0, 1) }
    let a = positive(minFirst) ?? 0, b = positive(minSecond) ?? 0
    let total = a + b
    if total >= available {
        let shared = total.isFinite ? a / total : Float(Double(a) / (Double(a) + Double(b)))
        return (shared, shared)
    }
    let low = clamp(a / available, to: 0...1)
    return (low, clamp(1 - b / available, to: low...1))
}

public func clampRatio(_ value: Float, available: Float, minFirst: Float, minSecond: Float) -> Float {
    let (low, high) = ratioBounds(available: available, minFirst: minFirst, minSecond: minSecond)
    return clamp(value.isFinite ? value : 0.5, to: low...high)
}

public extension Headless {
    enum DragDirection: Hashable, Sendable {
        case forward, reversed

        public static func fromReversed(_ reversed: Bool) -> Self { reversed ? .reversed : .forward }
        public var sign: Float { self == .reversed ? -1 : 1 }
        public func apply(_ delta: Float) -> Float { delta.isFinite ? sign * delta : 0 }
    }

    struct SplitDragConfig: Sendable, Equatable {
        public var direction: DragDirection = .forward
        public var threshold: Float = 0
        public var scale: Float = 1
        public var bucketStep: Float?
        public var epsilon: Float = .ulpOfOne
        public var ignoreMultiClick = false

        public init() {}
        public static func points() -> Self { Self() }
        public static func ratio(_ available: Float) -> Self { Self().scale(available) }

        public func direction(_ direction: DragDirection) -> Self {
            var c = self; c.direction = direction; return c
        }
        public func reversed(_ reversed: Bool = true) -> Self { direction(.fromReversed(reversed)) }
        public func threshold(_ value: Float) -> Self { var c = self; c.threshold = positive(value) ?? 0; return c }
        public func scale(_ value: Float) -> Self { var c = self; c.scale = value; return c }
        public func bucketStep(_ value: Float?) -> Self { var c = self; c.bucketStep = positive(value); return c }
        public func epsilon(_ value: Float) -> Self { var c = self; c.epsilon = positive(value) ?? 0; return c }
        public func ignoreMultiClick(_ on: Bool = true) -> Self { var c = self; c.ignoreMultiClick = on; return c }
    }

    enum DragAnchor: Hashable, Sendable {
        case initial, reanchoredPending, reanchored
    }

    enum SplitDragEvent: Sendable, Equatable {
        case press(origin: Float, value: Float, min: Float, max: Float, clicks: Int = 1)
        case moved(position: Float)
        case reanchor(origin: Float, baseValue: Float, min: Float, max: Float)
        case release
        case cancel
        case reset(value: Float)
    }

    enum SplitDragEffect: Sendable, Equatable {
        case updateLive(Float)
        case commit(value: Float, changed: Bool)
        case cancel(restore: Float, changed: Bool)
        case reset(value: Float)
    }

    struct SplitDragEffects: Sendable, Equatable {
        public var effect: SplitDragEffect?
        public var becameDragging: Bool
        public var bucketOrBoundCrossed: Bool

        public init(effect: SplitDragEffect? = nil, becameDragging: Bool = false, bucketOrBoundCrossed: Bool = false) {
            self.effect = effect
            self.becameDragging = becameDragging
            self.bucketOrBoundCrossed = bucketOrBoundCrossed
        }

        public static let empty = Self()
        public var isEmpty: Bool { effect == nil && !becameDragging && !bucketOrBoundCrossed }
        public var live: Float? {
            if case .updateLive(let value) = effect { return value }
            return nil
        }
    }

    /// One drag in points or fractions. The press value survives changes to
    /// the measured bounds, so a cancelled drag can always restore the model.
    enum SplitDragState: Sendable, Equatable {
        case idle
        case pressed(origin: Float, baseValue: Float, initialValue: Float, min: Float, max: Float, reanchored: Bool)
        case dragging(origin: Float, baseValue: Float, initialValue: Float, current: Float,
                      bucketBaseline: Float, min: Float, max: Float, anchor: DragAnchor)

        public init() { self = .idle }
        public var isIdle: Bool { if case .idle = self { return true }; return false }
        public var isPressed: Bool { if case .pressed = self { return true }; return false }
        public var isDragging: Bool { if case .dragging = self { return true }; return false }
        public var isActive: Bool { !isIdle }

        public var initialValue: Float? {
            switch self {
            case .idle: nil
            case let .pressed(_, _, value, _, _, _), let .dragging(_, _, value, _, _, _, _, _): value
            }
        }

        public var baseValue: Float? {
            switch self {
            case .idle: nil
            case let .pressed(_, value, _, _, _, _), let .dragging(_, value, _, _, _, _, _, _): value
            }
        }

        public var currentValue: Float? {
            switch self {
            case .idle: nil
            case let .pressed(_, base, _, lo, hi, true),
                 let .dragging(_, base, _, _, _, lo, hi, .reanchoredPending):
                max(lo, min(hi, base))
            case let .pressed(_, _, value, _, _, false), let .dragging(_, _, _, value, _, _, _, _): value
            }
        }

        public var bounds: (Float, Float)? {
            switch self {
            case .idle: nil
            case let .pressed(_, _, _, lo, hi, _), let .dragging(_, _, _, _, _, lo, hi, _): (lo, hi)
            }
        }

        public func sameBits(_ other: Self) -> Bool {
            switch (self, other) {
            case (.idle, .idle): true
            case let (.pressed(o, b, i, l, h, a), .pressed(p, c, j, m, n, d)):
                a == d && o.bitPattern == p.bitPattern && b.bitPattern == c.bitPattern
                    && i.bitPattern == j.bitPattern && l.bitPattern == m.bitPattern && h.bitPattern == n.bitPattern
            case let (.dragging(o, b, i, v, k, l, h, a), .dragging(p, c, j, w, z, m, n, d)):
                a == d && o.bitPattern == p.bitPattern && b.bitPattern == c.bitPattern
                    && i.bitPattern == j.bitPattern && l.bitPattern == m.bitPattern && h.bitPattern == n.bitPattern
                    && v.bitPattern == w.bitPattern && k.bitPattern == z.bitPattern
            default: false
            }
        }

        @discardableResult
        public mutating func step(_ event: SplitDragEvent, _ config: SplitDragConfig = .points()) -> SplitDragEffects {
            switch event {
            case let .press(origin, value, lo, hi, clicks):
                guard !config.ignoreMultiClick || isPrimaryClick(clicks),
                      origin.isFinite, value.isFinite, let range = splitBounds(lo, hi) else { return .empty }
                self = .pressed(origin: origin, baseValue: value, initialValue: value,
                                min: range.lowerBound, max: range.upperBound, reanchored: false)
            case let .reanchor(origin, base, lo, hi):
                guard origin.isFinite, base.isFinite, let range = splitBounds(lo, hi) else { return .empty }
                switch self {
                case .idle: break
                case let .pressed(_, _, initial, _, _, _):
                    self = .pressed(origin: origin, baseValue: base, initialValue: initial,
                                    min: range.lowerBound, max: range.upperBound, reanchored: true)
                case let .dragging(_, _, initial, value, bucket, _, _, _):
                    self = .dragging(origin: origin, baseValue: base, initialValue: initial,
                                     current: value, bucketBaseline: bucket, min: range.lowerBound, max: range.upperBound,
                                     anchor: .reanchoredPending)
                }
            case let .moved(position): return move(position, config)
            case .release, .cancel:
                guard let initial = initialValue, let value = currentValue else { return .empty }
                let modified: Bool
                switch self {
                case .idle: return .empty
                case .pressed(_, _, _, _, _, let anchored): modified = anchored
                case let .dragging(_, _, _, _, bucket, lo, hi, anchor):
                    modified = anchor != .initial || bucket != initial || changed(value, initial, config.epsilon)
                        || (value != initial && (value == lo || value == hi || initial <= lo || initial >= hi))
                }
                self = .idle
                return SplitDragEffects(effect: event == .cancel
                    ? .cancel(restore: initial, changed: modified)
                    : .commit(value: value, changed: modified))
            case .reset(let value):
                guard value.isFinite else { return .empty }
                self = .idle
                return SplitDragEffects(effect: .reset(value: value))
            }
            return .empty
        }

        private mutating func move(_ position: Float, _ config: SplitDragConfig) -> SplitDragEffects {
            guard position.isFinite, let scale = positive(config.scale) else { return .empty }
            let origin, base, initial, current, bucket, lo, hi: Float
            let first, anchored: Bool
            switch self {
            case .idle: return .empty
            case let .pressed(o, b, i, l, h, a):
                (origin, base, initial, current, bucket, lo, hi) = (o, b, i, i, i, l, h)
                first = true
                anchored = a
            case let .dragging(o, b, i, c, k, l, h, a):
                (origin, base, initial, current, bucket, lo, hi) = (o, b, i, c, k, l, h)
                first = false
                anchored = a != .initial
            }
            let travel = position - origin
            guard travel.isFinite else { return .empty }
            if first, travel == 0 || abs(travel) < (positive(config.threshold) ?? 0) { return .empty }
            let raw = base + config.direction.apply(travel) / scale
            guard raw.isFinite else { return .empty }
            let next = max(lo, min(hi, raw))
            var crossed = false
            if let stride = positive(config.bucketStep) {
                if hitBound(next, bucket, lo, hi) {
                    crossed = true
                } else if changed(next, bucket, config.epsilon) {
                    let index = next / stride, previous = bucket / stride
                    crossed = index.isFinite && previous.isFinite && index.rounded(.down) != previous.rounded(.down)
                }
            }
            let emit = changed(next, current, config.epsilon) || hitBound(next, current, lo, hi)
                || current < lo || current > hi || (crossed && next != current)
            self = .dragging(origin: origin, baseValue: base, initialValue: initial, current: emit ? next : current,
                             bucketBaseline: crossed ? next : bucket, min: lo, max: hi,
                             anchor: anchored ? .reanchored : .initial)
            return SplitDragEffects(effect: emit ? .updateLive(next) : nil, becameDragging: first,
                                    bucketOrBoundCrossed: crossed)
        }
    }

    enum SplitKeyAxis: Hashable, Sendable { case horizontal, vertical }

    struct SplitKeyConfig: Equatable, Sendable {
        public var axis: SplitKeyAxis
        public var direction: DragDirection
        public var fine: Float?
        public var coarse: Float?
        public var min: Float
        public var max: Float
        public var home: Float?
        public var end: Float?
        public var epsilon: Float = .ulpOfOne

        public init(axis: SplitKeyAxis, direction: DragDirection = .forward, fine: Float, coarse: Float,
                    min: Float, max: Float) {
            self.axis = axis
            self.direction = direction
            self.fine = positive(fine)
            self.coarse = positive(coarse)
            self.min = min
            self.max = max
        }

        public static func horizontal(_ direction: DragDirection, fine: Float, coarse: Float, min: Float, max: Float) -> Self {
            Self(axis: .horizontal, direction: direction, fine: fine, coarse: coarse, min: min, max: max)
        }
        public static func vertical(_ direction: DragDirection, fine: Float, coarse: Float, min: Float, max: Float) -> Self {
            Self(axis: .vertical, direction: direction, fine: fine, coarse: coarse, min: min, max: max)
        }
        public static func shiftOnly(_ axis: SplitKeyAxis, direction: DragDirection, coarse: Float, min: Float, max: Float) -> Self {
            Self(axis: axis, direction: direction, fine: 0, coarse: coarse, min: min, max: max)
        }

        public func home(_ value: Float) -> Self { var c = self; c.home = value; return c }
        public func end(_ value: Float) -> Self { var c = self; c.end = value; return c }
        public func epsilon(_ value: Float) -> Self { var c = self; c.epsilon = positive(value) ?? 0; return c }
    }

    enum SplitKeyOutcome: Equatable, Sendable {
        case unhandled
        case set(value: Float, changed: Bool)
    }
}

public func stepKey(_ current: Float, _ event: KeyEvent, _ config: Headless.SplitKeyConfig) -> Headless.SplitKeyOutcome {
    let mods = event.mods
    guard !mods.cmd, !mods.ctrl, !mods.alt, !mods.logo, let range = splitBounds(config.min, config.max) else { return .unhandled }
    let next: Float
    switch (config.axis, event.key) {
    case (.horizontal, .arrowRight), (.vertical, .arrowDown), (.horizontal, .arrowLeft), (.vertical, .arrowUp):
        guard let amount = positive(mods.shift ? config.coarse : config.fine), current.isFinite else { return .unhandled }
        let forward = event.key == .arrowRight || event.key == .arrowDown
        let raw = current + config.direction.apply(forward ? amount : -amount)
        guard raw.isFinite else { return .unhandled }
        next = clamp(raw, to: range)
    case (_, .home), (_, .end):
        let end = event.key == .end
        guard !mods.shift, let value = end ? config.end : config.home else { return .unhandled }
        if value.isFinite {
            next = clamp(value, to: range)
        } else if end && value == .infinity && range.upperBound.isFinite {
            next = range.upperBound
        } else if end && value == .infinity && current.isFinite {
            next = clamp(current, to: range)
        } else {
            return .unhandled
        }
    default: return .unhandled
    }
    let modified = !current.isFinite || changed(next, current, config.epsilon)
        || hitBound(next, current, range.lowerBound, range.upperBound)
    return .set(value: next, changed: modified)
}
