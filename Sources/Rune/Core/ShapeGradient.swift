import Foundation
#if os(Android)
import Android
#endif

// Linear and radial colour gradients and 2D rotation helpers for `Shape`
// (upstream `crates/rune-core/src/shape/gradient.rs`, `8fd139591`).
//
// Upstream re-exports `rune_core::shape::Gradient` at the crate root as `ShapeGradient`
// (`44329e8d1`) so it does not clash with the text `rune_core::gradient::Gradient`. Swift names the
// type `ShapeGradient` outright: `Gradient` / `GradientStop` already name `El`'s box gradients and
// `TextGradient` names `El.textGradient`.

/// Geometry of a `ShapeGradient`, in shape coordinates (`rune_core::shape::GradientKind`).
public enum ShapeGradientKind: Sendable, Hashable {
    /// Linear ramp from `start` (`t = 0`) to `end` (`t = 1`).
    case linear(start: Vec2, end: Vec2)
    /// CSS-angled linear ramp (`0` bottom-to-top, `.pi / 2` left-to-right, `.pi` top-to-bottom)
    /// spanning the filled geometry's bounding box.
    case linearAngle(angle: Float)
    /// Elliptical or circular radial ramp from `center` (`t = 0`) to `radius` (`t = 1`), rotated
    /// clockwise by `rotation` radians about `center`.
    case radial(center: Vec2, radius: Vec2, rotation: Float)
}

/// A linear or radial colour gradient for filling vector `Shape` geometry
/// (`rune_core::shape::Gradient`, re-exported upstream as `rune::ShapeGradient`).
///
/// Coordinates are in the shape's own coordinate space (the same space as polygon and path
/// points, stretched with `Shape.viewBox` when set). Stops are sorted `(position, color)` pairs
/// along `0...1` and interpolate in premultiplied colour, matching `El.gradient`,
/// `El.linearGradient` and `El.radialGradient`.
///
/// ```swift
/// let grad = ShapeGradient.linear(Vec2(0, 0), Vec2(100, 0), [(0, .white), (1, .black)])
/// let band = Shape().fillSvgGradient("M0 0 H100 V24 H0 Z", gradient: grad)
/// ```
public struct ShapeGradient: Sendable, Hashable {
    /// Maximum colour stops stored on a gradient (`gradient::MAX_STOPS`).
    public static let maxStops = 64

    /// The gradient's geometry (`Gradient::kind`).
    public let kind: ShapeGradientKind
    /// Normalized, sorted stops in `0...1` (`Gradient::stops`).
    public let stops: [GradientStop]

    private init(kind: ShapeGradientKind, stops: [GradientStop]) {
        self.kind = kind
        self.stops = stops
    }

    /// Drops non-finite positions, clamps to `0...1`, sorts (stably), truncates to `maxStops`, and
    /// expands a single stop to `[0, 1]` (`normalize_stops`).
    static func normalize(_ raw: [(Float, Color)]) -> [GradientStop] {
        var stops = raw.filter { $0.0.isFinite }.map { (min(max($0.0, 0), 1), $0.1) }
        if stops.isEmpty { return [] }
        // `sort_by(total_cmp)` is stable; Swift's `sort` is not guaranteed stable, so sort indices.
        stops = stops.enumerated()
            .sorted { a, b in a.element.0 != b.element.0 ? a.element.0 < b.element.0 : a.offset < b.offset }
            .map(\.element)
        if stops.count > maxStops { stops = Array(stops.prefix(maxStops)) }
        if stops.count == 1 {
            let c = stops[0].1
            stops = [(0, c), (1, c)]
        }
        return stops.map { GradientStop(color: $0.1, offset: $0.0) }
    }

    @inline(__always)
    private static func pairs(_ stops: [GradientStop]) -> [(Float, Color)] {
        stops.map { ($0.offset, $0.color) }
    }

    // MARK: Constructors

    /// A linear gradient from `start` (`0`) to `end` (`1`) in shape coordinates (`Gradient::linear`).
    public static func linear(_ start: Vec2, _ end: Vec2, _ stops: [(Float, Color)]) -> ShapeGradient {
        let valid = start.x.isFinite && start.y.isFinite && end.x.isFinite && end.y.isFinite
        return ShapeGradient(kind: .linear(start: start, end: end), stops: valid ? normalize(stops) : [])
    }

    public static func linear(_ start: Vec2, _ end: Vec2, _ stops: [GradientStop]) -> ShapeGradient {
        linear(start, end, pairs(stops))
    }

    public static func linear(_ start: [Float], _ end: [Float], _ stops: [(Float, Color)]) -> ShapeGradient {
        linear(vec(start), vec(end), stops)
    }

    /// A linear gradient at CSS `angle` radians (`0` bottom-to-top, `.pi / 2` left-to-right,
    /// `.pi` top-to-bottom), spanning the filled geometry's bounding box (`Gradient::linear_angle`).
    public static func linearAngle(_ angle: Float, _ stops: [(Float, Color)]) -> ShapeGradient {
        ShapeGradient(kind: .linearAngle(angle: angle), stops: angle.isFinite ? normalize(stops) : [])
    }

    public static func linearAngle(_ angle: Float, _ stops: [GradientStop]) -> ShapeGradient {
        linearAngle(angle, pairs(stops))
    }

    /// A vertical linear gradient from `top` to `bottom` across the filled geometry's height
    /// (CSS `linear-gradient(180deg, top, bottom)`, matching `El.gradient`; `Gradient::vertical`).
    public static func vertical(_ top: Color, _ bottom: Color) -> ShapeGradient {
        // Round π to nearest, matching the f32 constant used to derive
        // projection cuts and rounded corners in the shared geometry.
        linearAngle(Float(Double.pi), [(0, top), (1, bottom)])
    }

    /// A radial gradient from `center` (`0`) to `radii` `[rx, ry]` (`1`) in shape coordinates
    /// (`Gradient::radial`).
    public static func radial(_ center: Vec2, radii: Vec2, _ stops: [(Float, Color)]) -> ShapeGradient {
        let (rx, ry) = (radii.x, radii.y)
        let valid = center.x.isFinite && center.y.isFinite && rx.isFinite && ry.isFinite && rx > 0 && ry > 0
        return ShapeGradient(kind: .radial(center: center, radius: Vec2(rx, ry), rotation: 0), stops: valid ? normalize(stops) : [])
    }

    /// A circular radial gradient of `radius` about `center` (`Gradient::radial` with an `f32`).
    public static func radial(_ center: Vec2, radius: Float, _ stops: [(Float, Color)]) -> ShapeGradient {
        radial(center, radii: Vec2(radius, radius), stops)
    }

    public static func radial(_ center: Vec2, radius: Float, _ stops: [GradientStop]) -> ShapeGradient {
        radial(center, radii: Vec2(radius, radius), pairs(stops))
    }

    public static func radial(_ center: [Float], radius: Float, _ stops: [(Float, Color)]) -> ShapeGradient {
        radial(vec(center), radii: Vec2(radius, radius), stops)
    }

    public static func radial(_ center: [Float], radii: [Float], _ stops: [(Float, Color)]) -> ShapeGradient {
        radial(vec(center), radii: vec(radii), stops)
    }

    /// A radial gradient sized by `radius` (`RadialRadius`, shared with `El.radialGradient`):
    /// `.pixels(r)` is a circle and `.xy(rx, ry)` an ellipse, in shape coordinates. The box-relative
    /// keywords (`.farthestCorner`, `.closestSide`, `.farthestSide`) have no box here and paint nothing.
    public static func radial(_ center: Vec2, radius: RadialRadius, _ stops: [(Float, Color)]) -> ShapeGradient {
        radial(center, radii: radius.shapeRadii ?? Vec2(0, 0), stops)
    }

    @inline(__always)
    private static func vec(_ v: [Float]) -> Vec2 {
        Vec2(v.count > 0 ? v[0] : .nan, v.count > 1 ? v[1] : .nan)
    }

    // MARK: Queries

    /// Whether this gradient has no valid stops (or invalid geometry) and paints nothing (`Gradient::is_empty`).
    public var isEmpty: Bool { stops.isEmpty }

    /// Samples the gradient at normalized position `t` (clamped to `0...1`), interpolating in
    /// premultiplied linear colour to match Rune's GPU and CPU gradient shaders (`Gradient::sample`).
    public func sample(_ t: Float) -> Color {
        guard let first = stops.first, let last = stops.last else { return .transparent }
        let t = t.isFinite ? min(max(t, 0), 1) : 0
        if t <= first.offset { return first.color }
        if t >= last.offset { return last.color }
        for i in 0..<(stops.count - 1) {
            let (t0, c0) = (stops[i].offset, stops[i].color)
            let (t1, c1) = (stops[i + 1].offset, stops[i + 1].color)
            if t <= t1 {
                let u: Float = t1 <= t0 + 1e-6 ? 1 : min(max((t - t0) / (t1 - t0), 0), 1)
                return c0.mixPremul(with: c1, t: u)
            }
        }
        return last.color
    }

    /// A copy whose stop alphas are multiplied by `alpha` (clamped to `0...1`; `Gradient::with_alpha`).
    public func withAlpha(_ alpha: Float) -> ShapeGradient {
        let a: Float = alpha.isFinite ? min(max(alpha, 0), 1) : 1
        return ShapeGradient(kind: kind, stops: stops.map {
            var c = $0.color
            c.a *= a
            return GradientStop(color: c, offset: $0.offset)
        })
    }

    /// A copy rotated clockwise by `radians` about `pivot` in shape coordinates (`Gradient::rotated`).
    public func rotated(_ radians: Float, pivot: Vec2) -> ShapeGradient {
        guard Self.rotationApplies(radians, pivot) else { return self }
        let (sin, cos) = (sinf(radians), cosf(radians))
        let newKind: ShapeGradientKind
        switch kind {
        case let .linear(start, end):
            newKind = .linear(start: Self.rotatePoint(start, pivot: pivot, sin: sin, cos: cos),
                              end: Self.rotatePoint(end, pivot: pivot, sin: sin, cos: cos))
        case let .linearAngle(angle):
            newKind = .linearAngle(angle: angle + radians)
        case let .radial(center, radius, rotation):
            newKind = .radial(center: Self.rotatePoint(center, pivot: pivot, sin: sin, cos: cos),
                              radius: radius, rotation: rotation + radians)
        }
        return ShapeGradient(kind: newKind, stops: stops)
    }

    // MARK: Rotation helpers

    /// Whether a rotation by `radians` about `pivot` changes anything (finite, non-zero, finite pivot).
    @inline(__always)
    static func rotationApplies(_ radians: Float, _ pivot: Vec2) -> Bool {
        radians.isFinite && abs(radians) > 1e-6 && pivot.x.isFinite && pivot.y.isFinite
    }

    /// Rotates `p` clockwise by `(sin, cos)` about `pivot`, matching Rune's y-down screen space
    /// (`gradient::rotate_point`).
    @inline(__always)
    static func rotatePoint(_ p: Vec2, pivot: Vec2, sin: Float, cos: Float) -> Vec2 {
        let dx = p.x - pivot.x
        let dy = p.y - pivot.y
        return Vec2(pivot.x + cos * dx - sin * dy, pivot.y + sin * dx + cos * dy)
    }
}

extension RadialRadius {
    /// A circle of radius `r` (`RadialRadius::from(f32)`).
    public static func circle(_ r: Float) -> RadialRadius { .pixels(r) }

    /// `[rx, ry]` as a radial radius (`RadialRadius::from([f32; 2])`).
    public init(_ radii: [Float]) {
        self = .xy(radii.count > 0 ? radii[0] : 0, radii.count > 1 ? radii[1] : 0)
    }

    /// `(rx, ry)` as a radial radius (`RadialRadius::from((f32, f32))`).
    public init(_ rx: Float, _ ry: Float) {
        self = .xy(rx, ry)
    }

    /// The explicit `[rx, ry]` this radius names (`RadialRadius.0`), or `nil` for the box-relative
    /// keywords, which need an element box to resolve.
    public var shapeRadii: Vec2? {
        switch self {
        case let .pixels(r): return Vec2(r, r)
        case let .xy(rx, ry): return Vec2(rx, ry)
        case .farthestCorner, .closestSide, .farthestSide: return nil
        }
    }
}

extension Shape {
    /// Flattens the rectangle `rect = [x, y, w, h]` with corner `radii = [tl, tr, br, bl]` into a
    /// closed polygon in clockwise order, clamping overlapping radii as CSS does
    /// (`rune_core::shape::rounded_rect_points`).
    public static func roundedRectPoints(_ rect: [Float], radii: [Float]) -> [Vec2] {
        guard rect.count >= 4 else { return [] }
        let (x, y, w, h) = (rect[0], rect[1], rect[2], rect[3])
        guard w > 0, h > 0, x.isFinite, y.isFinite, w.isFinite, h.isFinite else { return [] }
        var r: [Float] = (0..<4).map { i in
            let v = i < radii.count ? radii[i] : 0
            return v.isFinite ? max(v, 0) : 0
        }
        var f: Float = 1
        if r[0] + r[1] > w { f = min(f, w / (r[0] + r[1])) }
        if r[2] + r[3] > w { f = min(f, w / (r[2] + r[3])) }
        if r[0] + r[3] > h { f = min(f, h / (r[0] + r[3])) }
        if r[1] + r[2] > h { f = min(f, h / (r[1] + r[2])) }
        for i in 0..<4 { r[i] *= f }
        if r == [0, 0, 0, 0] {
            return [Vec2(x, y), Vec2(x + w, y), Vec2(x + w, y + h), Vec2(x, y + h)]
        }
        let pi = Float(Double.pi)
        let corners: [(Vec2, Float, Float, Float)] = [
            (Vec2(x + r[0], y + r[0]), r[0], pi, 1.5 * pi),
            (Vec2(x + w - r[1], y + r[1]), r[1], 1.5 * pi, 2 * pi),
            (Vec2(x + w - r[2], y + h - r[2]), r[2], 0, pi / 2),
            (Vec2(x + r[3], y + h - r[3]), r[3], pi / 2, pi),
        ]
        var pts: [Vec2] = []
        for (c, rad, a0, a1) in corners {
            if rad <= 1e-4 {
                pts.append(c)
                continue
            }
            let arcLen = rad * (pi / 2)
            let steps = Int(min(max(ceilf(sqrtf(arcLen / Path.tolerance) * 0.5), 2), 64))
            for step in 0...steps {
                let a = a0 + (a1 - a0) * (Float(step) / Float(steps))
                let p = Vec2(c.x + rad * cosf(a), c.y + rad * sinf(a))
                if let prev = pts.last, hypotf(prev.x - p.x, prev.y - p.y) <= 1e-4 { continue }
                pts.append(p)
            }
        }
        if pts.count > 2, let first = pts.first, let last = pts.last, hypotf(first.x - last.x, first.y - last.y) <= 1e-4 {
            pts.removeLast()
        }
        return pts
    }

    // MARK: Gradient fills (`impl Shape` in `shape/gradient.rs`)

    /// Fills the simple polygon through `points` with `gradient` (`Shape::fill_gradient`).
    public func fillGradient(_ points: [Vec2], gradient: ShapeGradient) -> Shape {
        guard points.count >= 3, !gradient.isEmpty else { return self }
        return appendingOp(.fillGradient(points: points, gradient: gradient))
    }

    public func fillGradient(_ points: [[Float]], gradient: ShapeGradient) -> Shape {
        fillGradient(points.compactMap { $0.count >= 2 ? Vec2($0[0], $0[1]) : nil }, gradient: gradient)
    }

    /// Fills `path` under `FillRule.nonZero` with `gradient` (`Shape::fill_path_gradient`).
    public func fillPathGradient(_ path: Path, gradient: ShapeGradient) -> Shape {
        fillPathGradientWith(path, rule: .nonZero, gradient: gradient)
    }

    /// Fills all subpaths of `path` together under `rule` with `gradient` (`Shape::fill_path_gradient_with`).
    public func fillPathGradientWith(_ path: Path, rule: FillRule, gradient: ShapeGradient) -> Shape {
        guard !gradient.isEmpty else { return self }
        let contours = path.subpaths.filter { $0.points.count >= 3 }.map(\.points)
        guard !contours.isEmpty else { return self }
        return appendingOp(.fillCompoundGradient(contours: contours, rule: rule, gradient: gradient))
    }

    /// Fills pre-triangulated `area` with `gradient` (`Shape::fill_area_gradient`).
    public func fillAreaGradient(_ area: Area, gradient: ShapeGradient) -> Shape {
        guard !area.isEmpty, !gradient.isEmpty else { return self }
        return appendingOp(.fillAreaGradient(area: area, gradient: gradient))
    }

    /// Parses SVG 2 path data `d` and fills it under `FillRule.nonZero` with `gradient` (`Shape::fill_svg_gradient`).
    public func fillSvgGradient(_ d: String, gradient: ShapeGradient) -> Shape {
        fillSvgGradientWith(d, rule: .nonZero, gradient: gradient)
    }

    /// Parses SVG 2 path data `d` and fills all subpaths under `rule` with `gradient` (`Shape::fill_svg_gradient_with`).
    public func fillSvgGradientWith(_ d: String, rule: FillRule, gradient: ShapeGradient) -> Shape {
        fillPathGradientWith(Path.fromSvg(d), rule: rule, gradient: gradient)
    }

    /// Fills the axis-aligned rectangle `[x, y, width, height]` with `gradient` (`Shape::rect_gradient`).
    public func rectGradient(_ rect: [Float], gradient: ShapeGradient) -> Shape {
        roundedRectCornersGradient(rect, radii: [0, 0, 0, 0], gradient: gradient)
    }

    /// Like `rectGradient`, with uniform corner `radius` in points (`Shape::rounded_rect_gradient`).
    public func roundedRectGradient(_ rect: [Float], radius: Float, gradient: ShapeGradient) -> Shape {
        roundedRectCornersGradient(rect, radii: [radius, radius, radius, radius], gradient: gradient)
    }

    /// Like `rectGradient`, with per-corner `radii` `[tl, tr, br, bl]` in points
    /// (`Shape::rounded_rect_corners_gradient`).
    public func roundedRectCornersGradient(_ rect: [Float], radii: [Float], gradient: ShapeGradient) -> Shape {
        guard !gradient.isEmpty, rect.count >= 4, rect.prefix(4).allSatisfy(\.isFinite), rect[2] > 0, rect[3] > 0 else {
            return self
        }
        let r4: [Float] = (0..<4).map { i in
            let v = i < radii.count ? radii[i] : 0
            return v.isFinite ? max(0, v) : 0
        }
        return appendingOp(.rectGradient(rect: Array(rect.prefix(4)), radii: r4, gradient: gradient))
    }

    // MARK: Rotation

    /// A copy of this shape rotated clockwise by `radians` about `pivot` in shape coordinates.
    /// Geometry and gradients turn directly without requiring an offscreen layer (`Shape::rotated`).
    /// Axis-aligned `rect` / `rectGradient` ops become rotated polygons.
    public func rotated(_ radians: Float, pivot: Vec2) -> Shape {
        guard ShapeGradient.rotationApplies(radians, pivot) else { return self }
        let (sin, cos) = (sinf(radians), cosf(radians))
        let rot = { (p: Vec2) in ShapeGradient.rotatePoint(p, pivot: pivot, sin: sin, cos: cos) }
        let turned: [Op] = ops.map { op in
            switch op {
            case .hidden: return .hidden
            case let .segment(a, b, width, cap, color):
                return .segment(a: rot(a), b: rot(b), width: width, cap: cap, color: color)
            case let .strokeStyled(points, closed, width, style, color):
                return .strokeStyled(points: points.map(rot), closed: closed, width: width, style: style, color: color)
            case let .stroke(points, closed, width, cap, color):
                return .stroke(points: points.map(rot), closed: closed, width: width, cap: cap, color: color)
            case let .fill(points, color):
                return .fill(points: points.map(rot), color: color)
            case let .fillCompound(contours, rule, color):
                return .fillCompound(contours: contours.map { $0.map(rot) }, rule: rule, color: color)
            case let .fillDiagram(spec, offset, color, budget):
                let localPivot = Vec2(pivot.x - offset.x, pivot.y - offset.y)
                return .fillDiagram(spec: spec.rotated(radians, pivot: localPivot), offset: offset,
                                    color: color, budget: budget)
            case let .fillArea(area, color):
                return .fillArea(area: area.rotated(radians, pivot: pivot), color: color)
            case let .rect(rect, radii, color):
                return .fill(points: Shape.roundedRectPoints(rect, radii: radii).map(rot), color: color)
            case let .tris(points, colors):
                return .tris(points: points.map(rot), colors: colors)
            case let .fillGradient(points, gradient):
                return .fillGradient(points: points.map(rot), gradient: gradient.rotated(radians, pivot: pivot))
            case let .fillCompoundGradient(contours, rule, gradient):
                return .fillCompoundGradient(contours: contours.map { $0.map(rot) }, rule: rule,
                                             gradient: gradient.rotated(radians, pivot: pivot))
            case let .fillAreaGradient(area, gradient):
                return .fillAreaGradient(area: area.rotated(radians, pivot: pivot), gradient: gradient.rotated(radians, pivot: pivot))
            case let .rectGradient(rect, radii, gradient):
                return .fillGradient(points: Shape.roundedRectPoints(rect, radii: radii).map(rot),
                                     gradient: gradient.rotated(radians, pivot: pivot))
            }
        }
        return Shape(ops: turned, viewBox: viewBox, fixedArity: fixedArity)
    }

    public func rotated(_ radians: Float, pivot: [Float]) -> Shape {
        rotated(radians, pivot: Vec2(pivot.count > 0 ? pivot[0] : .nan, pivot.count > 1 ? pivot[1] : .nan))
    }
}

extension Path {
    /// A copy of this path rotated clockwise by `radians` about `pivot` (`Path::rotated`).
    public func rotated(_ radians: Float, pivot: Vec2) -> Path {
        guard ShapeGradient.rotationApplies(radians, pivot) else { return self }
        let (sin, cos) = (sinf(radians), cosf(radians))
        return Path(subpaths: subpaths.map { sub in
            Subpath(points: sub.points.map { ShapeGradient.rotatePoint($0, pivot: pivot, sin: sin, cos: cos) }, closed: sub.closed)
        })
    }

    public func rotated(_ radians: Float, pivot: [Float]) -> Path {
        rotated(radians, pivot: Vec2(pivot.count > 0 ? pivot[0] : .nan, pivot.count > 1 ? pivot[1] : .nan))
    }
}

extension ShapeGradient {
    static func fromKindAndStops(_ kind: ShapeGradientKind, _ stops: [(Float, Color)]) -> Self {
        Self(kind: kind, stops: normalize(stops))
    }

    /// Transforms together with the vector geometry painted by this ramp.
    public func transformed(_ matrix: Affine2) -> Self {
        guard !isEmpty, matrix.isFinite, !matrix.isIdentity else { return self }
        let angle = atan2(matrix.b, matrix.a)
        let transformed: ShapeGradientKind
        switch kind {
        case let .linear(start, end):
            let p = matrix.transformPoint(start), q = matrix.transformPoint(end)
            guard p.x.isFinite, p.y.isFinite, q.x.isFinite, q.y.isFinite else {
                return Self(kind: kind, stops: [])
            }
            transformed = .linear(start: p, end: q)
        case .linearAngle(let radians):
            transformed = .linearAngle(angle: radians + angle)
        case let .radial(center, radius, rotation):
            let p = matrix.transformPoint(center)
            let rx = radius.x * hypot(matrix.a, matrix.b), ry = radius.y * hypot(matrix.c, matrix.d)
            guard p.x.isFinite, p.y.isFinite, rx.isFinite, ry.isFinite, rx > 0, ry > 0 else {
                return Self(kind: kind, stops: [])
            }
            transformed = .radial(center: p, radius: Vec2(rx, ry), rotation: rotation + angle)
        }
        return Self(kind: transformed, stops: stops)
    }

    public func transformed(_ values: [Float]) -> Self {
        guard values.count == 6 else { return self }
        return transformed(Affine2(values[0], values[1], values[2], values[3], values[4], values[5]))
    }
}
