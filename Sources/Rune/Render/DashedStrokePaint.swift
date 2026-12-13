// crates/rune/src/runtime/paint/shape/dashed.rs
import RuneMotion

extension Shape.Op {
    /// Return nil for overlap-sensitive strokes, which require winding
    /// resolution. Otherwise report whether all emitted geometry can shift
    /// exactly with a retained paint entry.
    func opaqueDashes(
        scale: Float, k: SIMD2<Float>, quantize: Bool,
        segment: (SIMD2<Float>, SIMD2<Float>, Float, Bool) -> Void,
        corner: (ExpandedTriangles) -> Void
    ) -> Bool? {
        guard case let .strokeStyled(points, closed, width, source, color) = self,
              source.isDashed, source.cap != .square, color.a >= 1, points.count >= 2 else { return nil }
        let pixels = width * scale
        guard pixels > 0, pixels <= StrokeStyle.maxWidth, k.x.isFinite, k.y.isFinite else { return nil }
        let single = !closed && points.count == 2
        guard pixels >= 1 || single else { return nil }
        let style = source.scaled(scale)
        guard style.isDashed else { return nil }
        let round = style.cap == .round
        for i in stride(from: 1, to: style.dashArray.count, by: 2) {
            let gap = style.dashArray[i]
            if round && gap < (pixels < 1 ? 2 : pixels) { return nil }
            if !round && pixels < 1 && gap != 0 && gap < 1 { return nil }
        }

        typealias Point = StrokeExpansion.Point
        func snapped(_ q: SIMD2<Float>) -> SIMD2<Float> {
            quantize ? SIMD2(PixelSnap.quantizePx(q.x), PixelSnap.quantizePx(q.y)) : q
        }
        func local(_ p: Vec2) -> Point { Point(snapped(SIMD2(p.x, p.y) * k)) }
        func onGrid(_ value: Float) -> Bool {
            abs(value) < 131_072 && (quantize || PixelSnap.quantizePx(value) == value)
        }
        var shiftable = onGrid(max(0.5, pixels / 2) + 1)
        func emit(_ a: Point, _ b: Point) {
            if a == b && !round { return }
            let start = snapped(SIMD2<Float>(a)), end = snapped(SIMD2<Float>(b))
            if shiftable {
                shiftable = onGrid(start.x) && onGrid(start.y) && onGrid(end.x) && onGrid(end.y)
            }
            segment(start, end, pixels, round)
        }
        let first = local(points[0])
        var lo = first, hi = first
        for point in points {
            let p = local(point)
            guard abs(p.x) <= Double(StrokeStyle.maxCoordinate),
                  abs(p.y) <= Double(StrokeStyle.maxCoordinate) else { return nil }
            lo = SIMD2(min(lo.x, p.x), min(lo.y, p.y))
            hi = SIMD2(max(hi.x, p.x), max(hi.y, p.y))
        }
        guard max(hi.x - lo.x, hi.y - lo.y) <= Double(StrokeStyle.maxSpan) else { return nil }
        if single, StrokeExpansion.straightDashes(first, local(points[1]), style: style, emit: emit) {
            return shiftable
        }

        let pieces = StrokeExpansion.dashPieces(points.map(local), closed: closed, style: style)
        for piece in pieces {
            guard let start = piece.points.first, let end = piece.points.last else { continue }
            if !piece.closed && StrokeExpansion.straightPiece(piece.points) {
                emit(start, end)
            } else {
                // Only a dash crossing a corner needs a mesh. Keep this small
                // transient expansion out of the long-lived stroke cache.
                let path = piece.points.map { Vec2(Float($0.x), Float($0.y)) }
                let mesh = expandStroke(path, closed: piece.closed, width: max(1, pixels),
                                        style: style.withDashArray([]))
                if !mesh.triangles.isEmpty { corner(mesh); shiftable = false }
            }
        }
        return shiftable
    }
}
