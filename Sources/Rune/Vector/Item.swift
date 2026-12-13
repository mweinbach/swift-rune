import RuneMotion

public enum VectorGeometry: Sendable, Equatable {
    case path(Path)
    case area(Area)
    case morph(MorphPath)
    case rect(origin: Track<Vec2>, size: Track<Vec2>, radii: Track<SIMD4<Float>>)
    case ellipse(center: Track<Vec2>, radius: Track<Vec2>)

    var duration: Float {
        switch self {
        case .path, .area: 0
        case .morph(let path): path.duration
        case let .rect(origin, size, radii): max(origin.duration, size.duration, radii.duration)
        case let .ellipse(center, radius): max(center.duration, radius.duration)
        }
    }

    var isConstant: Bool {
        switch self {
        case .path, .area: true
        case .morph(let path): path.isConstant
        case let .rect(origin, size, radii): origin.isConstant && size.isConstant && radii.isConstant
        case let .ellipse(center, radius): center.isConstant && radius.isConstant
        }
    }

    func activityAt(_ t: Double, forward: Bool) -> TrackActivity {
        switch self {
        case .path, .area: .static
        case .morph(let path): path.activityAt(t, forward: forward)
        case let .rect(origin, size, radii):
            origin.activityAt(t, forward: forward)
                .merge(size.activityAt(t, forward: forward), forward: forward)
                .merge(radii.activityAt(t, forward: forward), forward: forward)
        case let .ellipse(center, radius):
            center.activityAt(t, forward: forward).merge(radius.activityAt(t, forward: forward), forward: forward)
        }
    }

    /// Share one sampled contour between the fill and stroke, keeping rectangles
    /// and pre-triangulated areas intact for renderers that can draw them directly.
    fileprivate enum Sample {
        case path(Path)
        case area(Area)
        case rect(SIMD4<Float>, SIMD4<Float>)

        var outline: Path {
            switch self {
            case .path(let p): p
            case .area(let area): Path(subpaths: area.contours.map { .init(points: $0, closed: true) })
            case let .rect(bounds, radii): roundedRectPath(bounds, radii)
            }
        }
    }

    fileprivate func sample(_ t: Double) -> Sample {
        switch self {
        case .path(let path): return .path(path)
        case .area(let area): return .area(area)
        case .morph(let morph): return .path(morph.sample(t))
        case let .rect(origin, size, radii):
            let o = origin.sample(t), s = size.sample(t)
            return .rect([o.x, o.y, s.x, s.y], radii.sample(t))
        case let .ellipse(center, radius): return .path(ellipsePath(center.sample(t), radius.sample(t)))
        }
    }
}

public struct VectorShape: Sendable, Equatable {
    public var name: String?
    public var geometry: VectorGeometry
    public var fill: VectorFill?
    public var stroke: VectorStroke?
    public var transform = Track(VectorTransform2D.identity)
    public var opacity = Track<Float>(1)
    public var visible = true
    public var strokeFirst = false

    public init(_ geometry: VectorGeometry) { self.geometry = geometry }

    public static func path(_ path: Path) -> Self { Self(.path(path)) }
    public static func svg(_ d: String) -> Self { path(.fromSvg(d)) }
    public static func area(_ area: Area) -> Self { Self(.area(area)) }
    public static func morph(_ morph: MorphPath) -> Self { Self(.morph(morph)) }
    public static func rect(_ rect: SIMD4<Float>) -> Self { roundedRectCorners(rect, .zero) }
    public static func roundedRect(_ rect: SIMD4<Float>, _ radius: Float) -> Self {
        roundedRectCorners(rect, .init(repeating: radius))
    }
    public static func roundedRectCorners(_ rect: SIMD4<Float>, _ radii: SIMD4<Float>) -> Self {
        animatedRect(Track(Vec2(rect.x, rect.y)), Track(Vec2(rect.z, rect.w)), Track(radii))
    }
    public static func animatedRect(_ origin: Track<Vec2>, _ size: Track<Vec2>,
                                    _ radii: Track<SIMD4<Float>> = .constant(.zero)) -> Self {
        Self(.rect(origin: origin, size: size, radii: radii))
    }
    public static func circle(_ center: Vec2, _ radius: Float) -> Self { circle(Track(center), radius) }
    public static func circle(_ center: Track<Vec2>, _ radius: Float) -> Self {
        ellipse(center, Track(Vec2(radius, radius)))
    }
    public static func ellipse(_ center: Vec2, _ radius: Vec2) -> Self { ellipse(Track(center), Track(radius)) }
    public static func ellipse(_ center: Vec2, _ radius: Track<Vec2>) -> Self { ellipse(Track(center), radius) }
    public static func ellipse(_ center: Track<Vec2>, _ radius: Vec2) -> Self { ellipse(center, Track(radius)) }
    public static func ellipse(_ center: Track<Vec2>, _ radius: Track<Vec2>) -> Self {
        Self(.ellipse(center: center, radius: radius))
    }

    public consuming func name(_ value: String) -> Self { name = value; return self }
    public consuming func fill(_ value: VectorFill) -> Self { fill = value; return self }
    public consuming func fillColor(_ value: Color) -> Self { fill(.solid(value)) }
    public consuming func fillColor(_ value: Track<Color>) -> Self { fill(.solid(value)) }
    public consuming func fillGradient(_ value: ShapeGradient) -> Self { fill(.gradient(value)) }
    public consuming func fillGradient(_ value: Track<ShapeGradient>) -> Self { fill(.gradient(value)) }
    public consuming func stroke(_ value: VectorStroke) -> Self { stroke = value; return self }
    public consuming func strokeColor(_ color: Color, _ width: Float) -> Self { stroke(.init(color, width)) }
    public consuming func strokeColor(_ color: Color, _ width: Track<Float>) -> Self { stroke(.init(color, width)) }
    public consuming func strokeColor(_ color: Track<Color>, _ width: Float) -> Self { stroke(.init(color, width)) }
    public consuming func strokeColor(_ color: Track<Color>, _ width: Track<Float>) -> Self { stroke(.init(color, width)) }
    public consuming func transform(_ value: VectorTransform2D) -> Self { transform(Track(value)) }
    public consuming func transform(_ value: Track<VectorTransform2D>) -> Self { transform = value; return self }
    public consuming func opacity(_ value: Float) -> Self { opacity(Track(value)) }
    public consuming func opacity(_ value: Track<Float>) -> Self { opacity = value; return self }
    public consuming func visible(_ value: Bool) -> Self { visible = value; return self }
    public consuming func strokeFirst(_ value: Bool = true) -> Self { strokeFirst = value; return self }

    var duration: Float {
        visible ? max(geometry.duration, transform.duration, opacity.duration,
                      fill?.duration ?? 0, stroke?.duration ?? 0) : 0
    }

    var isConstant: Bool {
        !visible || (geometry.isConstant && transform.isConstant && opacity.isConstant &&
            fill?.isConstant != false && stroke?.isConstant != false)
    }

    func activityAt(_ t: Double, forward: Bool) -> TrackActivity {
        guard visible, fill != nil || stroke != nil else { return .static }
        return geometry.activityAt(t, forward: forward)
            .merge(transform.activityAt(t, forward: forward), forward: forward)
            .merge(opacity.activityAt(t, forward: forward), forward: forward)
            .merge(fill?.activityAt(t, forward: forward) ?? .static, forward: forward)
            .merge(stroke?.activityAt(t, forward: forward) ?? .static, forward: forward)
    }

    func evaluate<S: VectorSink>(_ t: Double, _ parent: Affine2, _ parentOpacity: Float, _ sink: inout S) {
        guard visible, fill != nil || stroke != nil else { return }
        let alpha = parentOpacity * vectorAlpha(opacity.sample(t))
        guard alpha > 1e-4 else { return }
        let world = parent.concat(transform.sample(t).toAffine())
        guard world.isFinite else { return }
        let sample = geometry.sample(t)
        func emitFill(_ output: inout S) {
            guard let fill else { return }
            let opacity = alpha * vectorAlpha(fill.opacity.sample(t))
            guard opacity > 1e-4 else { return }
            let paint = fill.paint.sample(t)
            switch sample {
            case .path(let path): output.fillPath(path, fill.rule, fill.antiAlias, paint, world, opacity)
            case .area(let area): output.fillArea(area, fill.antiAlias, paint, world, opacity)
            case let .rect(r, radii): output.fillRect(r, radii, fill.antiAlias, paint, world, opacity)
            }
        }
        func emitStroke(_ output: inout S) {
            guard let stroke else { return }
            let opacity = alpha * vectorAlpha(stroke.opacity.sample(t)), width = stroke.width.sample(t)
            guard opacity > 1e-4, width.isFinite, width > 0 else { return }
            let color = stroke.color.sample(t)
            let path = trimPath(sample.outline, stroke.trimStart.sample(t), stroke.trimEnd.sample(t), stroke.trimOffset.sample(t))
            guard !path.subpaths.isEmpty else { return }
            if stroke.isStyled {
                output.strokePathStyled(path, width, stroke.resolvedStyle(t), color, stroke.scaleWidth, world, opacity)
            } else {
                output.strokePath(path, width, stroke.cap, color, stroke.scaleWidth, world, opacity)
            }
        }
        if strokeFirst { emitStroke(&sink) }
        emitFill(&sink)
        if !strokeFirst { emitStroke(&sink) }
    }
}
