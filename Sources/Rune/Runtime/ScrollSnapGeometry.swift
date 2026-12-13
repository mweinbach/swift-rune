import RuneMotion

/// Snap geometry is kept in logical document coordinates. Collapse an
/// over-constrained pair of sides to its midpoint rather than inverting it.
internal struct ScrollSnapInterval: Equatable {
    static let tolerance: Double = 1e-3
    let low: Double
    let high: Double

    init(_ low: Double, _ high: Double) {
        let midpoint = (low + high) * 0.5
        self.low = high < low ? midpoint : low
        self.high = high < low ? midpoint : high
    }

    var length: Double { high - low }
    var midpoint: Double { (high + low) * 0.5 }

    static func port(_ rect: MotionRect, padding p: SIMD4<Float>, rtl: Bool, horizontal: Bool) -> Self {
        if horizontal {
            let width = Double(max(0, rect.width))
            return Self(Double(rtl ? p[1] : p[3]), width - Double(rtl ? p[3] : p[1]))
        }
        return Self(Double(p[0]), Double(max(0, rect.height)) - Double(p[2]))
    }

    static func area(
        _ item: MotionRect, in port: MotionRect, margin m: SIMD4<Float>, rtl: Bool, horizontal: Bool,
        origin: Double
    ) -> Self {
        if horizontal {
            return rtl
                ? Self(Double(port.right - item.right) - Double(m[1]), Double(port.right - item.left) + Double(m[3]))
                : Self(Double(item.left - port.left) - Double(m[3]), Double(item.right - port.left) + Double(m[1]))
        }
        return Self(
            origin + Double(item.top - port.top) - Double(m[0]),
            origin + Double(item.bottom - port.top) + Double(m[2])
        )
    }

    func overlaps(_ area: Self, at offset: Double) -> Bool {
        let start = offset + low
        let end = offset + high
        let eps = Self.tolerance
        if length <= eps { return area.low <= start + eps && area.high >= end - eps }
        if area.length <= eps { return area.low > start + eps && area.high < end - eps }
        return area.high > start + eps && area.low < end - eps
    }

    func contains(_ offset: Double) -> Bool {
        offset >= low - Self.tolerance && offset <= high + Self.tolerance
    }

    func threshold(_ type: ScrollSnapType) -> Double {
        switch type {
        case .none: 0
        case .mandatory: .infinity
        case .proximity: min(length / 3, 200)
        }
    }

    /// Within an oversized item the viewport can move freely. Its two
    /// edges still participate in mandatory snapping and directional stops.
    func target(
        _ area: Self, align: ScrollSnapAlign, maximum: Double, intended: Double, mandatory: Bool
    ) -> (offset: Double, covering: Self?)? {
        guard align != .none else { return nil }
        func clamped(_ value: Double) -> Double { min(max(0, value), max(0, maximum)) }
        var covering: Self?
        if length > Self.tolerance, area.length > length + Self.tolerance,
           length.isFinite, area.length.isFinite {
            let range = Self(clamped(area.low - low), clamped(area.high - high))
            if range.length > Self.tolerance {
                covering = range
                if intended.isFinite && (mandatory || range.contains(intended)) {
                    return (min(range.high, max(range.low, intended)), range)
                }
            }
        }
        let raw: Double
        switch align {
        case .none: return nil
        case .start: raw = area.low - low
        case .center: raw = area.midpoint - midpoint
        case .end: raw = area.high - high
        }
        return (raw.isFinite ? clamped(raw) : 0, covering)
    }
}

internal struct ScrollSnapHit {
    let id: NodeId
    let offset: Double
}

/// Prefer the nearest alignment in the requested direction, breaking ties
/// by the cross-axis alignment, then by the currently snapped item.
internal struct ScrollSnapResolver {
    private static let epsilon = ScrollSnapInterval.tolerance
    private static let directionThreshold = 0.25
    private struct Choice {
        let hit: ScrollSnapHit
        let distance: Double
        let cross: Double
        let preferred: Bool

        func beats(_ other: Choice?) -> Bool {
            guard let other else { return true }
            if abs(distance - other.distance) > epsilon { return distance < other.distance }
            if abs(cross - other.cross) > epsilon { return cross < other.cross }
            return preferred && !other.preferred
        }
    }

    let intended: Double
    let start: Double?
    let direction: Double
    let threshold: Double
    let mandatory: Bool
    let preferred: NodeId?
    private var nearest: Choice?
    private var directional: Choice?
    private var firstStop: Choice?

    init(
        intended: Double, maximum: Double, start: Double?, direction: Double, port: ScrollSnapInterval,
        type: ScrollSnapType, preferred: NodeId?
    ) {
        self.intended = min(max(0, intended), max(0, maximum))
        self.direction = direction == 0 ? 0 : direction > 0 ? 1 : -1
        self.start = self.direction == 0 ? nil : start
        self.threshold = port.threshold(type)
        self.mandatory = type.isMandatory
        self.preferred = preferred
    }

    mutating func visit(_ hit: ScrollSnapHit, covering: ScrollSnapInterval?, stop: ScrollSnapStop, cross: Double) {
        let choice = Choice(hit: hit, distance: abs(hit.offset - intended), cross: cross, preferred: hit.id == preferred)
        let close = choice.distance <= threshold + Self.epsilon
        if close && choice.beats(nearest) { nearest = choice }
        guard let start else { return }
        let covered = covering.map { range in
            let limit = direction > 0 ? range.high : range.low
            return range.contains(intended) && (intended - start) * direction >= 0
                && (limit - start) * direction > Self.directionThreshold
        } ?? false
        let ahead = covered || (hit.offset - start) * direction > Self.directionThreshold
        if close && ahead && choice.beats(directional) { directional = choice }
        if stop == .always {
            let offset = covering.map { direction > 0 ? $0.low : $0.high } ?? hit.offset
            let distance = (offset - start) * direction
            let next = Choice(
                hit: ScrollSnapHit(id: hit.id, offset: offset), distance: distance, cross: cross, preferred: choice.preferred
            )
            if distance > Self.directionThreshold && next.beats(firstStop) { firstStop = next }
        }
    }

    var result: ScrollSnapHit? {
        guard start != nil else { return nearest?.hit }
        let choice = directional ?? (mandatory ? nearest : nil)
        if let stop = firstStop?.hit {
            if let hit = choice?.hit {
                if (hit.offset - stop.offset) * direction > Self.epsilon { return stop }
            } else if (stop.offset - intended) * direction <= Self.epsilon { return stop }
        }
        return choice?.hit
    }

    static func flingDistance(_ velocity: Float) -> Double {
        flingDistance(velocity, stopVelocity: 1)
    }

    static func flingDistance(_ velocity: Float, stopVelocity: Float) -> Double {
        guard velocity.isFinite, stopVelocity.isFinite, stopVelocity >= 0,
              abs(velocity) > stopVelocity else { return 0 }
        return Double(velocity - (velocity > 0 ? stopVelocity : -stopVelocity)) / Double(Slice2ScrollConstants.scrollDecay)
    }
}
