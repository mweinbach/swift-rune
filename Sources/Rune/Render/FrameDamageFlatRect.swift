// crates/rune/src/window/surface/damage/diff/flat_rect.rs
import Foundation

extension FrameDamage {
    /// When a solid quad changes extent, pixels inside the common, fully
    /// opaque interior keep their previous values. Only that proven region
    /// can be excluded from both the original and replacement footprints.
    static func flatOpaque(_ q: RenderInstance) -> Bool {
        let r = q.rect, c = q.clip
        guard q.params.y == KIND_RECT, q.fill.w == 1, q.fade == .zero, q.uv == .zero,
              q.params.x == 0, q.params.z == 0, r.z > 0, r.w > 0, c.z > c.x, c.w > c.y,
              finite(q.params), finite(q.fill), finite(q.border), finite(q.radii), finite(c), finite(r)
        else { return false }
        return abs(r.x) <= 1e6 && abs(r.y) <= 1e6 && abs(r.x + r.z) <= 1e6 && abs(r.y + r.w) <= 1e6
    }

    static func sameFlatStyle(_ a: RenderInstance, _ b: RenderInstance) -> Bool {
        guard flatOpaque(a), flatOpaque(b) else { return false }
        var probe = a
        probe.rect = b.rect
        return instancesBitEqual(probe, b)
    }

    private static func opaqueInteriors(_ q: RenderInstance, _ size: (UInt32, UInt32))
        -> (PixelRect?, PixelRect?) {
        let r = q.rect, c = q.clip, limit = min(q.rect.z, q.rect.w) * 0.5
        func reach(_ radius: Float) -> Float {
            radius < 0 ? cornerExtent(-min(-radius, limit)) : min(radius, limit)
        }
        func inset(_ left: Float, _ top: Float, _ right: Float, _ bottom: Float) -> PixelRect? {
            let x0 = max(r.x + left + 1, c.x + 1)
            let y0 = max(r.y + top + 1, c.y + 1)
            let x1 = min(r.x + r.z - right - 1, c.z - 1)
            let y1 = min(r.y + r.w - bottom - 1, c.w - 1)
            guard finite(SIMD4(x0, y0, x1, y1)),
                  x0 - c.x >= 0.5, c.z - x1 >= 0.5, y0 - c.y >= 0.5, c.w - y1 >= 0.5 else { return nil }
            func pixel(_ value: Float, _ bound: UInt32) -> UInt32 {
                min(bound, UInt32(exactly: max(value, 0)) ?? bound)
            }
            let result = PixelRect(pixel(ceilf(x0), size.0), pixel(ceilf(y0), size.1),
                                   pixel(floorf(x1), size.0), pixel(floorf(y1), size.1))
            return result.z > result.x && result.w > result.y ? result : nil
        }
        let tl = reach(q.radii.x), tr = reach(q.radii.y), br = reach(q.radii.z), bl = reach(q.radii.w)
        return (inset(max(tl, bl), 0, max(tr, br), 0), inset(0, max(tl, tr), 0, max(bl, br)))
    }

    static func sharedOpaqueInterior(_ old: RenderInstance, _ new: RenderInstance,
                                     size: (UInt32, UInt32), shifted: SIMD2<Int32> = .zero) -> PixelRect? {
        guard sameFlatStyle(old, new) else { return nil }
        let (oh, ov) = opaqueInteriors(old, size)
        let (nh, nv) = opaqueInteriors(new, size)
        func common(_ original: PixelRect?, _ next: PixelRect?) -> PixelRect? {
            guard let original, let next, let moved = ScrollDamage.shift(original, shifted, size) else { return nil }
            return intersectRect(moved, next)
        }
        let horizontal = common(oh, nh), vertical = common(ov, nv)
        if let h = horizontal, let v = vertical { return area64(h) >= area64(v) ? h : v }
        return horizontal ?? vertical
    }

    /// Disjoint top, bottom, left and right strips of r outside the hole.
    static func difference(_ r: PixelRect, _ hole: PixelRect, emit: (PixelRect) -> Void) {
        guard r.x < r.z, r.y < r.w else { return }
        guard let i = intersectRect(r, hole) else { emit(r); return }
        if r.y < i.y { emit(PixelRect(r.x, r.y, r.z, i.y)) }
        if i.w < r.w { emit(PixelRect(r.x, i.w, r.z, r.w)) }
        if r.x < i.x { emit(PixelRect(r.x, i.y, i.x, i.w)) }
        if i.z < r.z { emit(PixelRect(i.z, i.y, r.z, i.w)) }
    }

    private static func containsRect(_ outer: PixelRect, _ inner: PixelRect) -> Bool {
        outer.x <= inner.x && outer.y <= inner.y && inner.z <= outer.z && inner.w <= outer.w
    }

    static func addHole(_ r: PixelRect, to holes: inout [PixelRect]) {
        guard r.z > r.x, r.w > r.y, !holes.contains(where: { containsRect($0, r) }) else { return }
        holes.removeAll { containsRect(r, $0) }
        if holes.count < 8 { holes.append(r) }
        else if let i = holes.indices.min(by: { area64(holes[$0]) < area64(holes[$1]) }),
                area64(r) > area64(holes[i]) { holes[i] = r }
    }

    private static func mergePermitted(_ a: PixelRect, _ b: PixelRect, holes: [PixelRect]) -> Bool {
        let joined = joinRect(a,b)
        func overlap(_ r: PixelRect, _ h: PixelRect) -> UInt64 {
            intersectRect(r,h).map(area64) ?? 0
        }
        func saturatingAdd(_ x: UInt64, _ y: UInt64) -> UInt64 {
            x > UInt64.max - y ? .max : x + y
        }
        if area64(joined) <= saturatingAdd(area64(a), area64(b)) { return true }
        return holes.allSatisfy { h in
            let base = saturatingAdd(overlap(a,h), overlap(b,h))
            return overlap(joined,h) <= saturatingAdd(base, 256)
        }
    }

    /// Preserve large interiors while enforcing the renderer's rectangle
    /// count. A mandatory merge chooses the least overdraw, breaking ties
    /// by total area. Bounds on the working set cap worst-case scan cost.
    private static func mergeLeastWaste(_ rects: inout [PixelRect]) {
        var best = (waste: UInt64.max, area: UInt64.max, i: 0, j: 1)
        for i in rects.indices {
            let area = area64(rects[i])
            for j in (i + 1)..<rects.count {
                let union = area64(joinRect(rects[i], rects[j]))
                let uncovered = union - area
                let waste = uncovered - min(uncovered, area64(rects[j]))
                if (waste, union) < (best.waste, best.area) { best = (waste, union, i, j) }
            }
        }
        let merged = joinRect(rects[best.i], rects[best.j])
        rects.swapAt(best.j, rects.count - 1)
        rects.removeLast()
        rects.swapAt(best.i, rects.count - 1)
        rects.removeLast()
        rects.removeAll { containsRect(merged, $0) }
        rects.append(merged)
    }

    static func finishRects(_ each: inout [PixelRect], holes: [PixelRect],
                            size: (UInt32, UInt32)) -> [PixelRect] {
        if holes.isEmpty { return finishRects(each, size: size) }
        if each.isEmpty { return [] }
        func order(_ a: PixelRect, _ b: PixelRect) -> Bool { (a.y,a.x,a.w,a.z) < (b.y,b.x,b.w,b.z) }
        each.sort(by: order)
        var rects: [PixelRect] = []
        rects.reserveCapacity(min(64, each.count))
        for var r in each where r.z > r.x && r.w > r.y {
            while let i = rects.firstIndex(where: { nearRect($0, r) && mergePermitted($0, r, holes: holes) }) {
                rects.swapAt(i, rects.count - 1)
                r = joinRect(r, rects.removeLast())
            }
            if rects.count == 64 { mergeLeastWaste(&rects) }
            rects.append(r)
        }
        while rects.count > maxRects { mergeLeastWaste(&rects) }
        rects.sort(by: order)
        return rects
    }
}
