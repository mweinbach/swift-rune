import Foundation

/// A world-space layer transform. Coordinates entering and leaving this
/// boundary are device pixels. Matrix inversion and near-plane clipping use
/// Double so a tiny perspective term can coexist with a large translation.
package struct LayerTransform: Sendable, Equatable {
    private static let minimumW = 1e-6
    private static let projectedLimit = 1e7

    package let rows: [Double]
    package let isAffine: Bool

    package init(rows: [Double], isAffine: Bool) {
        precondition(rows.count == 9)
        self.rows = rows
        self.isAffine = isAffine
    }

    package init(affine m: [Float]) {
        precondition(m.count == 6)
        rows = [m[0], m[1], m[4], m[2], m[3], m[5], 0, 0, 1].map(Double.init)
        isAffine = true
    }

    package init(homography h: [Float]) {
        precondition(h.count == 9)
        rows = h.map(Double.init)
        isAffine = false
    }

    package var inverse: LayerTransform? {
        guard rows.allSatisfy(\.isFinite) else { return nil }
        let a = rows[0], b = rows[1], c = rows[2]
        let d = rows[3], e = rows[4], f = rows[5]
        let g = rows[6], h = rows[7], i = rows[8]
        let c00 = e*i - f*h, c01 = f*g - d*i, c02 = d*h - e*g
        let c10 = c*h - b*i, c11 = a*i - c*g, c12 = b*g - a*h
        let c20 = b*f - c*e, c21 = c*d - a*f, c22 = a*e - b*d
        let det = a*c00 + b*c01 + c*c02
        let scale = isAffine ? a*a + b*b + d*d + e*e : abs(a*c00) + abs(b*c01) + abs(c*c02)
        guard det.isFinite, scale.isFinite, abs(det) > 1e-12 * max(1, scale) else { return nil }
        let inv = [c00, c10, c20, c01, c11, c21, c02, c12, c22].map { $0 / det }
        guard inv.allSatisfy(\.isFinite) else { return nil }
        if isAffine, !inv.allSatisfy({ Float($0).isFinite }) { return nil }
        return LayerTransform(rows: inv, isAffine: isAffine)
    }

    @inline(__always)
    package func project(_ point: SIMD2<Float>) -> SIMD2<Float>? {
        let x = Double(point.x), y = Double(point.y)
        let w = rows[6] * x + rows[7] * y + rows[8]
        guard w.isFinite, w > Self.minimumW else { return nil }
        let qx = Float((rows[0] * x + rows[1] * y + rows[2]) / w)
        let qy = Float((rows[3] * x + rows[4] * y + rows[5]) / w)
        return qx.isFinite && qy.isFinite ? SIMD2(qx, qy) : nil
    }

    /// Axis-aligned bounds of edges [left, top, right, bottom]. Clip the
    /// polygon in homogeneous space before dividing, including intersections
    /// where an edge crosses the camera's near plane.
    package func bounds(_ edges: SIMD4<Float>) -> SIMD4<Float>? {
        guard rows.allSatisfy(\.isFinite),
              edges.x.isFinite, edges.y.isFinite, edges.z.isFinite, edges.w.isFinite,
              edges.x < edges.z, edges.y < edges.w else { return nil }
        let x0 = Double(edges.x), x1 = Double(edges.z), y0 = Double(edges.y), y1 = Double(edges.w)
        let corners = [SIMD2(x0, y0), SIMD2(x1, y0), SIMD2(x1, y1), SIMD2(x0, y1)]
        func divisor(_ p: SIMD2<Double>) -> Double {
            rows[6] * p.x + rows[7] * p.y + rows[8]
        }
        var bounds = SIMD4<Float>(.infinity, .infinity, -.infinity, -.infinity)
        func include(_ p: SIMD2<Double>) {
            let w = max(Self.minimumW, divisor(p))
            let qx = (rows[0] * p.x + rows[1] * p.y + rows[2]) / w
            let qy = (rows[3] * p.x + rows[4] * p.y + rows[5]) / w
            let limit = Self.projectedLimit
            let x = Float(min(limit, max(-limit, qx)))
            let y = Float(min(limit, max(-limit, qy)))
            bounds = SIMD4(min(bounds.x, x), min(bounds.y, y), max(bounds.z, x), max(bounds.w, y))
        }
        var previous = corners[3]
        var lastW = divisor(previous)
        for current in corners {
            let w = divisor(current)
            if (w >= Self.minimumW) != (lastW >= Self.minimumW) {
                let t = max(0, min(1, (Self.minimumW - lastW) / (w - lastW)))
                include(previous + (current - previous) * t)
            }
            if w >= Self.minimumW { include(current) }
            previous = current
            lastW = w
        }
        return (bounds.x < bounds.z && bounds.y < bounds.w) ? bounds : nil
    }

    package func bounds(_ edges: [Float]) -> [Float]? {
        guard edges.count == 4, let b = bounds(SIMD4(edges[0], edges[1], edges[2], edges[3])) else { return nil }
        return [b.x, b.y, b.z, b.w]
    }
}

extension Primitive {
    /// Apply a device-pixel affine matrix [a, b, c, d, tx, ty] to a layer.
    /// The Swift CPU packet keeps its blur radius in params.w, so the unused
    /// final float carries the transform tag until conversion to a GPU packet.
    public func affine(_ matrix: [Float]) -> Self {
        guard kind == .layerBegin, matrix.count == 6 else { return self }
        var result = self
        result._pad = 3
        result.border = SIMD4(matrix[0], matrix[1], matrix[2], matrix[3])
        result.uv.x = matrix[4]
        result.uv.y = matrix[5]
        result.turn = 0
        return result
    }

    /// Apply a row-major 3×3 homography to a layer composite.
    public func perspective(_ matrix: [Float]) -> Self {
        guard kind == .layerBegin, matrix.count == 9 else { return self }
        var result = self
        result._pad = 5
        result.border = SIMD4(matrix[0], matrix[1], matrix[3], matrix[4])
        result.uv.x = matrix[2]
        result.uv.y = matrix[5]
        result.fill.x = matrix[6]
        result.fill.y = matrix[7]
        result.fill.z = matrix[8]
        result.turn = 0
        return result
    }

    package var layerTransform: LayerTransform? {
        guard kind == .layerBegin else { return nil }
        switch _pad {
        case 3: return LayerTransform(affine: [border.x, border.y, border.z, border.w, uv.x, uv.y])
        case 5: return LayerTransform(homography: [
            border.x, border.y, uv.x, border.z, border.w, uv.y, fill.x, fill.y, fill.z
        ])
        default: return nil
        }
    }

    /// Lean the top of a box right for a positive tangent. The slanted
    /// parallelogram stays inside the original bounds.
    public func slant(_ tangent: Float) -> Self {
        guard tangent.isFinite, tangent != 0, rect.w > 0, rect.z > 0 else { return self }
        let limit = rect.z / rect.w
        let t = min(limit, max(-limit, tangent))
        var result = self
        switch kind {
        case .roundedRect where params.x >= 0:
            result.uv = SIMD4(t, 0, 0, -1)
        case .linearGradient:
            result.uv.w = t
        case .multiGradient where uv.z == 0:
            result.uv.w = t
        case .effectSlot:
            result.border.z = t
        default:
            return self
        }
        return result
    }

    package var boxSlant: Float {
        switch kind {
        case .roundedRect where uv.z == 0 && uv.w < 0: return uv.x
        case .linearGradient: return uv.w
        case .multiGradient where uv.z == 0: return uv.w
        case .effectSlot: return border.z
        default: return 0
        }
    }
}

extension OraclePrimitive {
    package var layerTransform: LayerTransform? {
        guard params.count == 4, params[1] == 8, border.count == 4, uv.count == 4, fill.count == 4 else {
            return nil
        }
        switch params[3] {
        case 3: return LayerTransform(affine: [border[0], border[1], border[2], border[3], uv[0], uv[1]])
        case 5: return LayerTransform(homography: [
            border[0], border[1], uv[0], border[2], border[3], uv[1], fill[0], fill[1], fill[2]
        ])
        default: return nil
        }
    }
}
