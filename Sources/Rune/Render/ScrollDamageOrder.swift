// crates/rune/src/window/surface/damage/scroll/match_order.rs
import Foundation

extension ScrollDamage {
    private static func candidates(_ index: [KeyIndex], _ key: UInt64) -> ArraySlice<KeyIndex> {
        let start = firstKey(index, key)
        var end = start
        while end < index.count && end - start < 64 && index[end].key == key { end += 1 }
        return index[start..<end]
    }

    /// Preserve painter order with a longest increasing subsequence of
    /// matched old indices. Crossing pairs must be repainted on both sides.
    private static func monotonic(_ s: inout Scratch) {
        let count = s.pairs.count
        guard count > 1, (1..<count).contains(where: { s.pairs[$0-1].old >= s.pairs[$0].old }) else { return }
        s.tails.removeAll(keepingCapacity: true)
        s.previous.removeAll(keepingCapacity: true)
        s.previous.reserveCapacity(count)
        for i in s.pairs.indices {
            let key = s.pairs[i].old
            var start = 0, end = s.tails.count
            while start < end {
                let m = (start + end) >> 1
                if s.pairs[s.tails[m]].old < key { start = m + 1 } else { end = m }
            }
            s.previous.append(start > 0 ? s.tails[start - 1] : -1)
            if start == s.tails.count { s.tails.append(i) } else { s.tails[start] = i }
        }
        s.keep.removeAll(keepingCapacity: true)
        s.keep.append(contentsOf: repeatElement(false, count: count))
        var position = s.tails.last ?? -1
        while position >= 0 { s.keep[position] = true; position = s.previous[position] }
        var next = 0
        for i in s.pairs.indices where s.keep[i] {
            if i != next { s.pairs[next] = s.pairs[i] }
            next += 1
        }
        s.pairs.removeLast(count - next)
    }

    static func match(_ old: [RenderInstance], _ new: [RenderInstance], _ d: Delta,
                      _ destination: Rect, _ size: Size, prefix: Int, suffix: Int, _ s: inout Scratch) {
        let oldEnd = old.count - suffix, newEnd = new.count - suffix
        s.byKey.removeAll(keepingCapacity: true)
        s.byExact.removeAll(keepingCapacity: true)
        s.byFlat.removeAll(keepingCapacity: true)
        for i in prefix..<oldEnd where old[i].params.y != KIND_LAYER_END {
            let q = old[i]
            s.byKey.append((noClipHash(q), i))
            s.byExact.append((FrameDamage.instanceHash(q), i))
            if FrameDamage.flatOpaque(q) { s.byFlat.append((flatStyleHash(q), i)) }
        }
        s.byKey.sort(by: keyOrder)
        s.byExact.sort(by: keyOrder)
        s.byFlat.sort(by: keyOrder)
        s.claimed.removeAll(keepingCapacity: true)
        s.claimed.append(contentsOf: repeatElement(false, count: old.count))
        s.pairs.removeAll(keepingCapacity: true)
        for j in prefix..<newEnd where new[j].params.y != KIND_LAYER_END {
            let q = new[j]
            var previous = q
            previous.translateGeometry(dx: -Float(d.x), dy: -Float(d.y))
            let shifted = candidates(s.byKey, noClipHash(previous)).first {
                !s.claimed[$0.index] && moved(old[$0.index], q, by: d)
            }?.index
            let stationary = candidates(s.byExact, FrameDamage.instanceHash(q)).first {
                !s.claimed[$0.index] && FrameDamage.instancesBitEqual(old[$0.index], q)
            }?.index
            let pair: Pair
            if let shifted, stationary == nil || FrameDamage.instanceBounds(q, size: size).flatMap({
                FrameDamage.intersectRect($0, destination)
            }) != nil {
                pair = Pair(old: shifted, new: j, kind: .shifted)
            } else if let stationary {
                pair = Pair(old: stationary, new: j, kind: .stationary)
            } else if FrameDamage.flatOpaque(q) {
                var best: (index: Int, area: UInt64)?
                for (_,i) in candidates(s.byFlat, flatStyleHash(q)) where !s.claimed[i] {
                    guard let common = FrameDamage.sharedOpaqueInterior(old[i], q, size: size, shifted: d)
                                        ?? FrameDamage.sharedOpaqueInterior(old[i], q, size: size) else { continue }
                    let area = FrameDamage.area64(common)
                    if area >= 1024 && area > (best?.area ?? 0) { best = (i, area) }
                }
                guard let best else { continue }
                pair = Pair(old: best.index, new: j, kind: .resized)
            } else { continue }
            s.claimed[pair.old] = true
            s.pairs.append(pair)
        }
        monotonic(&s)
        s.oldTags.removeAll(keepingCapacity: true)
        s.newTags.removeAll(keepingCapacity: true)
        s.oldTags.append(contentsOf: repeatElement(nil, count: old.count))
        s.newTags.append(contentsOf: repeatElement(nil, count: new.count))
        func connect(_ i: Int, _ j: Int, _ kind: Kind) {
            s.oldTags[i] = Tag(partner: j, kind: kind)
            s.newTags[j] = Tag(partner: i, kind: kind)
        }
        for i in 0..<prefix { connect(i, i, .stationary) }
        for k in 0..<suffix { connect(oldEnd + k, newEnd + k, .stationary) }
        for pair in s.pairs { connect(pair.old, pair.new, pair.kind) }
    }

    private static func mapEnds(_ stream: [RenderInstance], _ open: inout [Int], _ ends: inout [Int]) {
        ends.removeAll(keepingCapacity: true)
        ends.append(contentsOf: repeatElement(-1, count: stream.count))
        open.removeAll(keepingCapacity: true)
        for i in stream.indices {
            if stream[i].params.y == KIND_LAYER { open.append(i) }
            else if stream[i].params.y == KIND_LAYER_END, let begin = open.popLast() {
                ends[begin] = i
                ends[i] = begin
            }
        }
    }

    /// Layer markers must retain balanced matching ancestors on both sides.
    /// Unpaired layers are deliberately assigned different sentinel indices.
    static func verifyLayers(_ old: [RenderInstance], _ new: [RenderInstance], _ dst: Rect, _ src: Rect,
                             _ size: Size, budget: inout Int, _ s: inout Scratch) -> Bool {
        mapEnds(old, &s.open, &s.oldLayerEnd)
        mapEnds(new, &s.open, &s.newLayerEnd)
        for i in old.indices where old[i].params.y == KIND_LAYER {
            guard let tag = s.oldTags[i] else { continue }
            let j = tag.partner, end = s.oldLayerEnd[i], next = s.newLayerEnd[j]
            guard end >= i, next >= j else { return false }
            let q = old[i]
            let enclosing = q.params.w == 0 && q.params.z == 0 && q.params.x == 0 && q.radii == .zero
            if tag.kind == .stationary && !enclosing {
                var hits = false
                guard visit(old, i, end, size, stack: &s.clips, budget: &budget, emit: { r in
                    if FrameDamage.intersectRect(r, dst) != nil || FrameDamage.intersectRect(r, src) != nil {
                        hits = true
                    }
                }) else { return false }
                if hits {
                    s.oldTags[i] = nil
                    s.newTags[j] = nil
                    s.oldTags[end] = nil
                    s.newTags[next] = nil
                    continue
                }
            }
            s.oldTags[end] = Tag(partner: next, kind: tag.kind)
            s.newTags[next] = Tag(partner: end, kind: tag.kind)
        }
        s.oldStack.removeAll(keepingCapacity: true)
        s.newStack.removeAll(keepingCapacity: true)
        func step(_ q: RenderInstance, _ token: Int, _ stack: inout [Int]) {
            if q.params.y == KIND_LAYER { stack.append(token) }
            else if q.params.y == KIND_LAYER_END { _ = stack.popLast() }
        }
        var j = 0
        for i in old.indices {
            guard let tag = s.oldTags[i] else {
                step(old[i], -1, &s.oldStack)
                continue
            }
            while j < tag.partner {
                step(new[j], -2, &s.newStack)
                j += 1
            }
            if j != tag.partner || s.oldStack != s.newStack {
                guard old[i].params.y != KIND_LAYER && old[i].params.y != KIND_LAYER_END else { return false }
                s.oldTags[i] = nil
                s.newTags[tag.partner] = nil
                continue
            }
            step(old[i], i, &s.oldStack)
            step(new[j], i, &s.newStack)
            j += 1
        }
        return true
    }

    /// Every node within a non-scrollable scope must retain its exact
    /// painter-order partner. A changed enclosing transform invalidates the
    /// proof even if the filter command itself still matches.
    static func stationaryObstacles(_ obstacles: [Obstacle], _ current: [Obstacle],
                                    _ old: [RenderInstance], _ new: [RenderInstance],
                                    _ s: inout Scratch) -> Bool {
        guard obstacles.count == current.count else { return false }
        if obstacles.isEmpty { return true }
        s.oldStack.removeAll(keepingCapacity: true)
        var cursor = 0
        for (a, b) in zip(obstacles, current) {
            guard a.bounds == b.bounds, a.range.count == b.range.count else { return false }
            while cursor < a.range.lowerBound {
                let kind = old[cursor].params.y
                if kind == KIND_LAYER { s.oldStack.append(cursor) }
                if kind == KIND_LAYER_END, s.oldStack.popLast() == nil { return false }
                cursor += 1
            }
            guard s.oldStack.allSatisfy({ s.oldTags[$0]?.kind == .stationary }) else { return false }
            for (i, j) in zip(a.range, b.range) {
                guard s.oldTags[i]?.kind == .stationary, s.oldTags[i]?.partner == j,
                      s.newTags[j]?.kind == .stationary, s.newTags[j]?.partner == i,
                      FrameDamage.instancesBitEqual(old[i], new[j]) else { return false }
            }
            cursor = a.range.upperBound + 1
        }
        return true
    }

    /// Trim the least costly edge so the filter and its displaced ghost
    /// stay outside both halves of the copy. A central filter is too costly.
    static func carveObstacles(_ obstacles: [Obstacle], _ initial: Rect, _ delta: Delta, _ size: Size) -> Rect? {
        var dst = initial
        let inverse = Delta(-delta.x, -delta.y)
        for filter in obstacles {
            guard let b = filter.bounds else { continue }
            let obstacle = shift(b, delta, size).map { FrameDamage.joinRect(b, $0) } ?? b
            guard let h = FrameDamage.intersectRect(obstacle, dst) else { continue }
            var best: Rect?
            var area = FrameDamage.area64(dst) / 2
            func consider(_ r: Rect) {
                let pixels = FrameDamage.area64(r)
                if pixels > area { best = r; area = pixels }
            }
            consider(Rect(dst.x, h.w, dst.z, dst.w))
            consider(Rect(dst.x, dst.y, dst.z, h.y))
            consider(Rect(h.z, dst.y, dst.z, dst.w))
            consider(Rect(dst.x, dst.y, h.x, dst.w))
            guard let next = best, let src = shift(next, inverse, size),
                  FrameDamage.intersectRect(b, next) == nil, FrameDamage.intersectRect(b, src) == nil else {
                return nil
            }
            dst = next
        }
        return dst
    }

    /// Prefer cutting a large, stationary header or gutter off the copy
    /// rectangle over repainting it twice at both ends of the displacement.
    static func carve(_ old: [RenderInstance], _ tags: [Tag?], _ initial: Rect,
                      _ delta: Delta, _ size: Size) -> Rect? {
        var dst = initial
        let inverse = Delta(-delta.x, -delta.y)
        guard var src = shift(dst, inverse, size) else { return nil }
        for i in old.indices where tags[i]?.kind == .stationary {
            let q = old[i]
            guard q.params.y != KIND_LAYER && q.params.y != KIND_LAYER_END,
                  let b = FrameDamage.instanceBounds(q, size: size),
                  FrameDamage.intersectRect(b, dst) != nil || FrameDamage.intersectRect(b, src) != nil,
                  !stationaryInvariant(q, FrameDamage.joinRect(dst, src), delta) else { continue }
            let obstacle = shift(b, delta, size).map { FrameDamage.joinRect(b, $0) } ?? b
            guard let h = FrameDamage.intersectRect(obstacle, dst) else { continue }
            var best: Rect?
            func consider(_ r: Rect) {
                if FrameDamage.area64(r) > (best.map(FrameDamage.area64) ?? 0) { best = r }
            }
            if UInt64(h.z - h.x) * 5 >= UInt64(dst.z - dst.x) * 2 {
                if h.y == dst.y { consider(Rect(dst.x, h.w, dst.z, dst.w)) }
                if h.w == dst.w { consider(Rect(dst.x, dst.y, dst.z, h.y)) }
            }
            if UInt64(h.w - h.y) * 5 >= UInt64(dst.w - dst.y) * 2 {
                if h.x == dst.x { consider(Rect(h.z, dst.y, dst.z, dst.w)) }
                if h.z == dst.z { consider(Rect(dst.x, dst.y, h.x, dst.w)) }
            }
            if let best {
                dst = best
                guard let moved = shift(dst, inverse, size) else { return nil }
                src = moved
            }
        }
        return clampDestination(dst, delta, size)
    }
}
