import RuneRef

/// Separates guaranteed transparent hole interiors from a conservative
/// exterior. Only pixels between those regions need the rounded mask SDF.
struct CpuBootShadowHole {
    let interior: CpuBootBin.Solid
    let outer: SIMD4<Float>

    private static func pad(_ edges: SIMD4<Float>) -> Float {
        max(0.001, 0.00001 * max(max(abs(edges.x), abs(edges.z)), max(abs(edges.y), abs(edges.w))))
    }

    init?(_ i: RenderInstance) {
        guard i.uv.z > 0, i.uv.w > 0, i.radii.w.isFinite else { return nil }
        let x = i.rect.x + i.uv.x, y = i.rect.y + i.uv.y
        let edges = SIMD4(x, y, x + i.uv.z, y + i.uv.w)
        guard (0..<4).allSatisfy({ edges[$0].isFinite }) else { return nil }
        let inset = 0.5 + Self.pad(edges)
        var margin = inset
        if i.radii.w < 0 {
            let radius = min(-i.radii.w, min(i.uv.z, i.uv.w) * 0.5)
            let extent = cornerExtent(-radius)
            let c = ShaderConstants.CONTINUOUS_POLY
            margin += extent * (max(0, c.x + c.y + c.z + c.w - 1) + 0.0001)
        }
        guard margin.isFinite else { return nil }
        interior = .init(edges: edges, radii: SIMD4(repeating: i.radii.w), inset: inset)
        outer = edges + SIMD4(-margin, -margin, margin, margin)
    }

    static func outerInterior(_ i: RenderInstance) -> CpuBootBin.Solid? {
        let rect = i.rect
        let edges = SIMD4(rect.x, rect.y, rect.x + rect.z, rect.y + rect.w)
        guard rect.z > 0, rect.w > 0,
              (0..<4).allSatisfy({ edges[$0].isFinite && i.radii[$0].isFinite }) else { return nil }
        var radii = i.radii
        if (0..<4).contains(where: { radii[$0] < 0 }) {
            let m = min(rect.z, rect.w) * 0.5
            func reach(_ r: Float) -> Float { r < 0 ? cornerExtent(-min(-r, m)) : min(r, m) }
            let l = reach(radii.x) >= reach(radii.w) ? radii.x : radii.w
            let r = reach(radii.y) >= reach(radii.z) ? radii.y : radii.z
            radii = [l, r, r, l]
        }
        return .init(edges: edges, radii: radii, inset: 0.5 + Self.pad(edges))
    }
}
