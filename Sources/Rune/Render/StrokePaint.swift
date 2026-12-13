import RuneMotion
import RuneRef

extension Shape.Op {
    var strokeCap: LineCap? {
        switch self {
        case .stroke(_, _, _, let cap, _), .segment(_, _, _, let cap, _): cap
        case .strokeStyled(_, _, _, let style, _): style.cap
        default: nil
        }
    }

    /// Opaque solid round strokes and simple butt/round lines stay analytic.
    /// A sub-pixel expanded stroke uses a one-pixel width with weighted ink.
    func strokeMesh(
        scale: Float, color: SIMD4<Float>, k: SIMD2<Float>, quantize: Bool, cache: StrokeMeshCache
    ) -> (mesh: PaintStrokeMesh, color: SIMD4<Float>)? {
        let points: [Vec2], closed: Bool, width: Float, style: StrokeStyle
        switch self {
        case let .strokeStyled(p, c, w, s, _):
            let roundSolid = s.cap == .round && s.join == .round
            if !s.isDashed && s.cap != .square && ((!c && p.count == 2) || (color.w >= 0.9995 && roundSolid)) {
                return nil
            }
            (points, closed, width, style) = (p, c, w, s.scaled(scale))
        case let .segment(a, b, w, cap, _):
            guard cap == .square else { return nil }
            (points, closed, width, style) = ([a, b], false, w, StrokeStyle(cap: cap, join: .bevel))
        case let .stroke(p, c, w, cap, _):
            guard cap == .square || (color.w < 0.9995 && (c || p.count > 2)) else { return nil }
            (points, closed, width, style) = (p, c, w, StrokeStyle(cap: cap, join: cap == .round ? .round : .bevel))
        default: return nil
        }
        let pixels = width * scale
        let ink = color * min(1, pixels)
        guard pixels > 0, pixels.isFinite, ink.w > 0.0005, k.x.isFinite, k.y.isFinite else { return (([], []), .zero) }
        let mesh = cache.expandTransformed(points, scale: k, quantize: quantize,
                                           closed: closed, width: max(1, pixels), style: style)
        return (mesh, ink)
    }

    /// Fixed-arity placeholders belong to the GPU command buffer only.
    /// A reference segment uses the same transform and caps as a two-point
    /// stroke, without allocating its points for the analytic case.
    func pushReferenceSegment(
        scale: Float, color: SIMD4<Float>, clip: SIMD4<Float>, primitives: inout [Primitive],
        origin: SIMD2<Float>, k: SIMD2<Float>, quantize: Bool, cache: StrokeMeshCache
    ) {
        guard case let .segment(a, b, width, cap, _) = self, color.w > 0.0005 else { return }
        if cap == .square {
            _ = pushStrokeMesh(scale: scale, color: color, clip: clip, primitives: &primitives,
                               origin: origin, k: k, quantize: quantize, cache: cache)
            return
        }
        func at(_ p: Vec2) -> SIMD2<Float> {
            let local = SIMD2(p.x, p.y) * k
            return origin + (quantize ? SIMD2(PixelSnap.quantizePx(local.x), PixelSnap.quantizePx(local.y)) : local)
        }
        primitives.append(.segment(from: at(a), to: at(b), width: width * scale,
                                   color: color, roundCap: cap == .round, clip: clip))
    }

    func pushStrokeMesh(
        scale: Float, color: SIMD4<Float>, clip: SIMD4<Float>, primitives: inout [Primitive],
        origin: SIMD2<Float>, k: SIMD2<Float>, quantize: Bool, cache: StrokeMeshCache
    ) -> Bool {
        if color.w >= 1, origin.x.isFinite, origin.y.isFinite,
           opaqueDashes(scale: scale, k: k, quantize: quantize, segment: { a, b, width, round in
               primitives.append(.segment(from: origin + a, to: origin + b, width: width,
                                          color: color, roundCap: round, clip: clip))
           }, corner: { mesh in
               ShapeSolidPaint.triangles(mesh.vertices, mesh.triangles, at: { origin + SIMD2($0.x, $0.y) },
                                         fill: { _ in color }) { a, b, c, mask, ink in
                   primitives.append(.triangle(v0: a, v1: b, v2: c, aaMask: UInt8(mask), color: ink, clip: clip))
               }
           }) != nil { return true }
        guard let (mesh, ink) = strokeMesh(scale: scale, color: color, k: k, quantize: quantize, cache: cache) else { return false }
        guard origin.x.isFinite && origin.y.isFinite else { return true }
        ShapeSolidPaint.triangles(mesh.vertices, mesh.triangles, at: { origin + SIMD2($0.x, $0.y) },
                                  fill: { _ in ink }) { a, b, c, mask, color in
            primitives.append(.triangle(v0: a, v1: b, v2: c, aaMask: UInt8(mask), color: color, clip: clip))
        }
        return true
    }
}
