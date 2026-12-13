import RuneMotion

/// Track values may overshoot for springs. Colors clamp the interpolation
/// fraction and interpolate premultiplied OKLab to avoid dark transparent edges.
public protocol VectorLerp: Sendable {
    func lerp(_ other: Self, _ t: Float) -> Self
}

extension Float: VectorLerp {
    public func lerp(_ other: Float, _ t: Float) -> Float {
        if !t.isFinite || t == 0 { return self }
        if t == 1 { return other }
        return self + (other - self) * t
    }
}

extension Vec2: VectorLerp {
    public func lerp(_ other: Self, _ t: Float) -> Self {
        Self(x.lerp(other.x, t), y.lerp(other.y, t))
    }
}

extension SIMD4: VectorLerp where Scalar == Float {
    public func lerp(_ other: Self, _ t: Float) -> Self {
        Self(x.lerp(other.x, t), y.lerp(other.y, t), z.lerp(other.z, t), w.lerp(other.w, t))
    }
}

extension Color: VectorLerp {
    public func lerp(_ other: Self, _ t: Float) -> Self {
        if !t.isFinite || t <= 0 || self == other { return self }
        if t >= 1 { return other }
        let a0 = min(1, max(a, 0)), a1 = min(1, max(other.a, 0))
        let alpha = min(1, max(0, a0.lerp(a1, t)))
        guard alpha > 1e-6 else { return .transparent }
        let from = toOKLab(), to = other.toOKLab()
        var lab = [Float](repeating: 0, count: 4)
        for i in 0..<3 {
            lab[i] = (from[i] * a0).lerp(to[i] * a1, t) / alpha
        }
        lab[3] = alpha
        func inGamut(_ c: Color) -> Bool {
            (0...1).contains(c.r) && (0...1).contains(c.g) && (0...1).contains(c.b)
        }
        return inGamut(self) && inGamut(other) ? .fromOKLab(lab) : .fromOKLabUnclamped(lab)
    }
}

extension VectorTransform2D: VectorLerp {
    public func lerp(_ other: Self, _ t: Float) -> Self {
        Self(translate: translate.lerp(other.translate, t), scale: scale.lerp(other.scale, t),
             rotate: rotate.lerp(other.rotate, t), skew: skew.lerp(other.skew, t), pivot: pivot.lerp(other.pivot, t))
    }
}

extension ShapeGradient: VectorLerp {
    public func lerp(_ other: Self, _ t: Float) -> Self {
        if !t.isFinite || t <= 0 || self == other { return self }
        if t >= 1 { return other }
        if isEmpty { return other.withAlpha(t) }
        if other.isEmpty { return withAlpha(1 - t) }
        let geometry: ShapeGradientKind
        switch (kind, other.kind) {
        case let (.linear(a, b), .linear(c, d)):
            geometry = .linear(start: a.lerp(c, t), end: b.lerp(d, t))
        case let (.linearAngle(a), .linearAngle(b)):
            geometry = .linearAngle(angle: a.lerp(b, t))
        case let (.radial(a, r, x), .radial(b, s, y)):
            let radius = r.lerp(s, t)
            geometry = .radial(center: a.lerp(b, t), radius: Vec2(max(radius.x, 1e-4), max(radius.y, 1e-4)),
                               rotation: x.lerp(y, t))
        default:
            geometry = t < 0.5 ? kind : other.kind
        }
        var blended: [(Float, Color)] = []
        if stops.count == other.stops.count {
            for (a, b) in zip(stops, other.stops) {
                blended.append((a.offset.lerp(b.offset, t), a.color.lerp(b.color, t)))
            }
        } else {
            let offsets = (stops.map(\.offset) + other.stops.map(\.offset)).sorted()
            for p in offsets {
                if let previous = blended.last?.0, abs(p - previous) <= 1e-4 { continue }
                blended.append((p, sample(p).lerp(other.sample(p), t)))
                if blended.count >= Self.maxStops { break }
            }
        }
        return .fromKindAndStops(geometry, blended)
    }
}

extension Path: VectorLerp {
    public func lerp(_ other: Self, _ t: Float) -> Self { morphPaths(self, other, t) }
}
