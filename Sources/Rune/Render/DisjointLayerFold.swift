// crates/rune-render/src/instance.rs
// Small, disjoint leaves can carry the scope clip and fade themselves. The
// proof uses the geometry actually rasterized, including shadow and AA extents.
enum DisjointLayerFold {
    typealias Box = SIMD4<Float>

    static func finite(_ a: Box) -> Bool {
        a.x.isFinite && a.y.isFinite && a.z.isFinite && a.w.isFinite
    }

    static func hardClip(_ child: Box, _ scope: Box) -> Box? {
        guard finite(child), finite(scope) else { return nil }
        if child == NO_CLIP { return scope }
        if scope == NO_CLIP { return child }
        let result = Box(max(child.x, scope.x), max(child.y, scope.y),
                         min(child.z, scope.z), min(child.w, scope.w))
        // Two coverage ramps at a shared fractional edge multiply. Their
        // intersection is exact only if the edge tests cannot both be partial.
        func whole(_ x: Float) -> Bool { x.rounded(.towardZero) == x }
        func exact(_ c0: Float, _ c1: Float, _ p0: Float, _ p1: Float) -> Bool {
            if c1 <= c0 || p1 <= p0 || (whole(c0) && whole(c1) && whole(p0) && whole(p1)) {
                return true
            }
            let width = min(c1, p1) - max(c0, p0)
            if width <= 0 { return width <= -1 }
            return width >= 1 && (abs(c0 - p0) >= 1 || (whole(c0) && whole(p0)))
                && (abs(c1 - p1) >= 1 || (whole(c1) && whole(p1)))
        }
        return exact(child.x, child.z, scope.x, scope.z)
            && exact(child.y, child.w, scope.y, scope.w) ? result : nil
    }

    private static func bounds(_ item: RenderInstance) -> Box? {
        switch item.primitiveKind {
        case .glyph:
            guard item.params.x == 0, item.radii.x <= 0.5, !item.isLCDGlyph else { return nil }
        case .rect, .shadow, .gradient, .dashed, .radial:
            guard item.params.z.isFinite, item.params.z >= 0 else { return nil }
            if (item.params.y == KIND_RECT || item.params.y == KIND_SHADOW),
               item.uv.z < 0, !finite(item.uv) { return nil }
        case .inset, .segment, .triangle, .image: break
        default: return nil
        }
        guard finite(item.rect), item.rect.z >= 0, item.rect.w >= 0,
              finite(item.clip), var b = item.quadBounds(), finite(b) else { return nil }
        if item.clip != NO_CLIP {
            let c = item.clip
            if c.z <= c.x || c.w <= c.y { return .zero }
            b = Box(max(b.x, c.x), max(b.y, c.y), min(b.z, c.z), min(b.w, c.w))
        }
        return b + Box(-1, -1, 1, 1)
    }

    private static func overlaps(_ a: Box, _ b: Box) -> Bool {
        max(a.x, b.x) < min(a.z, b.z) && max(a.y, b.y) < min(a.w, b.w)
    }

    static func apply(_ items: inout [RenderInstance], start: Int, count: Int) -> Bool {
        let scope = items[start]
        guard (2...8).contains(count), scope.params.y == KIND_LAYER,
              scope.border.y == 0, scope.radii == .zero, scope.params.x == 0,
              scope.params.z == 0, scope.params.w == 0, scope.fade.w == 0,
              scope.fill.w == 1, finite(scope.clip) else { return false }
        let faded = scope.fade != .zero
        return withUnsafeTemporaryAllocation(of: Box.self, capacity: 16) { slots in
            // Prove every pair disjoint before changing any leaf.
            for i in 0..<count {
                let item = items[start + 1 + i]
                guard item.fade == .zero, !faded || item.clip == NO_CLIP,
                      let clip = hardClip(item.clip, scope.clip), let box = bounds(item)
                else { return false }
                for j in 0..<i where overlaps(box, slots[j]) { return false }
                slots[i] = box
                slots[8 + i] = clip
            }
            for i in 0..<count {
                items[start + i + 1].clip = slots[8 + i]
                items[start + i + 1].fade = scope.fade
            }
            items.remove(at: start)
            return true
        }
    }
}
