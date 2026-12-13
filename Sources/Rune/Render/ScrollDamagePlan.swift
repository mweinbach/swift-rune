// crates/rune/src/window/surface/damage/scroll.rs
import Foundation

extension ScrollDamage {
    struct Plan: Sendable {
        var blit: ScrollBlit
        var draw: [SIMD4<UInt32>]
        var present: [SIMD4<Int32>]

        /// Both repair lists fit inside the frame damage area limits.
        func drawsFewerPixels(than damage: [Rect]) -> Bool {
            let ordinary = damage.reduce(UInt64(0)) { $0 + FrameDamage.area64($1) }
            let copied = draw.reduce(UInt64(0)) { $0 + UInt64($1.z) * UInt64($1.w) }
            return copied < ordinary
        }
    }

    /// Repeated placeholders can cancel by hash even while the images between
    /// them scroll. Only pay for a second plan when disjoint repairs span the
    /// viewport and image records at both ends agree on a nonzero translation.
    /// The normal vote and copy validators below must still prove the move.
    static func possibleImageScroll(_ old: [RenderInstance], _ new: [RenderInstance],
                                    span: Rect?, size: Size) -> Bool {
        guard old.count >= 8, old.count == new.count, let span,
              Float(FrameDamage.area64(span)) > FrameDamage.mostShare * Float(UInt64(size.0) * UInt64(size.1)),
              let a = old.first, let b = new.first, let c = old.last, let d = new.last,
              b.params.y == KIND_IMAGE, d.params.y == KIND_IMAGE,
              let dx = Int32(exactly: b.rect.x - a.rect.x), let dy = Int32(exactly: b.rect.y - a.rect.y),
              dx != 0 || dy != 0 else { return false }
        let delta = Delta(dx, dy)
        return moved(a, b, by: delta) && moved(c, d, by: delta)
    }

    static func plan(_ old: [RenderInstance], _ new: [RenderInstance],
                     size: Size, extraDirty: [Rect] = [], scratch s: inout Scratch) -> Plan? {
        s.idleFrames = 0
        guard size.0 >= 64, size.1 >= 64, old.count >= 8, new.count >= 8,
              old.count <= 32_768, new.count <= 32_768 - old.count else { return nil }
        guard let winner = vote(old, new, size, .vertical, &s)
                         ?? vote(old, new, size, .horizontal, &s)
                         ?? vote(old, new, size, .both, &s) else { return nil }
        let d = winner.delta, inverse = Delta(-d.x, -d.y)
        let viewport = UInt64(size.0) * UInt64(size.1)
        func scaled(_ pixels: UInt64, _ multiplier: UInt64) -> UInt64 {
            let (v, overflow) = pixels.multipliedReportingOverflow(by: multiplier)
            return overflow ? .max : v
        }
        func worthwhile(_ r: Rect) -> Bool {
            r.z - r.x >= 32 && r.w - r.y >= 32 && scaled(FrameDamage.area64(r), 6) >= viewport
        }
        guard let initial = clampDestination(winner.bounds, d, size), worthwhile(initial) else { return nil }
        let (prefix, suffix) = FrameDamage.trimCommonEdges(old, new, skipPrefix: 0)
        guard let prior = inspect(old, size: size), let current = inspect(new, size: size),
              prior.obstacles.count == current.obstacles.count else { return nil }
        match(old, new, d, initial, size, prefix: prefix, suffix: suffix, &s)
        var budget = layerScopeLimit
        guard let cleared = carveObstacles(prior.obstacles, initial, d, size),
              let dst = carve(old, s.oldTags, cleared, d, size), worthwhile(dst),
              let src = shift(dst, inverse, size), src.z - src.x == dst.z - dst.x,
              src.w - src.y == dst.w - dst.y else { return nil }
        if prior.layers || current.layers {
            guard verifyLayers(old, new, dst, src, size, budget: &budget, &s) else { return nil }
        }
        guard stationaryObstacles(prior.obstacles, current.obstacles, old, new, &s) else { return nil }
        let blit = ScrollBlit(srcX: src.x, srcY: src.y, dstX: dst.x, dstY: dst.y,
                              width: dst.z - dst.x, height: dst.w - dst.y)
        guard blit.isValidFor(size) else { return nil }
        // Keep the working list separate from the layer traversal stack to
        // allow bounded, non-escaping scope visitors to accumulate damage.
        var dirty: [Rect] = []
        swap(&dirty, &s.dirty)
        defer { swap(&dirty, &s.dirty) }
        dirty.removeAll(keepingCapacity: true)
        s.holes.removeAll(keepingCapacity: true)
        s.holes.append(dst)
        let both = FrameDamage.joinRect(dst, src)
        let limit = 16_384
        func outside(_ r: Rect, _ hole: Rect?) {
            if let hole { FrameDamage.difference(r, hole) { dirty.append($0) } }
            else { dirty.append(r) }
        }
        func shifted(_ r: Rect) -> Rect? {
            FrameDamage.intersectRect(r, src).flatMap { shift($0, d, size) }
        }
        func oldUnmatched(_ r: Rect) {
            outside(r, dst)
            if let overlap = shifted(r) { dirty.append(overlap) }
        }
        func shiftedBounds(_ r: Rect, old: Bool, safe: Rect?, checkInside: Bool) {
            outside(r, dst)
            if checkInside, let changed = old ? shifted(r) : FrameDamage.intersectRect(r, dst) {
                outside(changed, safe)
            }
        }
        for i in old.indices {
            let q = old[i]
            if q.params.y == KIND_LAYER_END { continue }
            let layer = q.params.y == KIND_LAYER
            guard let match = s.oldTags[i] else {
                if layer {
                    guard visit(old, i, s.oldLayerEnd[i], size, stack: &s.clips, budget: &budget,
                                emit: oldUnmatched) else { return nil }
                } else if let ob = FrameDamage.instanceBounds(q, size: size) { oldUnmatched(ob) }
                if dirty.count > limit { return nil }
                continue
            }
            let j = match.partner
            switch match.kind {
            case .stationary:
                guard !layer, let ob = FrameDamage.instanceBounds(q, size: size),
                      FrameDamage.intersectRect(ob, dst) != nil || FrameDamage.intersectRect(ob, src) != nil,
                      !stationaryInvariant(q, both, d) else { continue }
                if let inside = FrameDamage.intersectRect(ob, dst) { dirty.append(inside) }
                if let ghost = shifted(ob) { dirty.append(ghost) }
            case .shifted:
                let safe = safeClip(q, new[j], d, size)
                if layer {
                    let check = safe.flatMap { FrameDamage.intersectRect(dst, $0) } != dst
                    guard visit(old, i, s.oldLayerEnd[i], size, stack: &s.clips, budget: &budget, emit: {
                        shiftedBounds($0, old: true, safe: safe, checkInside: check)
                    }), visit(new, j, s.newLayerEnd[j], size, stack: &s.clips, budget: &budget, emit: {
                        shiftedBounds($0, old: false, safe: safe, checkInside: check)
                    }) else { return nil }
                } else {
                    if let ob = FrameDamage.instanceBounds(q, size: size) {
                        shiftedBounds(ob, old: true, safe: safe, checkInside: true)
                    }
                    if let nb = FrameDamage.instanceBounds(new[j], size: size) {
                        shiftedBounds(nb, old: false, safe: safe, checkInside: true)
                    }
                }
            case .resized:
                let translated = FrameDamage.sharedOpaqueInterior(q, new[j], size: size, shifted: d)
                let unchanged = FrameDamage.sharedOpaqueInterior(q, new[j], size: size)
                if let translated { FrameDamage.addHole(translated, to: &s.holes) }
                if let unchanged { FrameDamage.addHole(unchanged, to: &s.holes) }
                let ob = FrameDamage.instanceBounds(q, size: size)
                let nb = FrameDamage.instanceBounds(new[j], size: size)
                if let nb, let r = FrameDamage.intersectRect(nb, dst) { outside(r, translated) }
                if let ob, let r = shifted(ob) { outside(r, translated) }
                if let ob { FrameDamage.difference(ob, dst) { outside($0, unchanged) } }
                if let nb { FrameDamage.difference(nb, dst) { outside($0, unchanged) } }
            }
            if dirty.count > limit { return nil }
        }
        for j in new.indices where s.newTags[j] == nil {
            let q = new[j]
            if q.params.y == KIND_LAYER {
                guard visit(new, j, s.newLayerEnd[j], size, stack: &s.clips, budget: &budget,
                            emit: { dirty.append($0) }) else { return nil }
            } else if q.params.y != KIND_LAYER_END, let nb = FrameDamage.instanceBounds(q, size: size) {
                dirty.append(nb)
            }
            if dirty.count > limit { return nil }
        }
        // A copied image may have new texels without a change in its instance
        // bytes. Repair its current footprint after the copy, even inside dst.
        let bounds = Rect(0, 0, size.0, size.1)
        for r in extraDirty {
            if let visible = FrameDamage.intersectRect(r, bounds) {
                dirty.append(visible)
                if dirty.count > limit { return nil }
            }
        }
        let rects = FrameDamage.finishRects(&dirty, holes: s.holes, size: size)
        var pixels: UInt64 = 0
        for r in rects {
            let (sum, overflow) = pixels.addingReportingOverflow(FrameDamage.area64(r))
            guard !overflow else { return nil }
            pixels = sum
        }
        guard scaled(pixels, 100) < scaled(viewport, 45), pixels < FrameDamage.area64(dst) else { return nil }
        for obstacle in prior.obstacles {
            guard let bounds = obstacle.bounds else { continue }
            guard FrameDamage.intersectRect(dst, bounds) == nil, FrameDamage.intersectRect(src, bounds) == nil,
                  !rects.contains(where: { FrameDamage.intersectRect($0, bounds) != nil }) else { return nil }
        }
        var present = [dst]
        for r in rects { FrameDamage.addRect(&present, r) }
        let draw = rects.isEmpty ? [Rect(0,0,1,1)] : rects.map { Rect($0.x, $0.y, $0.z - $0.x, $0.w - $0.y) }
        return Plan(blit: blit, draw: draw, present: present.map { SIMD4<Int32>(clamping: $0) })
    }
}
