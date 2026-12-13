import Foundation

extension FrameDamage {
    typealias PixelRect = SIMD4<UInt32>

    static func area64(_ r: PixelRect) -> UInt64 {
        guard r.z > r.x, r.w > r.y else { return 0 }
        return UInt64(r.z - r.x) * UInt64(r.w - r.y)
    }

    /// Repeatedly merge any newly adjacent bounds. Every output pair must be disjoint,
    /// as redrawing translucent geometry twice changes its final color.
    static func insertMerged(_ rect: PixelRect, into rects: inout [PixelRect], margin: UInt64 = 16) {
        guard rect.z > rect.x, rect.w > rect.y else { return }
        var next = rect
        while let i = rects.firstIndex(where: { nearRect($0, next, margin: margin) }) {
            next = joinRect(rects.remove(at: i), next)
        }
        rects.append(next)
    }

    /// Under pressure choose the pair introducing the fewest clean pixels. Comparing the
    /// union area too provides stable results for pairs with the same waste.
    static func limitRects(_ rects: inout [PixelRect], margin: UInt64 = 16) {
        while rects.count > maxRects {
            var best = (waste: UInt64.max, area: UInt64.max, i: 0, j: 1)
            for i in rects.indices {
                let area = area64(rects[i])
                for j in (i + 1)..<rects.count {
                    let joined = area64(joinRect(rects[i], rects[j]))
                    // Public addRect also accepts a prepopulated list with overlapping bounds.
                    let remaining = joined - area
                    let waste = remaining - min(remaining, area64(rects[j]))
                    if (waste, joined) < (best.waste, best.area) {
                        best = (waste, joined, i, j)
                    }
                }
            }
            let rhs = rects.remove(at: best.j)
            let lhs = rects.remove(at: best.i)
            insertMerged(joinRect(lhs, rhs), into: &rects, margin: margin)
        }
    }

    static func nearRect(_ a: PixelRect, _ b: PixelRect, margin: UInt64) -> Bool {
        UInt64(a.x) <= UInt64(b.z) + margin && UInt64(b.x) <= UInt64(a.z) + margin
            && UInt64(a.y) <= UInt64(b.w) + margin && UInt64(b.y) <= UInt64(a.w) + margin
    }

    /// Bin by center into a fixed 8x8 grid. The pairwise merge sees at most 64 bounds
    /// regardless of the number of chart segments or triangles.
    struct Grid {
        var buckets = [PixelRect?](repeating: nil, count: 64)
        let size: (UInt32, UInt32)

        mutating func insert(_ r: PixelRect) {
            guard size.0 != 0, size.1 != 0 else { return }
            let x = min(7, (UInt64(r.x) + UInt64(r.z)) * 4 / UInt64(size.0))
            let y = min(7, (UInt64(r.y) + UInt64(r.w)) * 4 / UInt64(size.1))
            let index = Int(y * 8 + x)
            buckets[index] = buckets[index].map { joinRect($0, r) } ?? r
        }

        func merged() -> [PixelRect] {
            var rects: [PixelRect] = []
            for case let r? in buckets { insertMerged(r, into: &rects) }
            limitRects(&rects)
            return rects.sorted { ($0.y, $0.x, $0.w, $0.z) < ($1.y, $1.x, $1.w, $1.z) }
        }
    }

    static func finite(_ v: SIMD4<Float>) -> Bool {
        v.x.isFinite && v.y.isFinite && v.z.isFinite && v.w.isFinite
    }

    /// A dirty atlas row can change the pixels of glyphs whose instance bytes didn't move.
    /// Only a plain root with every visible glyph already covered is safe to patch.
    static func allGlyphsCovered(_ instances: [RenderInstance], by rects: [PixelRect], size: (UInt32, UInt32)) -> Bool {
        guard !rects.isEmpty else { return false }
        var visible = false
        for inst in instances {
            switch inst.primitiveKind {
            case nil, .layer, .layerEnd, .effect, .backdropBlur: return false
            case .glyph:
                guard finite(inst.rect), finite(inst.clip), let b = inst.damageQuadBounds(), finite(b) else { return false }
                if let r = instanceBounds(inst, size: size) {
                    guard rects.contains(where: { intersectRect($0, r) == r }) else { return false }
                    visible = true
                }
            default: break
            }
        }
        return visible
    }

    static func tooLarge(_ rects: [PixelRect], size: (UInt32, UInt32), share: Float = 1) -> Bool {
        let budget = share * mostShare * Float(UInt64(size.0) * UInt64(size.1))
        var total: UInt64 = 0
        for rect in rects {
            let (sum, overflow) = total.addingReportingOverflow(area64(rect))
            if overflow || Float(sum) > budget { return true }
            total = sum
        }
        return false
    }

    /// Find the next unchanged run in a length-changing stream without an
    /// unbounded search. Probe the remaining length delta before local skips.
    private static func syncShift(
        _ old: ArraySlice<RenderInstance>, _ new: ArraySlice<RenderInstance>,
        _ i: Int, _ j: Int, budget: inout Int
    ) -> (old: Int, new: Int)? {
        let a = old.endIndex - i, b = new.endIndex - j
        func matches(_ x: Int, _ y: Int) -> Bool {
            guard budget > 0 else { return false }
            budget -= 1
            guard instancesBitEqual(old[x], new[y]) else { return false }
            return x + 1 == old.endIndex || y + 1 == new.endIndex || instancesBitEqual(old[x+1], new[y+1])
        }
        if b > a, matches(i, j + b - a) { return (0, b - a) }
        if a > b, matches(i + a - b, j) { return (a - b, 0) }
        for d in 1...32 {
            if budget == 0 || d >= max(a, b) { break }
            if d < b, matches(i, j+d) { return (0, d) }
            if d < a, matches(i+d, j) { return (d, 0) }
        }
        return nil
    }

    private enum ClusterStop: Error { case unsafe, fallback }

    /// When two layer markers diverge, even identical enclosed primitives
    /// must contribute damage until both stacks return to the shared depth.
    private struct ClusterWalk {
        let prefix: PixelRect?
        var grid: Grid
        var geometry = 0, other = 0, skipped = 0
        var union: PixelRect?
        var oldClips = [PixelRect](), newClips = [PixelRect]()
        var syncedDepth = 0
        var synced: Bool { oldClips.count == syncedDepth && newClips.count == syncedDepth }

        private static func step(
            _ q: RenderInstance, clips: inout [PixelRect], prefix: PixelRect?, grid: inout Grid,
            geometry: inout Int, other: inout Int, union: inout PixelRect?, dirty: Bool
        ) throws(ClusterStop) {
            let geom: Bool
            switch q.primitiveKind {
            case .layer:
                guard layerInPlace(q), finite(q.clip) else { throw .unsafe }
                guard clips.count < 8 else { throw .fallback }
                let c = clipBounds(q.clip, size: grid.size)
                clips.append((clips.last ?? prefix).map { intersectRect($0, c) ?? .zero } ?? c)
                geom = false
            case .layerEnd:
                guard clips.popLast() != nil else { throw .fallback }
                return
            case .rect, .segment, .triangle, .gradient, .dashed, .radial: geom = true
            case .shadow, .inset, .glyph, .image: geom = false
            case .effect, .backdropBlur, nil: throw .unsafe
            }
            guard finite(q.rect), finite(q.clip), let quad = q.damageQuadBounds(), finite(quad) else {
                throw .unsafe
            }
            if (q.params.y == KIND_RECT || q.params.y == KIND_SHADOW), q.uv.z < 0, !finite(q.uv) {
                throw .unsafe
            }
            guard dirty else { return }
            if geom { geometry += 1 } else if q.params.y != KIND_LAYER { other += 1 }
            guard var r = boundsFromQuad(quad, clip: q.clip, size: grid.size) else { return }
            if let clip = clips.last ?? prefix {
                guard let visible = intersectRect(r, clip) else { return }
                r = visible
            }
            grid.insert(r)
            union = union.map { joinRect($0, r) } ?? r
        }

        mutating func consume(_ q: RenderInstance, old: Bool, dirty: Bool = true) throws(ClusterStop) {
            if old {
                try Self.step(q, clips: &oldClips, prefix: prefix, grid: &grid,
                              geometry: &geometry, other: &other, union: &union, dirty: dirty)
                syncedDepth = min(syncedDepth, oldClips.count)
            } else {
                try Self.step(q, clips: &newClips, prefix: prefix, grid: &grid,
                              geometry: &geometry, other: &other, union: &union, dirty: dirty)
                syncedDepth = min(syncedDepth, newClips.count)
            }
        }

        mutating func skip(_ q: RenderInstance) throws(ClusterStop) {
            try consume(q, old: true, dirty: false)
            if q.params.y == KIND_LAYER { newClips.append(oldClips.last!) }
            if q.params.y == KIND_LAYER_END { newClips.removeLast() }
            syncedDepth = oldClips.count
            skipped += 1
        }
    }

    /// Bound both dense and reordered edits. Byte-identical runs can move
    /// by a few entries when text grows in one pane and shrinks in another.
    static func clusteredMiddle(
        old: ArraySlice<RenderInstance>, new: ArraySlice<RenderInstance>, size: (UInt32, UInt32),
        suffix: ArraySlice<RenderInstance> = [], prefix: PixelRect? = nil, prefixDepth: Int = 0,
        leading: ArraySlice<RenderInstance> = [],
        fallback: FrameDamageArea = .many, occluders: [PixelRect], scratch: inout [PixelRect]
    ) -> FrameDamageArea? {
        var scanned = old.count + new.count
        guard size.0 > 0, size.1 > 0, scanned <= 32_768 else { return nil }
        var walk = ClusterWalk(prefix: prefix, grid: Grid(size: size))
        let unequal = old.count != new.count
        var budget = 4_096
        var holes = [PixelRect](), strips = [PixelRect]()
        let pairs = manyFlatPairs(old, new, prefix: leading, size: size)
        func segment(_ old: ArraySlice<RenderInstance>, _ new: ArraySlice<RenderInstance>) throws(ClusterStop) {
            var i = old.startIndex, j = new.startIndex
            let unequal = old.count != new.count
            while i < old.endIndex && j < new.endIndex {
                if walk.synced, instancesBitEqual(old[i], new[j]) {
                    try walk.skip(old[i])
                } else if unequal, walk.synced, budget > 0,
                          let d = syncShift(old, new, i, j, budget: &budget) {
                    for q in old[i..<(i+d.old)] { try walk.consume(q, old: true) }
                    for q in new[j..<(j+d.new)] { try walk.consume(q, old: false) }
                    i += d.old
                    j += d.new
                    continue
                } else {
                    try walk.consume(old[i], old: true)
                    try walk.consume(new[j], old: false)
                }
                i += 1
                j += 1
            }
            for q in old[i...] { try walk.consume(q, old: true) }
            for q in new[j...] { try walk.consume(q, old: false) }
        }
        do {
            var i = old.startIndex, j = new.startIndex
            for pair in pairs {
                try segment(old[i..<pair.oldIndex], new[j..<pair.newIndex])
                guard walk.oldClips == walk.newClips else { return .all }
                walk.syncedDepth = walk.oldClips.count
                let active = walk.oldClips.last ?? prefix ?? PixelRect(0, 0, size.0, size.1)
                let interior = intersectRect(pair.interior, active)
                if let interior { addHole(interior, to: &holes) }
                if !pair.identical {
                    for q in [old[pair.oldIndex], new[pair.newIndex]] {
                        guard let b = instanceBounds(q, size: size), let r = intersectRect(b, active) else { continue }
                        if let interior { difference(r, interior) { strips.append($0) } }
                        else { strips.append(r) }
                    }
                    walk.geometry += 2
                }
                i = pair.oldIndex + 1
                j = pair.newIndex + 1
            }
            try segment(old[i...], new[j...])
            guard walk.oldClips.count == walk.newClips.count else { return .all }
            var tail = suffix.startIndex
            while !walk.oldClips.isEmpty {
                guard tail < suffix.endIndex else { return .all }
                scanned += 1
                if scanned > 32_768 { return nil }
                if walk.synced { try walk.skip(suffix[tail]) }
                else {
                    try walk.consume(suffix[tail], old: true)
                    try walk.consume(suffix[tail], old: false)
                }
                tail += 1
            }
            if prefixDepth > 0 {
                var depth = prefixDepth
                for q in suffix[tail...] {
                    switch q.primitiveKind {
                    case .layer: depth += 1
                    case .layerEnd: depth -= 1
                    case nil: return .all
                    default: continue
                    }
                    if depth < 0 { return .all }
                }
                if depth != 0 { return .all }
            }
        } catch {
            switch error {
            case .unsafe: return .all
            case .fallback: return nil
            }
        }
        let geometry = walk.geometry, other = walk.other
        let reordered = fallback == .all
        let manyShapes = geometry > manyLimit / 4 || (geometry > 0 && geometry >= other)
            || (geometry >= 16 && geometry * 8 >= other)
        let stream = (unequal || reordered) && (walk.skipped >= 16 || (unequal && reordered))
            && geometry + other > 0
        var rects: [PixelRect]
        let dense = stream || (manyShapes && (!reordered || geometry >= 16))
        let compactText = !reordered && !old.isEmpty && !new.isEmpty && other > geometry * 8
        if dense || compactText {
            rects = walk.grid.merged()
            if !strips.isEmpty {
                rects.append(contentsOf: strips)
                rects = finishRects(&rects, holes: holes, size: size)
            }
        } else if unequal && pairs.isEmpty {
            // The unequal-length union must use the same alignment as clustering.
            rects = walk.union.map { [$0] } ?? []
        } else { return nil }
        rects = subtractOccluders(rects, occluders, scratch: &scratch)
        if !occluders.isEmpty {
            var collapsed = [PixelRect]()
            for var next in rects {
                while let k = collapsed.firstIndex(where: { intersectRect($0, next) != nil }) {
                    next = joinRect(collapsed.remove(at: k), next)
                }
                collapsed.append(next)
            }
            rects = collapsed
        }
        if !dense && compactText && tooLarge(rects, size: size, share: 0.45) { return nil }
        if tooLarge(rects, size: size) { return fallback }
        return .rects(rects.sorted { ($0.y, $0.x, $0.w, $0.z) < ($1.y, $1.x, $1.w, $1.z) })
    }

    /// A balanced reorder can still be bounded by all pixels both versions
    /// paint in the middle of the stream. Follow each open layer through
    /// its matching end, even when that end is inside a common suffix.
    static func middleUnion(_ old: [RenderInstance], _ new: [RenderInstance], start: Int, end: Int,
                            size: (UInt32, UInt32), scratch s: inout FrameDamageScratch,
                            fallback: FrameDamageArea, allowOcclusion: Bool) -> FrameDamageArea {
        s.clipStack.removeAll(keepingCapacity: true)
        var unsafeDepth: Int?
        for instance in old.prefix(start) {
            switch instance.primitiveKind {
            case .layer:
                if unsafeDepth == nil && !layerInPlace(instance) { unsafeDepth = s.clipStack.count }
                let clip = clipBounds(instance.clip, size: size)
                let next = s.clipStack.last.map { intersectRect($0, clip) ?? .zero } ?? clip
                s.clipStack.append(next)
            case .layerEnd:
                guard s.clipStack.popLast() != nil else { return .all }
                if unsafeDepth == s.clipStack.count { unsafeDepth = nil }
            default: break
            }
        }
        guard unsafeDepth == nil else { return .all }
        let prefix = s.clipStack.last
        if allowOcclusion && end > 0 {
            collectSuffixOccluders(old, new, start: start, end: end, size: size, out: &s.suffixOccluders)
        } else { s.suffixOccluders.removeAll(keepingCapacity: true) }
        if let area = clusteredMiddle(old: old[start..<(old.count - end)], new: new[start..<(new.count - end)],
                                      size: size, suffix: old.suffix(end), prefix: prefix, prefixDepth: s.clipStack.count,
                                      leading: old.prefix(start), fallback: fallback, occluders: s.suffixOccluders, scratch: &s.subtraction) {
            return area
        }

        var union: PixelRect?
        var tail: Int?
        var overBudget = false
        let budget = mostShare * Float(UInt64(size.0) * UInt64(size.1))
        for full in [old, new] {
            s.clipStack.removeAll(keepingCapacity: true)
            var k = start
            let limit = full.count - end
            while k < limit || !s.clipStack.isEmpty {
                guard k < full.count else { return .all }
                let instance = full[k]
                k += 1
                var clip = s.clipStack.last ?? prefix
                switch instance.primitiveKind {
                case .layer:
                    guard layerInPlace(instance) else { return .all }
                    let layer = clipBounds(instance.clip, size: size)
                    let next = clip.map { intersectRect($0, layer) ?? .zero } ?? layer
                    s.clipStack.append(next)
                    clip = next
                case .layerEnd:
                    guard s.clipStack.popLast() != nil else { return .all }
                    continue
                case .effect, .backdropBlur, nil: return .all
                default: break
                }
                // Keep checking structural markers through the closing
                // layer even when the redraw will already be whole.
                if overBudget { continue }
                if hasNaN(instance.clip) || hasNaN(instance.rect) { return .all }
                if let bounds = instance.damageQuadBounds(), hasNaN(bounds) { return .all }
                guard var rect = instanceBounds(instance, size: size) else { continue }
                if let clip {
                    guard let visible = intersectRect(rect, clip) else { continue }
                    rect = visible
                }
                let next = union.map { joinRect($0, rect) } ?? rect
                if s.suffixOccluders.isEmpty && Float(area64(next)) > budget { overBudget = true }
                union = next
            }
            if let tail, tail != k - limit { return .all }
            tail = k - limit
        }
        guard !overBudget else { return fallback }
        guard let union else { return .rects([]) }
        let rects = subtractOccluders([union], s.suffixOccluders, scratch: &s.subtraction)
        return tooLarge(rects, size: size) ? fallback : .rects(rects)
    }
}
