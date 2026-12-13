import RuneMotion

public enum VectorMatteMode: Sendable, Hashable {
    case alpha, alphaInverted, luma, lumaInverted
}

/// Scene traversal supplies local geometry, the cumulative transform and
/// opacity. A sink that needs layers can use the group and matte callbacks.
public protocol VectorSink {
    mutating func beginScene(_ viewBox: Vec2)
    mutating func endScene()
    mutating func beginGroup(_ worldTransform: Affine2, _ opacity: Float)
    mutating func endGroup()
    mutating func pushClip(_ path: Path, _ rule: FillRule, _ worldTransform: Affine2)
    mutating func popClip()
    mutating func pushMatte(_ mode: VectorMatteMode, _ path: Path, _ rule: FillRule, _ worldTransform: Affine2)
    mutating func popMatte()
    mutating func fillPath(_ path: Path, _ rule: FillRule, _ antiAlias: Bool, _ paint: ResolvedPaint,
                           _ worldTransform: Affine2, _ opacity: Float)
    mutating func fillArea(_ area: Area, _ antiAlias: Bool, _ paint: ResolvedPaint,
                           _ worldTransform: Affine2, _ opacity: Float)
    mutating func fillRect(_ rect: SIMD4<Float>, _ radii: SIMD4<Float>, _ antiAlias: Bool,
                           _ paint: ResolvedPaint, _ worldTransform: Affine2, _ opacity: Float)
    mutating func strokePath(_ path: Path, _ width: Float, _ cap: LineCap, _ color: Color, _ scaleWidth: Bool,
                             _ worldTransform: Affine2, _ opacity: Float)
    mutating func strokePathStyled(_ path: Path, _ width: Float, _ style: StrokeStyle, _ color: Color,
                                   _ scaleWidth: Bool, _ worldTransform: Affine2, _ opacity: Float)
}

extension VectorSink {
    public mutating func beginScene(_ viewBox: Vec2) {}
    public mutating func endScene() {}
    public mutating func beginGroup(_ worldTransform: Affine2, _ opacity: Float) {}
    public mutating func endGroup() {}
    public mutating func pushClip(_ path: Path, _ rule: FillRule, _ worldTransform: Affine2) {}
    public mutating func popClip() {}
    public mutating func pushMatte(_ mode: VectorMatteMode, _ path: Path, _ rule: FillRule, _ worldTransform: Affine2) {}
    public mutating func popMatte() {}
    public mutating func strokePathStyled(_ path: Path, _ width: Float, _ style: StrokeStyle, _ color: Color,
                                          _ scaleWidth: Bool, _ worldTransform: Affine2, _ opacity: Float) {
        strokePath(path, width, style.cap, color, scaleWidth, worldTransform, opacity)
    }
}

/// Emits regular Shape operations. Convex clips and alpha mattes are applied
/// directly to geometry. Preserve the stack level of unsupported masks.
public struct ShapeSink: VectorSink, Sendable {
    public private(set) var shape: Shape
    private let applyViewBox: Bool
    private var clips: [VectorClipRing?] = []
    private var clipped: Bool { clips.contains { $0 != nil } }

    public init(_ shape: Shape = Shape(), applyViewBox: Bool = true) {
        self.shape = shape
        self.applyViewBox = applyViewBox
    }
    public static func withoutViewBox(_ shape: Shape = Shape()) -> Self { Self(shape, applyViewBox: false) }

    public mutating func beginScene(_ viewBox: Vec2) {
        if applyViewBox && viewBox.x.isFinite && viewBox.y.isFinite && viewBox.x > 0 && viewBox.y > 0 {
            shape.viewBox = viewBox
        }
    }

    public mutating func pushClip(_ path: Path, _ rule: FillRule, _ worldTransform: Affine2) {
        clips.append(VectorClipRing(path, worldTransform))
    }
    public mutating func popClip() { _ = clips.popLast() }
    public mutating func pushMatte(_ mode: VectorMatteMode, _ path: Path, _ rule: FillRule, _ worldTransform: Affine2) {
        clips.append(mode == .alpha ? VectorClipRing(path, worldTransform) : nil)
    }
    public mutating func popMatte() { _ = clips.popLast() }

    private func polygon(_ input: [Vec2], _ matrix: Affine2) -> [Vec2] {
        guard input.count >= 3 else { return [] }
        var points = matrix.isIdentity ? input : input.map(matrix.transformPoint)
        for case let ring? in clips {
            points = ring.polygon(points)
            if points.isEmpty { break }
        }
        return points
    }

    private func polyline(_ points: [Vec2], _ closed: Bool) -> [[Vec2]] {
        guard points.count > 1 else { return [] }
        let n = closed && points.count > 2 ? points.count : points.count - 1
        var pieces = [[Vec2]]()
        segments: for i in 0..<n {
            var start = points[i], end = points[(i + 1) % points.count]
            for case let ring? in clips {
                guard let clipped = ring.segment(start, end) else { continue segments }
                (start, end) = clipped
            }
            if let prior = pieces.last?.last, VectorClipRing.distanceSquared(prior, start) <= 1e-6 {
                pieces[pieces.count - 1].append(end)
            } else { pieces.append([start, end]) }
        }
        return pieces
    }

    private func resolved(_ paint: ResolvedPaint, _ matrix: Affine2, _ opacity: Float) -> ResolvedPaint? {
        guard vectorAlpha(opacity) > 1e-4, matrix.isFinite else { return nil }
        let sampled = paint.withOpacity(opacity)
        if sampled.isInvisible { return nil }
        if case .gradient(let gradient) = sampled {
            let world = gradient.transformed(matrix)
            return world.isEmpty ? nil : .gradient(world)
        }
        return sampled
    }

    private mutating func fillContours(_ contours: [[Vec2]], _ rule: FillRule, _ aa: Bool, _ paint: ResolvedPaint) {
        guard !contours.isEmpty else { return }
        switch paint {
        case .solid(let color):
            if aa {
                shape.appendOp(.fillCompound(contours: contours, rule: rule, color: color))
            } else {
                let path = Path(subpaths: contours.map { .init(points: $0, closed: true) })
                let area = Area(path, rule: rule)
                if !area.isEmpty { shape.appendOp(.fillArea(area: area.crisp(), color: color)) }
            }
        case .gradient(let gradient):
            shape.appendOp(.fillCompoundGradient(contours: contours, rule: rule, gradient: gradient))
        }
    }

    public mutating func fillPath(_ path: Path, _ rule: FillRule, _ antiAlias: Bool,
                                  _ paint: ResolvedPaint, _ worldTransform: Affine2, _ opacity: Float) {
        guard let world = resolved(paint, worldTransform, opacity) else { return }
        let contours = path.subpaths.map { polygon($0.points, worldTransform) }.filter { !$0.isEmpty }
        fillContours(contours, rule, antiAlias, world)
    }

    public mutating func fillArea(_ area: Area, _ antiAlias: Bool, _ paint: ResolvedPaint,
                                  _ worldTransform: Affine2, _ opacity: Float) {
        guard !area.isEmpty, let world = resolved(paint, worldTransform, opacity) else { return }
        if clipped {
            let contours = area.contours.map { polygon($0, worldTransform) }.filter { !$0.isEmpty }
            fillContours(contours, .nonZero, antiAlias, world)
            return
        }
        let result = area.transformed(worldTransform)
        guard !result.isEmpty else { return }
        switch world {
        case .solid(let color): shape.appendOp(.fillArea(area: antiAlias ? result : result.crisp(), color: color))
        case .gradient(let gradient): shape.appendOp(.fillAreaGradient(area: result, gradient: gradient))
        }
    }

    public mutating func fillRect(_ rect: SIMD4<Float>, _ radii: SIMD4<Float>, _ antiAlias: Bool,
                                  _ paint: ResolvedPaint, _ worldTransform: Affine2, _ opacity: Float) {
        let r = [rect.x, rect.y, rect.z, rect.w]
        guard r.allSatisfy(\.isFinite), rect.z > 0, rect.w > 0,
              let world = resolved(paint, worldTransform, opacity) else { return }
        let corners = [radii.x, radii.y, radii.z, radii.w].map { $0.isFinite ? max(0, $0) : 0 }
        let m = worldTransform
        if !clipped && antiAlias && m.isAxisAlignedPositive {
            let bounds = [rect.x * m.a + m.tx, rect.y * m.d + m.ty, rect.z * m.a, rect.w * m.d]
            guard bounds.allSatisfy(\.isFinite), bounds[2] > 0, bounds[3] > 0 else { return }
            let scaled = corners.map { $0 * min(m.a, m.d) }
            switch world {
            case .solid(let color): shape.appendOp(.rect(rect: bounds, radii: scaled, color: color))
            case .gradient(let gradient): shape.appendOp(.rectGradient(rect: bounds, radii: scaled, gradient: gradient))
            }
        } else {
            let points = polygon(Shape.roundedRectPoints(r, radii: corners), m)
            guard points.count >= 3 else { return }
            switch world {
            case .solid(let color) where antiAlias: shape.appendOp(.fill(points: points, color: color))
            case .solid: fillContours([points], .nonZero, false, world)
            case .gradient(let gradient): shape.appendOp(.fillGradient(points: points, gradient: gradient))
            }
        }
    }

    public mutating func strokePath(_ path: Path, _ width: Float, _ cap: LineCap, _ color: Color, _ scaleWidth: Bool,
                                    _ worldTransform: Affine2, _ opacity: Float) {
        emitStroke(path, width, cap, nil, color, scaleWidth, worldTransform, opacity)
    }
    public mutating func strokePathStyled(_ path: Path, _ width: Float, _ style: StrokeStyle, _ color: Color,
                                          _ scaleWidth: Bool, _ worldTransform: Affine2, _ opacity: Float) {
        let styled = style.cap == .square || style.join != .round || style.isDashed
        emitStroke(path, width, style.cap, styled ? style : nil, color, scaleWidth, worldTransform, opacity)
    }

    private mutating func emitStroke(_ path: Path, _ width: Float, _ cap: LineCap, _ style: StrokeStyle?,
                                     _ color: Color, _ scaleWidth: Bool, _ matrix: Affine2, _ opacity: Float) {
        let scale = scaleWidth ? matrix.strokeScale : 1
        let worldWidth = width * scale
        var tint = color
        tint.a = vectorAlpha(color.a) * vectorAlpha(opacity)
        guard tint.a > 1e-4, matrix.isFinite, worldWidth.isFinite, worldWidth > 0 else { return }
        var scaled = style
        if let style, style.isDashed, scale != 1 {
            scaled = style.withDashArray(style.dashArray.map { $0 * scale }).withDashOffset(style.dashOffset * scale)
        }
        func operation(_ points: [Vec2], _ closed: Bool) -> Shape.Op {
            if let scaled {
                return .strokeStyled(points: points, closed: closed, width: worldWidth, style: scaled, color: tint)
            }
            return .stroke(points: points, closed: closed, width: worldWidth, cap: cap, color: tint)
        }
        let hasClip = clipped
        for sub in path.subpaths where sub.points.count >= 2 {
            let points = matrix.isIdentity ? sub.points : sub.points.map(matrix.transformPoint)
            if hasClip {
                for piece in polyline(points, sub.closed) { shape.appendOp(operation(piece, false)) }
            } else {
                shape.appendOp(operation(points, sub.closed))
            }
        }
    }
}
