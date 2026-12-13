/// Fills and strokes own separate opacity tracks. Geometry, including stroke
/// trim, remains in the shape's local coordinates until it reaches the sink.
func vectorAlpha(_ value: Float) -> Float { value.isFinite ? min(1, max(0, value)) : 0 }

public enum ResolvedPaint: Sendable, Equatable {
    case solid(Color)
    case gradient(ShapeGradient)

    public func withOpacity(_ opacity: Float) -> Self {
        let alpha = vectorAlpha(opacity)
        switch self {
        case .solid(var color):
            color.a = vectorAlpha(color.a) * alpha
            return .solid(color)
        case .gradient(let gradient):
            return .gradient(gradient.withAlpha(alpha))
        }
    }
    public var isInvisible: Bool {
        switch self {
        case .solid(let color): !color.a.isFinite || color.a <= 1e-4
        case .gradient(let gradient): gradient.stops.allSatisfy { !$0.color.a.isFinite || $0.color.a <= 1e-4 }
        }
    }
}

public enum VectorPaint: Sendable, Equatable {
    case solid(Track<Color>)
    case gradient(Track<ShapeGradient>)

    public static func solid(_ color: Color) -> Self { .solid(Track(color)) }
    public static func gradient(_ gradient: ShapeGradient) -> Self { .gradient(Track(gradient)) }

    func sample(_ t: Double) -> ResolvedPaint {
        switch self {
        case .solid(let track): .solid(track.sample(t))
        case .gradient(let track): .gradient(track.sample(t))
        }
    }
    var duration: Float {
        switch self {
        case .solid(let track): track.duration
        case .gradient(let track): track.duration
        }
    }
    var isConstant: Bool {
        switch self {
        case .solid(let track): track.isConstant
        case .gradient(let track): track.isConstant
        }
    }
    func activityAt(_ t: Double, forward: Bool) -> TrackActivity {
        switch self {
        case .solid(let track): track.activityAt(t, forward: forward)
        case .gradient(let track): track.activityAt(t, forward: forward)
        }
    }
}

public struct VectorFill: Sendable, Equatable {
    public var paint: VectorPaint
    public var rule: FillRule = .nonZero
    public var antiAlias = true
    public var opacity = Track<Float>(1)

    public init(_ paint: VectorPaint) { self.paint = paint }
    public static func solid(_ color: Color) -> Self { Self(.solid(color)) }
    public static func solid(_ color: Track<Color>) -> Self { Self(.solid(color)) }
    public static func gradient(_ gradient: ShapeGradient) -> Self { Self(.gradient(gradient)) }
    public static func gradient(_ gradient: Track<ShapeGradient>) -> Self { Self(.gradient(gradient)) }
    public consuming func rule(_ value: FillRule) -> Self { rule = value; return self }
    public consuming func evenOdd() -> Self { rule(.evenOdd) }
    public consuming func crisp() -> Self { antiAlias(false) }
    public consuming func antiAlias(_ enabled: Bool) -> Self { antiAlias = enabled; return self }
    public consuming func opacity(_ value: Track<Float>) -> Self { opacity = value; return self }
    public consuming func opacity(_ value: Float) -> Self { opacity(Track(value)) }

    var duration: Float { max(paint.duration, opacity.duration) }
    var isConstant: Bool { paint.isConstant && opacity.isConstant }
    func activityAt(_ t: Double, forward: Bool) -> TrackActivity {
        paint.activityAt(t, forward: forward).merge(opacity.activityAt(t, forward: forward), forward: forward)
    }
}

public struct VectorStroke: Sendable, Equatable {
    public var color: Track<Color>
    public var width: Track<Float>
    public var cap: LineCap = .round
    public var join: LineJoin = .round
    public var miterLimit = StrokeStyle.defaultMiterLimit
    public var dashArray: [Float] = []
    public var dashOffset = Track<Float>(0)
    public var trimStart = Track<Float>(0)
    public var trimEnd = Track<Float>(1)
    public var trimOffset = Track<Float>(0)
    public var opacity = Track<Float>(1)
    public var scaleWidth = true

    public init(_ color: Track<Color>, _ width: Track<Float>) { self.color = color; self.width = width }
    public init(_ color: Track<Color>, _ width: Float) { self.init(color, Track(width)) }
    public init(_ color: Color, _ width: Track<Float>) { self.init(Track(color), width) }
    public init(_ color: Color, _ width: Float) { self.init(Track(color), Track(width)) }
    public consuming func cap(_ value: LineCap) -> Self { cap = value; return self }
    public consuming func butt() -> Self { cap(.butt) }
    public consuming func round() -> Self { cap(.round) }
    public consuming func join(_ value: LineJoin) -> Self { join = value; return self }
    public consuming func miterLimit(_ value: Float) -> Self {
        miterLimit = value.isFinite ? min(StrokeStyle.maxMiterLimit, max(1, value)) : StrokeStyle.defaultMiterLimit
        return self
    }
    public consuming func dashArray(_ values: [Float]) -> Self { dashArray = values; return self }
    public consuming func dashOffset(_ value: Track<Float>) -> Self { dashOffset = value; return self }
    public consuming func dashOffset(_ value: Float) -> Self { dashOffset(Track(value)) }
    public consuming func trim(_ start: Track<Float>, _ end: Track<Float>) -> Self { trimStart(start).trimEnd(end) }
    public consuming func trim(_ start: Float, _ end: Float) -> Self { trim(Track(start), Track(end)) }
    public consuming func trim(_ start: Float, _ end: Track<Float>) -> Self { trim(Track(start), end) }
    public consuming func trim(_ start: Track<Float>, _ end: Float) -> Self { trim(start, Track(end)) }
    public consuming func trimStart(_ value: Track<Float>) -> Self { trimStart = value; return self }
    public consuming func trimStart(_ value: Float) -> Self { trimStart(Track(value)) }
    public consuming func trimEnd(_ value: Track<Float>) -> Self { trimEnd = value; return self }
    public consuming func trimEnd(_ value: Float) -> Self { trimEnd(Track(value)) }
    public consuming func trimOffset(_ value: Track<Float>) -> Self { trimOffset = value; return self }
    public consuming func trimOffset(_ value: Float) -> Self { trimOffset(Track(value)) }
    public consuming func opacity(_ value: Track<Float>) -> Self { opacity = value; return self }
    public consuming func opacity(_ value: Float) -> Self { opacity(Track(value)) }
    public consuming func scaleWidth(_ enabled: Bool) -> Self { scaleWidth = enabled; return self }
    public consuming func nonScaling(_ enabled: Bool = true) -> Self { scaleWidth(!enabled) }

    var isStyled: Bool { cap == .square || join != .round || !dashArray.isEmpty }
    func resolvedStyle(_ t: Double) -> StrokeStyle {
        StrokeStyle(cap: cap, join: join, miterLimit: miterLimit, dashArray: dashArray,
                    dashOffset: dashArray.isEmpty ? 0 : dashOffset.sample(t))
    }
    var duration: Float {
        max(color.duration, width.duration, dashOffset.duration, trimStart.duration,
            trimEnd.duration, trimOffset.duration, opacity.duration)
    }
    var isConstant: Bool {
        color.isConstant && width.isConstant && dashOffset.isConstant && trimStart.isConstant &&
            trimEnd.isConstant && trimOffset.isConstant && opacity.isConstant
    }
    func activityAt(_ t: Double, forward: Bool) -> TrackActivity {
        color.activityAt(t, forward: forward)
            .merge(width.activityAt(t, forward: forward), forward: forward)
            .merge(dashOffset.activityAt(t, forward: forward), forward: forward)
            .merge(trimStart.activityAt(t, forward: forward), forward: forward)
            .merge(trimEnd.activityAt(t, forward: forward), forward: forward)
            .merge(trimOffset.activityAt(t, forward: forward), forward: forward)
            .merge(opacity.activityAt(t, forward: forward), forward: forward)
    }
}
