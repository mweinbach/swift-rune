import RuneMotion

/// Half-open logical geometry shared by presentation, hit testing and damage.
public struct PresentRect: Sendable, Hashable {
    public var x: Float
    public var y: Float
    public var w: Float
    public var h: Float

    public static let zero = PresentRect(0, 0, 0, 0)

    public init(_ x: Float, _ y: Float, _ w: Float, _ h: Float) {
        self.x = x.isFinite ? x : 0
        self.y = y.isFinite ? y : 0
        self.w = w.isFinite ? max(0, w) : 0
        self.h = h.isFinite ? max(0, h) : 0
    }

    public init(x: Float, y: Float, w: Float, h: Float) { self.init(x, y, w, h) }

    public init(_ rect: MotionRect) {
        self.init(rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top)
    }

    public static func fromEdges(_ left: Float, _ top: Float, _ right: Float, _ bottom: Float) -> Self {
        let x = left.isFinite ? left : 0
        let y = top.isFinite ? top : 0
        return Self(x, y, right - x, bottom - y)
    }

    public var right: Float { x + w }
    public var bottom: Float { y + h }
    public var edges: SIMD4<Float> { SIMD4(x, y, right, bottom) }
    public var origin: Vec2 { Vec2(x, y) }
    public var size: Vec2 { Vec2(w, h) }
    public var motionRect: MotionRect { .fromXYWH(x, y, w, h) }
    public var isEmpty: Bool { !x.isFinite || !y.isFinite || !w.isFinite || !h.isFinite || w <= 0 || h <= 0 }
    public var area: Float { isEmpty ? 0 : w * h }

    public func contains(_ point: Vec2) -> Bool {
        !isEmpty && point.x.isFinite && point.y.isFinite && point.x >= x && point.x < right
            && point.y >= y && point.y < bottom
    }

    public func translated(_ delta: Vec2) -> Self {
        let d = presentVector(delta)
        var result = self
        result.x += d.x
        result.y += d.y
        return result
    }

    public func intersect(_ other: Self) -> Self? {
        guard !isEmpty && !other.isEmpty else { return nil }
        let x0 = max(x, other.x), y0 = max(y, other.y)
        let x1 = min(right, other.right), y1 = min(bottom, other.bottom)
        guard x1 > x0, y1 > y0 else { return nil }
        return .fromEdges(x0, y0, x1, y1)
    }

    public func union(_ other: Self) -> Self {
        if isEmpty { return other }
        if other.isEmpty { return self }
        return .fromEdges(min(x, other.x), min(y, other.y), max(right, other.right), max(bottom, other.bottom))
    }

    public func snapTwoEdge(scale: Float) -> Self {
        let s = presentScale(scale)
        return .fromEdges(Snap.grid(x, scale: s), Snap.grid(y, scale: s),
                          Snap.grid(right, scale: s), Snap.grid(bottom, scale: s))
    }
}

public struct ClampedEdges: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let none: Self = []
    public static let left = Self(rawValue: 1)
    public static let right = Self(rawValue: 2)
    public static let top = Self(rawValue: 4)
    public static let bottom = Self(rawValue: 8)
    public var isAny: Bool { !isEmpty }
}

/// The scrollable extent for which committed geometry and paint are available.
public struct PopulatedRange: Sendable, Hashable {
    public var minX: Float
    public var maxX: Float
    public var minY: Float
    public var maxY: Float

    public init(minX: Float, maxX: Float, minY: Float, maxY: Float) {
        self.minX = minX.isFinite ? minX : 0
        self.maxX = maxX.isFinite ? max(self.minX, maxX) : self.minX
        self.minY = minY.isFinite ? minY : 0
        self.maxY = maxY.isFinite ? max(self.minY, maxY) : self.minY
    }

    public static func vertical(_ minY: Float, _ maxY: Float) -> Self {
        Self(minX: 0, maxX: 0, minY: minY, maxY: maxY)
    }

    public static func horizontal(_ minX: Float, _ maxX: Float) -> Self {
        Self(minX: minX, maxX: maxX, minY: 0, maxY: 0)
    }

    public func offsetBounds(viewport: Vec2) -> (min: Vec2, max: Vec2) {
        let bounds = Self(minX: minX, maxX: maxX, minY: minY, maxY: maxY)
        let size = presentVector(viewport)
        return (Vec2(bounds.minX, bounds.minY),
                Vec2(max(bounds.minX, bounds.maxX - max(0, size.x)),
                     max(bounds.minY, bounds.maxY - max(0, size.y))))
    }

    public func clampOffset(_ offset: Vec2, viewport: Vec2) -> (offset: Vec2, edges: ClampedEdges) {
        let (lo, hi) = offsetBounds(viewport: viewport)
        var result = presentVector(offset)
        var edges: ClampedEdges = []
        if result.x < lo.x { result.x = lo.x; edges.insert(.left) }
        if result.x > hi.x { result.x = hi.x; edges.insert(.right) }
        if result.y < lo.y { result.y = lo.y; edges.insert(.top) }
        if result.y > hi.y { result.y = hi.y; edges.insert(.bottom) }
        return (result, edges)
    }

    public func containsOffset(_ offset: Vec2, viewport: Vec2) -> Bool {
        let (lo, hi) = offsetBounds(viewport: viewport)
        return offset.x.isFinite && offset.y.isFinite && offset.x >= lo.x && offset.x <= hi.x
            && offset.y >= lo.y && offset.y <= hi.y
    }

    /// Only request refill on axes whose leading edge will leave the committed range.
    public func prefetchHint(layer: RetainedLayerId, offset: Vec2, velocity: Vec2,
                             viewport: Vec2, refillHorizonS: Float) -> PrefetchHint? {
        guard refillHorizonS.isFinite, refillHorizonS > 0 else { return nil }
        let v = presentVector(velocity), size = presentVector(viewport)
        guard abs(v.x) >= 1 || abs(v.y) >= 1 else { return nil }
        let x = offset.x + v.x * refillHorizonS, y = offset.y + v.y * refillHorizonS
        let x1 = x + max(0, size.x), y1 = y + max(0, size.y)
        let needsX = v.x < 0 && x < minX || v.x > 0 && x1 > maxX
        let needsY = v.y < 0 && y < minY || v.y > 0 && y1 > maxY
        guard needsX || needsY else { return nil }
        return PrefetchHint(layer: layer, desiredMinX: needsX ? min(minX, x) : minX,
                            desiredMaxX: needsX ? max(maxX, x1) : maxX,
                            desiredMinY: needsY ? min(minY, y) : minY,
                            desiredMaxY: needsY ? max(maxY, y1) : maxY, velocity: v)
    }
}

public struct PrefetchHint: Sendable, Equatable {
    public var layer: RetainedLayerId
    public var desiredMinX: Float
    public var desiredMaxX: Float
    public var desiredMinY: Float
    public var desiredMaxY: Float
    public var velocity: Vec2

    public init(layer: RetainedLayerId, desiredMinX: Float, desiredMaxX: Float,
                desiredMinY: Float, desiredMaxY: Float, velocity: Vec2) {
        self.layer = layer
        self.desiredMinX = desiredMinX
        self.desiredMaxX = desiredMaxX
        self.desiredMinY = desiredMinY
        self.desiredMaxY = desiredMaxY
        self.velocity = velocity
    }
}
